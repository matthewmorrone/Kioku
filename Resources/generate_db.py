import argparse
import bz2
import collections
import csv
import gzip
import html
import io
import json
import os
import re
import shutil
import sqlite3
import subprocess
import tempfile
import hashlib
import platform
from datetime import datetime, timezone
import bisect
import tarfile
import urllib.request
import xml.etree.ElementTree as ET
import zipfile
from contextlib import contextmanager
from pathlib import Path
import sys
import time

PROJECT_ROOT = Path(__file__).resolve().parent.parent
SCRIPT_CLASSIFIER_SWIFT_PATH = PROJECT_ROOT / "Kioku" / "Dictionary" / "ScriptClassifier.swift"
RESOURCES_DIR = PROJECT_ROOT / "Resources"
MANIFEST_PATH = RESOURCES_DIR / "data-manifest.json"


# Every upstream input is fetched into a temporary work folder for the length of one run and deleted
# with it: nothing is cached and no copy of upstream data stays on disk (see open_work_dir). The
# *_PATH inputs below are pointed into that folder when it is opened. Derivation inputs that are huge
# once extracted (UniDic lex.csv, Tatoeba links.csv) are streamed straight out of their archives.
WORK_DIR = None
JMDICT_PATH = None
# The deinflection rules are generated from UniDic (the same archive as pitch accent), this grammar
# table and these hand-added exceptions; see scripts/deinflection/generate_rules.py.
DEINFLECTION_GRAMMAR_PATH = RESOURCES_DIR / "deinflection-grammar.json"
DEINFLECTION_EXTRAS_PATH = RESOURCES_DIR / "deinflection-extras.json"
DEINFLECTION_GENERATOR_PATH = PROJECT_ROOT / "scripts" / "deinflection" / "generate_rules.py"
USAGE_TABLES_PATH = PROJECT_ROOT / "scripts" / "calibration" / "usage_tables.py"
SEGCLI_BUILD_PATH = PROJECT_ROOT / "scripts" / "segmentation-eval" / "cli" / "build.sh"
SEGCLI_PATH = PROJECT_ROOT / "scripts" / "segmentation-eval" / "work" / "segcli"
EVAL_DATA_DIR = PROJECT_ROOT / "scripts" / "segmentation-eval" / "data"
# Jiten's global frequency list (Yomitan term_meta_bank "freq" layout), read by import_frequency_ranks
# and materialize_surface_frequency.
FREQUENCY_PATH = None
KANJIDIC2_PATH = None
JMNEDICT_PATH = None
RADKFILE_PATH = None
KRADFILE_PATH = None
KANJIVG_PATH = None
OUTPUT_DB = RESOURCES_DIR / "dictionary.sqlite"

# Sort key written for surfaces with no frequency signal, so unranked rows sort last.
# MUST match the app's DictionaryStore.FrequencySQL.unrankedSort — the two encode the
# same "no rank" sentinel and ranking disagrees if they drift apart.
UNRANKED_RANK_SENTINEL = 9999999

# Added to a reading's best_rank (the surface_readings ORDER BY sort key ONLY — never the
# frequency_rank column that's actually displayed) when JMdict's own re_inf tags mark it as not the
# reading to show by default: "ok" (outdated/obsolete kana usage), "ik" (irregular kana usage),
# "sk" (search-only kana form — explicitly meant to never surface as a real reading). Without
# this, a reading wordfreq scores highly for corpus-noise reasons (short strings are prone to
# false substring/tokenization matches) can still win over the actual standard reading even
# though JMdict is directly telling us it's obsolete — e.g. 涙's obsolete なだ/なみた/なんだ
# (all "ok") outranking standard なみだ, or お母さん defaulting to the "sk" variant おかーさん
# instead of おかあさん. Large enough to always lose to every non-deprioritized reading,
# including totally unranked ones (UNRANKED_RANK_SENTINEL) — a JMdict-flagged-obsolete reading
# should never win a tie against a normal unranked reading of the same surface. Deliberately
# excludes "gikun" (a special kanji/reading association, not an obsolescence marker — many
# standard readings, like 一日→ついたち, are gikun) and "uK" (about kanji-vs-kana orthography
# preference, not the reading's own validity).
DEPRIORITIZED_READING_TAGS = ("ok", "ik", "sk")
DEPRIORITIZED_READING_RANK_PENALTY = 50_000_000


def sha256_of_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(8192), b""):
            h.update(chunk)
    return h.hexdigest()


# ---------------------------------------------------------------------------------------------
# Upstream sources
#
# Resources/data-manifest.json is the single source of truth for every upstream input. An entry
# with a "fetch" spec is downloaded into the run's work folder and, when marked "materialize",
# unpacked there under its fetch "extractAs" name for the importers below. Three inputs used to be hand-built TSVs
# (pitch-accent, sentence-pairs, jlpt-vocab) whose generating scripts were lost; they are now
# derived in-process from the raw upstream archives by the derive_* functions, so a clean checkout
# with internet access can rebuild dictionary.sqlite end to end.
# ---------------------------------------------------------------------------------------------

# Creates the run's work folder and points the input paths into it. Every source is downloaded
# fresh into it; close_work_dir deletes it, so a run leaves nothing behind but its output.
def open_work_dir():
    global WORK_DIR, JMDICT_PATH, FREQUENCY_PATH, KANJIDIC2_PATH, JMNEDICT_PATH, RADKFILE_PATH, KRADFILE_PATH, KANJIVG_PATH
    WORK_DIR = Path(tempfile.mkdtemp(prefix="kioku-dictionary-sources-"))
    JMDICT_PATH = WORK_DIR / "jmdict-eng-3.6.2.json"
    FREQUENCY_PATH = WORK_DIR / "jiten-frequency-global.json"
    KANJIDIC2_PATH = WORK_DIR / "kanjidic2-all.json"
    JMNEDICT_PATH = WORK_DIR / "jmnedict-all.json"
    RADKFILE_PATH = WORK_DIR / "radkfile2.utf8"
    KRADFILE_PATH = WORK_DIR / "kradfile2.utf8"
    KANJIVG_PATH = WORK_DIR / "kanjivg.xml"
    return WORK_DIR


# Deletes the run's work folder and every source in it, whether the run succeeded or not.
def close_work_dir():
    global WORK_DIR
    if WORK_DIR is not None:
        shutil.rmtree(WORK_DIR, ignore_errors=True)
        WORK_DIR = None


# Loads the manifest and indexes its resources by name.
def load_manifest():
    with open(MANIFEST_PATH, "r", encoding="utf-8") as f:
        return {entry["name"]: entry for entry in json.load(f)["resources"]}


# What this run fetched, recorded so the built database can say exactly which upstream bytes it
# came from (build_sources; see record_build_provenance). Keyed by archive file name, then by
# manifest entry (radkfile2 and kradfile2 share one archive).
_FETCHED_ARCHIVES = {}
SOURCES_USED = {}


# Downloads url to dest via a temp file and rename, and returns what the server said about it
# (final URL after redirects, Last-Modified, ETag) for the provenance record.
def _download(url, dest):
    dest.parent.mkdir(parents=True, exist_ok=True)
    part = dest.with_name(dest.name + ".part")
    request = urllib.request.Request(url, headers={"User-Agent": "Kioku-dictionary-builder"})
    print(f"  Downloading {url}")
    with urllib.request.urlopen(request, timeout=120) as response, open(part, "wb") as out:
        shutil.copyfileobj(response, out, 1 << 20)
        headers = {"final_url": response.geturl(), "last_modified": response.headers.get("Last-Modified"),
                   "etag": response.headers.get("ETag")}
    part.replace(dest)
    return headers


# The upstream's own edition stamp inside an archive, where it has one: the "JMdict created" date
# in EDRDG's XML header, or the revision in a Yomitan dictionary's index.json (Jiten).
def _upstream_version(fetch, archive):
    try:
        if fetch["format"] == "gz":
            with gzip.open(archive, "rt", encoding="utf-8", errors="replace") as f:
                match = re.search(r"JMdict created: ([0-9-]+)", f.read(1 << 16))
                return f"JMdict created {match.group(1)}" if match else None
        if fetch["format"] == "zip":
            with zipfile.ZipFile(archive) as z:
                if "index.json" in z.namelist():
                    index = json.loads(z.read("index.json"))
                    return index.get("revision") or index.get("title")
    except (OSError, ValueError, zipfile.BadZipFile) as error:
        return f"unreadable ({error})"
    return None


# Returns the run's copy of a manifest entry's archive, downloading it on first use. Sources on
# fixed release URLs pin archiveSha256 and fail loudly if upstream changes the bytes; sources whose
# URL serves only the current edition (EDRDG's JMdict XML, Jiten, Tatoeba) pin nothing.
def fetch_archive(entry):
    fetch = entry["fetch"]
    archive = WORK_DIR / "archives" / fetch["cacheName"]
    pinned = fetch.get("archiveSha256")
    if not archive.exists():
        headers = _download(fetch["url"], archive)
        digest = sha256_of_file(archive)
        if pinned and digest != pinned:
            raise RuntimeError(f"{entry['name']}: downloaded archive hash {digest} != pinned {pinned}")
        _FETCHED_ARCHIVES[archive.name] = dict(
            headers, url=fetch["url"], fetched_at=datetime.now(timezone.utc).isoformat(timespec="seconds"),
            bytes=archive.stat().st_size, sha256=digest, pinned=bool(pinned),
            upstream_version=_upstream_version(fetch, archive),
        )
    SOURCES_USED.setdefault(entry["name"], dict(_FETCHED_ARCHIVES[archive.name], archive=archive.name))
    return archive


# Opens the member a manifest fetch spec points at as a binary stream: a zip or tar member, a
# single gzip/bzip2-compressed file, or the file itself.
def open_source_member(fetch, archive):
    fmt = fetch["format"]
    if fmt == "zip":
        return zipfile.ZipFile(archive).open(fetch["member"])
    if fmt == "tar.bz2":
        return tarfile.open(archive, "r:bz2").extractfile(fetch["member"])
    if fmt == "tar.xz":
        return tarfile.open(archive, "r:xz").extractfile(fetch["member"])
    if fmt == "gz":
        return gzip.open(archive, "rb")
    if fmt == "bz2":
        return bz2.open(archive, "rb")
    if fmt == "file":
        return open(archive, "rb")
    raise ValueError(f"unknown fetch format {fmt!r}")


# Writes a direct-input file (one the importers read from Resources/) from its archive, applying
# the entry's optional character-set transform, then verifies it against the pinned sha256.
def materialize_source(entry):
    dest = WORK_DIR / entry["fetch"]["extractAs"]
    pinned = entry.get("sha256")
    if dest.exists():
        return
    archive = fetch_archive(entry)
    fetch = entry["fetch"]
    print(f"  Extracting {entry['name']} -> {dest.name}")
    with open_source_member(fetch, archive) as source, open(dest, "wb") as out:
        if fetch.get("transform") == "eucjp-to-utf8":
            out.write(source.read().decode("euc_jp").encode("utf-8"))
        else:
            shutil.copyfileobj(source, out, 1 << 20)
    SOURCES_USED[entry["name"]].update(extracted_file=dest.name, extracted_sha256=sha256_of_file(dest))
    if pinned and sha256_of_file(dest) != pinned:
        raise RuntimeError(f"{entry['name']}: extracted {dest.name} hash {sha256_of_file(dest)} != pinned {pinned}")


# Fails fast, before any long phase, when the tools the build depends on are missing. wordfreq
# feeds the frequency columns, the mecab CLI the headword decompositions, swiftc the usage tables and
# numpy + scikit-learn the furigana reading model (import_usage_tables); silently skipping any of them ships a degraded dictionary (see
# import_wordfreq and import_entry_decomposition).
def check_build_tools():
    problems = []
    try:
        import wordfreq  # noqa: F401
    except ImportError:
        problems.append("wordfreq (pip install -r requirements.txt)")
    try:
        import numpy, sklearn  # noqa: F401
    except ImportError:
        problems.append("numpy and scikit-learn, which fit the furigana reading model (pip install -r requirements.txt)")
    if shutil.which("mecab") is None:
        problems.append("the mecab CLI with mecab-ipadic (brew install mecab mecab-ipadic)")
    if shutil.which("swiftc") is None:
        problems.append("swiftc (Xcode), which compiles segcli to count the usage tables")
    if problems:
        raise RuntimeError("Missing build tools: " + "; ".join(problems))


# Downloads and unpacks every manifest source that carries a fetch spec, so a broken address or a
# hash mismatch surfaces immediately rather than partway through the build.
def ensure_sources():
    for entry in load_manifest().values():
        if "fetch" not in entry:
            continue
        if entry.get("materialize"):
            materialize_source(entry)
        else:
            fetch_archive(entry)
    if not JMDICT_PATH.exists():
        print(f"Missing JMdict file at: {JMDICT_PATH}")
        sys.exit(1)


# Kana that combine with the preceding kana into a single mora; every other kana (including the
# small tsu and the long-vowel mark) counts as one mora.
SMALL_KANA = frozenset("ゃゅょャュョァィゥェォヮぁぃぅぇぉゎ")

# UniDic lex.csv column positions used by derive_pitch_accent_rows.
LEX_SURFACE, LEX_POS1, LEX_POS2, LEX_PRON_BASE, LEX_ACCENT_TYPE = 0, 4, 5, 15, 27


# Derives pitch-accent rows (id, word, kana, kind, accent, morae) from UniDic's kana-accent
# lex.csv. A row needs an accent value; kind is the second POS field (the first when that is "*");
# accent is the first of the comma-separated accent types; the reading is the base-form
# pronunciation. Rows whose accent falls beyond the mora count are invalid and dropped, and
# duplicates are dropped keeping the first occurrence in file order.
def derive_pitch_accent_rows():
    entry = load_manifest()["unidic-kana-accent-src"]
    archive = fetch_archive(entry)
    seen = set()
    row_id = 0
    with open_source_member(entry["fetch"], archive) as raw:
        for row in csv.reader(io.TextIOWrapper(raw, encoding="utf-8", newline="")):
            accent_type = row[LEX_ACCENT_TYPE]
            if accent_type in ("*", ""):
                continue
            accent = int(accent_type.split(",")[0])
            kana = row[LEX_PRON_BASE]
            morae = sum(1 for ch in kana if ch not in SMALL_KANA)
            if accent > morae:
                continue
            kind = row[LEX_POS2] if row[LEX_POS2] != "*" else row[LEX_POS1]
            key = (row[LEX_SURFACE], kana, kind, accent)
            if key in seen:
                continue
            seen.add(key)
            row_id += 1
            yield (row_id, row[LEX_SURFACE], kana, kind, accent, morae)


# Reads a Tatoeba per-language sentences export (id, language, text) into {id: text}, keeping only
# ids in `wanted` when given. Lines are split on tabs only and text is never CSV-unquoted, so
# sentences that begin with a quotation mark survive intact.
def _read_tatoeba_sentences(entry, wanted=None):
    archive = fetch_archive(entry)
    texts = {}
    with open_source_member(entry["fetch"], archive) as raw:
        for line in io.TextIOWrapper(raw, encoding="utf-8", newline="\n"):
            sentence_id, _language, text = line.rstrip("\n").split("\t", 2)
            sentence_id = int(sentence_id)
            if wanted is None or sentence_id in wanted:
                texts[sentence_id] = text
    return texts


# Derives Japanese-English sentence pairs (ja_id, japanese, en_id, english) from Tatoeba's
# per-language sentence exports and its links table, sorted by (ja_id, en_id). Tatoeba re-exports
# weekly, so this output is not byte-stable across runs.
def derive_sentence_pairs_rows():
    manifest = load_manifest()
    japanese = _read_tatoeba_sentences(manifest["tatoeba-jpn-sentences"])
    links_entry = manifest["tatoeba-links"]
    candidates = set()
    with open_source_member(links_entry["fetch"], fetch_archive(links_entry)) as raw:
        for line in io.TextIOWrapper(raw, encoding="utf-8", newline="\n"):
            left, right = line.rstrip("\n").split("\t")
            if int(left) in japanese:
                candidates.add((int(left), int(right)))
    english = _read_tatoeba_sentences(manifest["tatoeba-eng-sentences"], {en_id for _, en_id in candidates})
    for ja_id, en_id in sorted(candidates):
        if en_id in english:
            yield (ja_id, japanese[ja_id], en_id, english[en_id])


# Derives JLPT vocabulary rows (surface, reading, level) from the Bluskyo/JLPT_Vocabulary CSV
# (columns Kanji, Reading, Level; Level is the N-number, 5 = N5 easiest ... 1 = N1 hardest),
# dropping blank surfaces and levels outside 1-5.
def derive_jlpt_vocab_rows():
    entry = load_manifest()["jlpt-vocab-source"]
    archive = fetch_archive(entry)
    with open_source_member(entry["fetch"], archive) as raw:
        reader = csv.reader(io.TextIOWrapper(raw, encoding="utf-8", newline=""))
        next(reader, None)
        for row in reader:
            if len(row) < 3:
                continue
            surface, reading, level = row[0].strip(), row[1].strip(), row[2].strip()
            if surface and level in {"1", "2", "3", "4", "5"}:
                yield (surface, reading, int(level))


# Writes the three derived datasets to out_dir in their canonical serialization (the byte layout
# the manifest's derived-output hashes are computed over), for verification and inspection.
def emit_derived_files(out_dir):
    out_dir.mkdir(parents=True, exist_ok=True)
    with open(out_dir / "pitch-accent.tsv", "w", encoding="utf-8", newline="") as f:
        writer = csv.writer(f, delimiter="\t")
        writer.writerow(["id", "word", "kana", "kind", "accent", "morae"])
        writer.writerows(derive_pitch_accent_rows())
    with open(out_dir / "sentence-pairs.tsv", "w", encoding="utf-8-sig", newline="") as f:
        csv.writer(f, delimiter="\t").writerows(derive_sentence_pairs_rows())
    with open(out_dir / "jlpt-vocab.tsv", "w", encoding="utf-8", newline="") as f:
        f.write("surface\treading\tlevel\n")
        for surface, reading, level in derive_jlpt_vocab_rows():
            f.write(f"{surface}\t{reading}\t{level}\n")


def create_schema(conn):
    conn.executescript(
        """
        PRAGMA foreign_keys = ON;

        CREATE TABLE entries (
            id INTEGER PRIMARY KEY,
            ent_seq INTEGER UNIQUE
        );

        CREATE TABLE kanji (
            id INTEGER PRIMARY KEY,
            text TEXT NOT NULL,
            entry_id INTEGER NOT NULL,
            -- ke_pri priority tags only (ichi1, news1, spec1, gai1, nf01–nf48), comma-joined.
            priority TEXT,
            -- ke_inf information tags only (ateji, io, iK, oK, rK, sK), comma-joined.
            info TEXT,
            wordfreq_zipf REAL,
            FOREIGN KEY(entry_id) REFERENCES entries(id)
        );

        CREATE TABLE kana_forms (
            id INTEGER PRIMARY KEY,
            text TEXT NOT NULL,
            entry_id INTEGER NOT NULL,
            -- re_pri priority tags only (ichi1, news1, spec1, gai1, nf01–nf48), comma-joined.
            priority TEXT,
            -- re_inf information tags only (gikun, ik, ok, uK, sk), comma-joined.
            info TEXT,
            -- 1 when the re_nokanji flag is set (reading does not apply to any kanji form).
            re_nokanji INTEGER NOT NULL DEFAULT 0,
            wordfreq_zipf REAL,
            FOREIGN KEY(entry_id) REFERENCES entries(id)
        );

        CREATE TABLE kanji_kana_links (
            kanji_id INTEGER NOT NULL,
            kana_id INTEGER NOT NULL,
            frequency_rank INTEGER,
            -- on/kun classification for this (kanji surface, kana reading) pair.
            -- 'on' | 'kun' | 'mixed' | 'unknown'. Populated after KANJIDIC2 import.
            reading_type TEXT,
            PRIMARY KEY (kanji_id, kana_id),
            FOREIGN KEY(kanji_id) REFERENCES kanji(id),
            FOREIGN KEY(kana_id) REFERENCES kana_forms(id)
        );

        CREATE TABLE senses (
            id INTEGER PRIMARY KEY,
            entry_id INTEGER NOT NULL,
            order_index INTEGER NOT NULL,
            pos TEXT,
            misc TEXT,
            field TEXT,
            dialect TEXT,
            -- s_inf sense-level usage notes (e.g. "after the -te form of a verb",
            -- "esp. as 持ってる"), newline-joined when a sense carries several.
            info TEXT,
            FOREIGN KEY(entry_id) REFERENCES entries(id)
        );

        CREATE TABLE glosses (
            id INTEGER PRIMARY KEY,
            sense_id INTEGER NOT NULL,
            order_index INTEGER NOT NULL,
            gloss TEXT NOT NULL,
            FOREIGN KEY(sense_id) REFERENCES senses(id)
        );

        -- Always emit kana-form rows (alongside any kanji+kana rows). The earlier
        -- "WHERE entry_id NOT IN kanji" filter dropped the kana zipf for any entry that
        -- happened to have a kanji form, even when the kanji form is rare or never used —
        -- so kana-dominant words like ここ inherited only their rare-kanji zipf and
        -- mislabelled as Rare downstream.
        -- word_frequency is materialized as an INDEXED TABLE at the end of the build (see
        -- materialize_word_frequency below), NOT a view. As a view it was re-evaluated (a full
        -- UNION over kanji_kana_links + kana_forms, ~514k rows) on every dictionary lookup that
        -- LEFT JOINs it, and since it has no indexable entry_id, SQLite built an AUTOMATIC
        -- COVERING INDEX per query — a flat ~310ms tax on every lookup. A real table with an
        -- entry_id index turns that into an index seek. It can't be created here because the
        -- source tables (kanji.wordfreq_zipf, kanji_kana_links.frequency_rank) aren't populated yet.

        -- Sense-level application restrictions (stagk / stagr).
        -- type: 'stagk' restricts to a specific kanji form; 'stagr' restricts to a specific kana form.
        CREATE TABLE sense_restrictions (
            id INTEGER PRIMARY KEY,
            sense_id INTEGER NOT NULL,
            type TEXT NOT NULL CHECK(type IN ('stagk', 'stagr')),
            value TEXT NOT NULL,
            FOREIGN KEY(sense_id) REFERENCES senses(id)
        );

        -- Sense-level cross-references and antonyms (xref / ant).
        -- target may be a bare word, "word・reading", or "word・reading・senseNum".
        CREATE TABLE sense_references (
            id INTEGER PRIMARY KEY,
            sense_id INTEGER NOT NULL,
            type TEXT NOT NULL CHECK(type IN ('xref', 'ant')),
            target TEXT NOT NULL,
            FOREIGN KEY(sense_id) REFERENCES senses(id)
        );

        -- How a multi-word headword breaks into the pieces it is built from: 大人になる as
        -- 大人 + に + なる. JMdict has no field for this — an expression entry carries a POS of
        -- "exp" and its glosses, and nothing about its structure — so the pieces are harvested
        -- at build time with the mecab CLI (see import_entry_decomposition). Held per (entry,
        -- surface) because the kanji and kana headwords of one entry analyze separately, and a
        -- learner reading おとなになる needs that spelling's pieces, not 大人になる's.
        --
        -- lemma is the dictionary form when it differs from the piece as written (食べ -> 食べる,
        -- し -> する), which is what a tap on the piece should look up; NULL when they match.
        -- start/end are character offsets into `surface`, so the UI can align pieces without
        -- re-deriving them by string search (a piece can repeat within one headword).
        CREATE TABLE entry_decomposition (
            id INTEGER PRIMARY KEY,
            entry_id INTEGER NOT NULL,
            surface TEXT NOT NULL,
            order_index INTEGER NOT NULL,
            piece TEXT NOT NULL,
            lemma TEXT,
            pos TEXT,
            start INTEGER NOT NULL,
            end INTEGER NOT NULL,
            FOREIGN KEY(entry_id) REFERENCES entries(id)
        );

        -- Loanword source information (lsource element).
        -- ls_wasei: 1 when wasei-eigo (Japanese-coined pseudo-loanword).
        -- ls_type: 'full' when entire word derives from source; 'part' for partial borrowings.
        CREATE TABLE lsource (
            id INTEGER PRIMARY KEY,
            sense_id INTEGER NOT NULL,
            lang TEXT NOT NULL,
            ls_wasei INTEGER NOT NULL DEFAULT 0,
            ls_type TEXT NOT NULL DEFAULT 'part',
            content TEXT,
            FOREIGN KEY(sense_id) REFERENCES senses(id)
        );

        CREATE INDEX idx_kanji_text ON kanji(text);
        CREATE INDEX idx_kana_text ON kana_forms(text);
        CREATE INDEX idx_kanji_entry_id ON kanji(entry_id);
        CREATE INDEX idx_kana_entry_id ON kana_forms(entry_id);
        CREATE INDEX idx_senses_entry_id ON senses(entry_id);
        CREATE INDEX idx_glosses_sense_id ON glosses(sense_id);
        CREATE INDEX idx_kkl_kana ON kanji_kana_links(kana_id);
        CREATE INDEX idx_sense_restrictions_sense_id ON sense_restrictions(sense_id);
        CREATE INDEX idx_sense_references_sense_id ON sense_references(sense_id);
        CREATE INDEX idx_lsource_sense_id ON lsource(sense_id);
        CREATE INDEX idx_entry_decomposition_surface ON entry_decomposition(surface);

        -- Per-character kanji data from KANJIDIC2.
        -- grade: 1–6 = kyōiku (elementary), 8 = jōyō (secondary), 9–10 = jinmeiyō.
        -- freq_mainichi: newspaper frequency rank (1–2501, lower = more common).
        -- radical: Kangxi radical number (1–214).
        -- jlpt_level: old 4-level JLPT (1 = most advanced, 4 = most elementary); many nulls.
        CREATE TABLE kanji_characters (
            id INTEGER PRIMARY KEY,
            literal TEXT NOT NULL UNIQUE,
            grade INTEGER,
            stroke_count INTEGER,
            freq_mainichi INTEGER,
            radical INTEGER,
            jlpt_level INTEGER
        );

        -- On'yomi, kun'yomi, and nanori readings for each kanji character.
        -- type: 'on' | 'kun' | 'nanori'
        -- on_type: sub-classification of onyomi origin: 'kan' | 'go' | 'tou' | 'kan'you'; null for non-on readings.
        -- Kun'yomi readings use a dot to separate the okurigana stem, e.g. 'た.べる'.
        CREATE TABLE kanji_readings (
            id INTEGER PRIMARY KEY,
            kanji_id INTEGER NOT NULL,
            reading TEXT NOT NULL,
            type TEXT NOT NULL CHECK(type IN ('on', 'kun', 'nanori')),
            on_type TEXT,
            FOREIGN KEY(kanji_id) REFERENCES kanji_characters(id)
        );

        -- Character-level meanings from KANJIDIC2 (distinct from word glosses in JMdict).
        -- Multiple languages available: 'en', 'fr', 'es', 'pt'.
        CREATE TABLE kanji_meanings (
            id INTEGER PRIMARY KEY,
            kanji_id INTEGER NOT NULL,
            lang TEXT NOT NULL,
            meaning TEXT NOT NULL,
            FOREIGN KEY(kanji_id) REFERENCES kanji_characters(id)
        );

        -- Alternate forms of the same character (異体字, 旧字体, etc.) from KANJIDIC2.
        -- type: encoding scheme of the value, e.g. 'jis208', 'ucs' (hex codepoint), 'nelson_c'.
        CREATE TABLE kanji_variants (
            id INTEGER PRIMARY KEY,
            kanji_id INTEGER NOT NULL,
            type TEXT NOT NULL,
            value TEXT NOT NULL,
            FOREIGN KEY(kanji_id) REFERENCES kanji_characters(id)
        );

        CREATE INDEX idx_kanji_char_literal ON kanji_characters(literal);
        CREATE INDEX idx_kanji_readings_kanji_id ON kanji_readings(kanji_id);
        CREATE INDEX idx_kanji_readings_reading ON kanji_readings(reading);
        CREATE INDEX idx_kanji_meanings_kanji_id ON kanji_meanings(kanji_id);
        CREATE INDEX idx_kanji_variants_kanji_id ON kanji_variants(kanji_id);

        -- Pitch accent entries from UniDic. word/kana may match multiple entries (different kinds).
        -- accent: downstep position (0 = flat/heiban). morae: mora count of the kana form.
        CREATE TABLE pitch_accent (
            id INTEGER PRIMARY KEY,
            word TEXT NOT NULL,
            kana TEXT NOT NULL,
            kind TEXT,
            accent INTEGER NOT NULL,
            morae INTEGER NOT NULL
        );

        CREATE INDEX idx_pitch_accent_word ON pitch_accent(word);

        -- Japanese-English sentence pairs from Tatoeba.
        -- ja_id/en_id are Tatoeba sentence IDs. One ja_id may map to multiple en_id translations.
        CREATE TABLE sentence_pairs (
            ja_id INTEGER NOT NULL,
            japanese TEXT NOT NULL,
            en_id INTEGER NOT NULL,
            english TEXT NOT NULL,
            PRIMARY KEY (ja_id, en_id)
        );

        -- FTS5 virtual table for fast substring search on Japanese sentence text.
        -- Enables efficient LIKE-equivalent queries without full table scans.
        CREATE VIRTUAL TABLE sentence_pairs_fts USING fts5(
            japanese,
            content=sentence_pairs,
            content_rowid=rowid,
            tokenize='unicode61'
        );

        -- FTS5 trigram tables backing Words-tab substring search. Trigram tokenizer
        -- indexes every 3-character substring of the source column, so MATCH 'hello'
        -- (5 chars) finds 'shellos', 'othello', 'helloween'... in O(log n) instead of
        -- the 432k/489k full-table scan that LIKE '%hello%' forces. Queries shorter
        -- than 3 chars must fall back to the indexed B-tree prefix path at query
        -- time — trigram can't represent 1- or 2-character lookups.
        CREATE VIRTUAL TABLE glosses_fts USING fts5(
            gloss,
            content=glosses,
            content_rowid=id,
            tokenize='trigram'
        );
        CREATE VIRTUAL TABLE kanji_fts USING fts5(
            text,
            content=kanji,
            content_rowid=id,
            tokenize='trigram'
        );
        CREATE VIRTUAL TABLE kana_forms_fts USING fts5(
            text,
            content=kana_forms,
            content_rowid=id,
            tokenize='trigram'
        );

        -- Multi-radical kanji decomposition data from EDRDG's RADKFILE/KRADFILE.
        -- `radicals` is the inventory of radical components (e.g. 木, 心, 亻) with their stroke
        -- counts. `kanji_radicals` is the many-to-many mapping populated from KRADFILE: one row
        -- per (kanji, radical) pair. The Kangxi `radical` column on `kanji_characters` is the
        -- character's INDEXING radical (one number 1–214); these tables capture all radical
        -- COMPONENTS that compose a character, which is what multi-radical lookup needs.
        CREATE TABLE radicals (
            radical TEXT PRIMARY KEY,
            stroke_count INTEGER NOT NULL
        );
        CREATE TABLE kanji_radicals (
            kanji TEXT NOT NULL,
            radical TEXT NOT NULL,
            PRIMARY KEY (kanji, radical),
            FOREIGN KEY (radical) REFERENCES radicals(radical)
        );
        CREATE INDEX idx_kanji_radicals_radical ON kanji_radicals(radical);
        CREATE INDEX idx_kanji_radicals_kanji ON kanji_radicals(kanji);

        -- KanjiVG stroke vector data. Each row is one stroke of one kanji, ordered by
        -- stroke_order so an animated rendering can draw strokes in the canonical sequence.
        -- path_d holds the SVG `d` attribute verbatim; the Swift layer parses it into CGPath.
        -- KanjiVG paths use a 109×109 canvas (with a small margin); the Swift view is
        -- responsible for normalizing to its render size.
        CREATE TABLE kanji_strokes (
            kanji TEXT NOT NULL,
            stroke_order INTEGER NOT NULL,
            path_d TEXT NOT NULL,
            PRIMARY KEY (kanji, stroke_order)
        );

        -- Where each kanji came from, in Wiktionary's own words (its "Glyph origin" section as plain
        -- text; see convert_strict). Only kanji whose section converted without dropping content
        -- have a row, so a missing row means "no trustworthy entry", never "empty".
        CREATE TABLE kanji_etymology (
            literal TEXT PRIMARY KEY,
            text TEXT NOT NULL
        );
        """
    )


# (ent_seq, written form) → comma-joined JMdict priority tags (ke_pri / re_pri: ichi1, news1, spec1,
# gai1, nf01–nf48). jmdict-simplified folds these into one `common` boolean, so they are read from
# EDRDG's own XML (manifest entry jmdict-priority-xml) and joined back on ent_seq. Filled by
# load_jmdict_priorities before any entry is inserted.
PRIORITY_BY_FORM = {}


# Streams the EDRDG JMdict XML and collects each kanji and reading form's priority tags, keyed by
# entry sequence number and spelling. The XML is a daily build, so a form it lacks (renamed or added
# since the JSON release) simply gets no tags.
def load_jmdict_priorities():
    entry = load_manifest()["jmdict-priority-xml"]
    archive = fetch_archive(entry)
    priorities = {}
    with open_source_member(entry["fetch"], archive) as raw:
        for _, element in ET.iterparse(raw, events=("end",)):
            if element.tag != "entry":
                continue
            ent_seq = int(element.findtext("ent_seq"))
            for form_tag, text_tag, pri_tag in (("k_ele", "keb", "ke_pri"), ("r_ele", "reb", "re_pri")):
                for form in element.iter(form_tag):
                    tags = sorted({p.text for p in form.iter(pri_tag) if p.text})
                    if tags:
                        priorities[(ent_seq, form.findtext(text_tag))] = ",".join(tags)
            element.clear()
    return priorities


def load_jmdict_entries():
    with open(JMDICT_PATH, "r", encoding="utf-8") as f:
        data = json.load(f)

    if isinstance(data, list):
        return data
    if isinstance(data, dict) and "words" in data:
        return data["words"]

    raise ValueError("Unexpected JMdict JSON structure")


def join_reference_target(parts):
    # Rebuilds JMdict's canonical xref string — word, word・reading, or word・reading・senseNum —
    # from the array jmdict-simplified splits it into. SenseReference.target on the Swift side
    # documents itself as holding exactly those three shapes.
    #
    # Three-element records need care: jmdict-simplified parses the trailing sense number into
    # its own slot but ALSO leaves it on the reading, so ['丸', 'まる・1', 1] joined naively
    # becomes 丸・まる・1・1. Every three-element record in 3.6.2 (all 1672) is like this, so drop
    # the redundant tail rather than emitting a shape nothing downstream expects.
    pieces = [str(part) for part in parts]
    if len(pieces) == 3 and pieces[1].endswith("・" + pieces[2]):
        pieces = pieces[:2]
    return "・".join(pieces)


NUMERAL_DIGITS = {"一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10}


def digit_spellings(kanji_text):
    # Digit spellings of a numeral-led compound (一発 -> 1発, １発) so text typed with digits finds the
    # entry whose kanji form it abbreviates and reads it as a whole (いっぱつ), not as a bare number plus
    # a counter. Only one leading numeral followed by non-numeral characters qualifies; longer numerals
    # (三十分) are left to the number-run edge.
    if len(kanji_text) < 2 or kanji_text[0] not in NUMERAL_DIGITS:
        return []
    rest = kanji_text[1:]
    if any(ch in NUMERAL_DIGITS or ch in "百千万" for ch in rest):
        return []
    value = NUMERAL_DIGITS[kanji_text[0]]
    ascii_form = f"{value}{rest}"
    fullwidth = "".join(chr(ord(ch) + 0xFEE0) if ch.isdigit() else ch for ch in ascii_form)
    return [ascii_form, fullwidth]


def insert_entry(conn, entry, ent_seq):
    # Inserts one entry and its forms/senses. Returns (entry_id, kanji_rows, kana_rows)
    # where kanji_rows = [(kanji_id, text)] and kana_rows = [(kana_id, text, applies_to_kanji_set)].
    cur = conn.execute("INSERT INTO entries (ent_seq) VALUES (?)", (ent_seq,))
    entry_id = cur.lastrowid

    kanji_rows = []
    for k in entry.get("kanji", []):
        if isinstance(k, str):
            cur = conn.execute(
                "INSERT INTO kanji (text, entry_id, priority, info) VALUES (?, ?, ?, ?)",
                (k, entry_id, None, None),
            )
            kanji_rows.append((cur.lastrowid, k))
        else:
            # jmdict-simplified's tags are ke_inf info tags only; priority comes from the XML.
            tags = k.get("tags") or []
            priority_str = PRIORITY_BY_FORM.get((ent_seq, k["text"]))
            info_str = ",".join(sorted(set(tags))) if tags else None
            cur = conn.execute(
                "INSERT INTO kanji (text, entry_id, priority, info) VALUES (?, ?, ?, ?)",
                (k["text"], entry_id, priority_str, info_str),
            )
            kanji_rows.append((cur.lastrowid, k["text"]))

    # Digit spellings ride along as search-only (sK) forms linked to the same readings as the original.
    # An entry used as an adjective or a verb (十分 じゅうぶん: adj-na, vs) is not a quantity, so digits
    # never mean it: 10分 is ten minutes. It gets no digit spelling, leaving the quantity entry (じっぷん).
    variants_of = {}
    existing_texts = {text for _, text in kanji_rows}
    entry_pos = {pos for sense in (entry.get("sense") or []) for pos in (sense.get("partOfSpeech") or [])}
    digit_ok = entry_pos.isdisjoint({"adj-na", "vs"})
    for original_id, original_text in list(kanji_rows):
        for variant in (digit_spellings(original_text) if digit_ok else []):
            if variant in existing_texts:
                continue
            existing_texts.add(variant)
            cur = conn.execute(
                "INSERT INTO kanji (text, entry_id, priority, info) VALUES (?, ?, ?, ?)",
                (variant, entry_id, None, "sK"),
            )
            kanji_rows.append((cur.lastrowid, variant))
            variants_of.setdefault(original_text, []).append(variant)

    kana_rows = []
    for r in entry.get("kana", []):
        if isinstance(r, str):
            cur = conn.execute(
                "INSERT INTO kana_forms (text, entry_id, priority, info, re_nokanji) VALUES (?, ?, ?, ?, ?)",
                (r, entry_id, None, None, 0),
            )
            kana_rows.append((cur.lastrowid, r, frozenset()))
        else:
            # jmdict-simplified's tags are re_inf info tags only; priority comes from the XML.
            tags = r.get("tags") or []
            priority_str = PRIORITY_BY_FORM.get((ent_seq, r["text"]))
            info_str = ",".join(sorted(set(tags))) if tags else None
            nokanji = 1 if r.get("nokanji") else 0
            cur = conn.execute(
                "INSERT INTO kana_forms (text, entry_id, priority, info, re_nokanji) VALUES (?, ?, ?, ?, ?)",
                (r["text"], entry_id, priority_str, info_str, nokanji),
            )
            applies = r.get("appliesToKanji") or ["*"]
            re_restr = frozenset() if applies == ["*"] else frozenset(applies)
            kana_rows.append((cur.lastrowid, r["text"], re_restr))

    # Build kanji_kana_links from re_restr data.
    # A kana with no restriction (empty frozenset) links to every kanji form.
    if kanji_rows:
        kanji_text_to_id = {text: kid for kid, text in kanji_rows}
        for kana_id, _kana_text, re_restr in kana_rows:
            if not re_restr:
                for kanji_id, _ in kanji_rows:
                    conn.execute(
                        "INSERT INTO kanji_kana_links (kanji_id, kana_id) VALUES (?, ?)",
                        (kanji_id, kana_id),
                    )
            else:
                for kanji_text in set(re_restr).union(*(variants_of.get(t, []) for t in re_restr)):
                    kanji_id = kanji_text_to_id.get(kanji_text)
                    if kanji_id is not None:
                        conn.execute(
                            "INSERT INTO kanji_kana_links (kanji_id, kana_id) VALUES (?, ?)",
                            (kanji_id, kana_id),
                        )

    senses = entry.get("sense") or []
    for s_idx, sense in enumerate(senses):
        pos = ",".join(sense.get("partOfSpeech", []) or []) or None
        misc = ",".join(sense.get("misc", []) or []) or None
        field = ",".join(sense.get("field", []) or []) or None
        dialect = ",".join(sense.get("dialect", []) or []) or None
        # s_inf notes may individually contain commas, so join with newline (never a comma)
        # and split on newline in Swift.
        info = "\n".join(sense.get("info", []) or []) or None

        cur = conn.execute(
            "INSERT INTO senses (entry_id, order_index, pos, misc, field, dialect, info) VALUES (?, ?, ?, ?, ?, ?, ?)",
            (entry_id, s_idx, pos, misc, field, dialect, info),
        )
        sense_id = cur.lastrowid

        for g_idx, gloss in enumerate(sense.get("gloss", [])):
            text = gloss.get("text", "") if isinstance(gloss, dict) else gloss
            # JMdict marks the slot a gloss attaches to with "..." ("to continue ..." after
            # 流れて); a blank reads as that slot rather than as text cut off.
            text = text.replace("...", "___")
            conn.execute(
                "INSERT INTO glosses (sense_id, order_index, gloss) VALUES (?, ?, ?)",
                (sense_id, g_idx, text),
            )

        # stagk restrictions: sense applies only to specific kanji forms.
        for k_text in (sense.get("appliesToKanji") or []):
            if k_text != "*":
                conn.execute(
                    "INSERT INTO sense_restrictions (sense_id, type, value) VALUES (?, 'stagk', ?)",
                    (sense_id, k_text),
                )

        # stagr restrictions: sense applies only to specific kana forms.
        for k_text in (sense.get("appliesToKana") or []):
            if k_text != "*":
                conn.execute(
                    "INSERT INTO sense_restrictions (sense_id, type, value) VALUES (?, 'stagr', ?)",
                    (sense_id, k_text),
                )

        # xref cross-references to related entries, and ant antonyms. jmdict-simplified names
        # these "related" and "antonym" (the raw JMdict XML element names xref/ant survive only
        # in our own schema's type column) — reading them under the XML names matched nothing and
        # left sense_references empty in every build.
        #
        # Each record is an array, not a string: JMdict's xref grammar is word[・reading][・sense],
        # and the JSON splits it into its 1, 2 or 3 parts. Rejoining on ・ restores the canonical
        # form, which is exactly what SenseReference.target documents itself as holding.
        for kind, key in (("xref", "related"), ("ant", "antonym")):
            for parts in (sense.get(key) or []):
                conn.execute(
                    "INSERT INTO sense_references (sense_id, type, target) VALUES (?, ?, ?)",
                    (sense_id, kind, join_reference_target(parts)),
                )

        # lsource loanword origin records.
        for ls in (sense.get("languageSource") or []):
            lang = ls.get("lang") or ""
            wasei = 1 if ls.get("wasei") else 0
            ls_type = "full" if ls.get("full") else "part"
            content = ls.get("value")
            conn.execute(
                "INSERT INTO lsource (sense_id, lang, ls_wasei, ls_type, content) VALUES (?, ?, ?, ?, ?)",
                (sense_id, lang, wasei, ls_type, content),
            )


def import_wordfreq(conn):
    # Populates wordfreq_zipf on kanji and kana_forms rows using the wordfreq Python package.
    #
    # This is a REQUIRED build phase, not an optional one. wordfreq is the ONLY frequency signal
    # for words usually written in kana (この, その, する, こと …) on the entry level: the frequency list's
    # kanji-context rank describes their rare kanji spelling, not the everyday kana surface. A build without wordfreq silently produces an
    # all-NULL wordfreq_zipf column, which mislabels those extremely common words as "Rare" and
    # misorders their homographs — the exact bug this guard exists to prevent. So a missing package
    # is a hard error, never a silent skip. Install deps: pip install -r requirements.txt.
    try:
        from wordfreq import zipf_frequency
    except ImportError as exc:
        raise RuntimeError(
            "wordfreq is required to build dictionary.sqlite but is not installed. Install the "
            "build dependencies (ideally into ./.venv): pip install -r requirements.txt "
            "— or: pip install wordfreq mecab-python3 ipadic."
        ) from exc

    print("  Importing wordfreq Zipf scores...")

    cur = conn.execute("SELECT id, text FROM kanji")
    kanji_rows = cur.fetchall()
    for kanji_id, text in kanji_rows:
        score = zipf_frequency(text, "ja")
        conn.execute("UPDATE kanji SET wordfreq_zipf = ? WHERE id = ?", (score if score > 0 else None, kanji_id))

    cur = conn.execute("SELECT id, text FROM kana_forms")
    kana_rows = cur.fetchall()
    for kana_id, text in kana_rows:
        score = zipf_frequency(text, "ja")
        conn.execute("UPDATE kana_forms SET wordfreq_zipf = ? WHERE id = ?", (score if score > 0 else None, kana_id))

    print(f"  Done: {len(kanji_rows)} kanji, {len(kana_rows)} kana forms scored")


def import_entry_decomposition(conn):
    # Records how each multi-word headword breaks into its pieces, so the word screen can show
    # おとなになる as おとな + に + なる with each piece tappable.
    #
    # MeCab is the only source in the manifest that knows this. JMdict has no compositional
    # field (an expression carries "exp" and its glosses, nothing structural), its xrefs are
    # editorial "see also" pointers, and UniDic's lexicon is per-token — none of them decompose
    # anything. A morphological analyzer does exactly this job.
    #
    # Build time, not runtime: an entry's decomposition never changes, and the app has no MeCab
    # to ask.
    import shutil
    import subprocess

    mecab_path = shutil.which("mecab")
    if mecab_path is None:
        print("  mecab CLI not on PATH — skipping decomposition harvest")
        return

    print("  Harvesting entry decompositions via mecab CLI...")

    # Expression entries are the ones with nothing else to fall back on: a single-word entry's
    # "decomposition" is itself, and its kanji already carry the breakdown a learner needs.
    cur = conn.execute(
        """
        SELECT DISTINCT e.id, f.text FROM entries e
        JOIN senses s ON s.entry_id = e.id AND s.pos LIKE '%exp%'
        JOIN (SELECT entry_id, text FROM kanji UNION ALL SELECT entry_id, text FROM kana_forms) f
          ON f.entry_id = e.id
        """
    )
    targets = [(row[0], row[1]) for row in cur.fetchall() if row[1] and "\n" not in row[1] and "\t" not in row[1]]
    if not targets:
        print("  No expression headwords to decompose")
        return

    # One surface per input line, __EOS__ terminating each line's token list, so output groups
    # line up with input by position.
    # %m = surface, %f[0] = POS, %f[6] = base form, %f[7] = reading (katakana).
    proc = subprocess.run(
        [
            mecab_path,
            "--node-format=%m\t%f[0]\t%f[6]\t%f[7]\n",
            "--unk-format=%m\t%f[0]\t*\t*\n",
            "--eos-format=__EOS__\n",
        ],
        input="\n".join(surface for _, surface in targets) + "\n",
        capture_output=True,
        text=True,
        check=True,
    )

    # Parse every target first; rows are built afterwards because a kana-only headword is
    # decomposed from its kanji form (below), which needs the other targets' parses.
    parses = {}
    index = 0
    pieces = []
    for line in proc.stdout.splitlines():
        if line == "__EOS__":
            if index < len(targets):
                parses[targets[index]] = pieces
            index += 1
            pieces = []
            continue
        parts = line.split("\t")
        if len(parts) >= 4:
            pieces.append((parts[0], parts[1], parts[2], parts[3]))

    def to_hiragana(text):
        # MeCab readings are katakana; ー and anything outside the katakana block pass through.
        return "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in text)

    def split_as_pieces(pieces):
        # Dictionary-split pieces carry no POS or base form, only their text.
        return [(p, "", "*", "*") for p in pieces] if pieces else None

    def is_kana_only(text):
        return not any("\u4e00" <= c <= "\u9fff" or c == "々" for c in text)

    # MeCab is unreliable on unwritten-in-kanji text: いつだって parses as い(いる) + つ(auxiliary) +
    # だって, and きにする as き(verb) + に + する. Its kanji-form parse is the trustworthy one,
    # so a kana headword that has a kanji form takes that form's piece boundaries, each piece
    # shown as its reading. When no kanji form's readings rebuild the kana headword exactly
    # (いつだって: 何時 is read いつ, MeCab reads 何+時 as なん+じ) there is no honest breakdown,
    # and none is stored rather than a wrong one.
    kanji_forms = {}
    for entry_id, text in conn.execute("SELECT entry_id, text FROM kanji"):
        kanji_forms.setdefault(entry_id, []).append(text)

    # Dictionary segmentation, the fallback when MeCab's parse is wrong: the fewest pieces that
    # are each a headword, ties broken by the summed word frequency. いつだって → いつ + だって,
    # where MeCab says い + つ + だって. The whole headword is not allowed as a piece, so a result
    # is always a real split; None when the text cannot be covered.
    zipf = {}
    for table in ("kana_forms", "kanji"):
        for text, z in conn.execute(f"SELECT text, MAX(COALESCE(wordfreq_zipf, 0)) FROM {table} GROUP BY text"):
            zipf[text] = max(zipf.get(text, 0), z)

    def dictionary_split(text):
        # best[i] = (piece count, -frequency sum, pieces) covering text[:i].
        best = [None] * (len(text) + 1)
        best[0] = (0, 0.0, [])
        for end in range(1, len(text) + 1):
            for start in range(end):
                if best[start] is None or (start == 0 and end == len(text)):
                    continue
                piece = text[start:end]
                if piece not in zipf:
                    continue
                count, neg_freq, pieces = best[start]
                candidate = (count + 1, neg_freq - zipf[piece], pieces + [piece])
                if best[end] is None or candidate[:2] < best[end][:2]:
                    best[end] = candidate
        return best[len(text)][2] if best[len(text)] and len(best[len(text)][2]) > 1 else None

    # A one-character verb or auxiliary inside a kana-only parse is how the い + つ error shows.
    def has_stray_stem(parsed):
        return any(len(piece) == 1 and pos in ("動詞", "助動詞") for piece, pos, _b, _r in parsed)

    kana_surfaces = {}
    for entry_id, text in conn.execute("SELECT entry_id, text FROM kana_forms"):
        kana_surfaces.setdefault(entry_id, set()).add(text)

    rows = []
    for (entry_id, surface), parsed in parses.items():
        if is_kana_only(surface):
            if entry_id in kanji_forms:
                # Kana headword with a kanji form: the kanji parse's boundaries, shown as readings.
                parsed = None
                for kanji_form in kanji_forms[entry_id]:
                    candidate = parses.get((entry_id, kanji_form))
                    if candidate and "".join(to_hiragana(r) for _, _, _, r in candidate) == surface:
                        parsed = [(to_hiragana(r), pos, base, r) for _, pos, base, r in candidate]
                        break
                if parsed is None:
                    parsed = split_as_pieces(dictionary_split(surface))
            elif has_stray_stem(parsed):
                alternative = dictionary_split(surface)
                if alternative and len(alternative) < len(parsed):
                    parsed = split_as_pieces(alternative)
        else:
            # Kanji headword: MeCab's reading must rebuild one of the entry's kana forms, or it
            # split a word it does not know (何時 → 何 + 時, read なん + じ rather than いつ).
            reading = "".join(to_hiragana(r) for _, _, _, r in parsed)
            if reading not in kana_surfaces.get(entry_id, ()):
                parsed = split_as_pieces(dictionary_split(surface))
        # A single-piece parse says the analyzer found no internal structure — storing it would
        # make the UI draw a one-chip "breakdown" that repeats the headword.
        if parsed and len(parsed) > 1:
            offset = 0
            for order, (piece, pos, base, _reading) in enumerate(parsed):
                lemma = base if base not in ("*", "", piece) else None
                rows.append((entry_id, surface, order, piece, lemma, pos, offset, offset + len(piece)))
                offset += len(piece)

    # MeCab normalizes some characters, so a parse whose pieces do not rebuild the headword
    # exactly would give the UI offsets that slice the wrong text. Drop those rather than
    # render a breakdown that does not match what is on screen.
    verified = []
    by_key = {}
    for row in rows:
        by_key.setdefault((row[0], row[1]), []).append(row)
    for (entry_id, surface), group in by_key.items():
        if "".join(r[3] for r in sorted(group, key=lambda r: r[2])) == surface:
            verified.extend(group)

    conn.executemany(
        "INSERT INTO entry_decomposition (entry_id, surface, order_index, piece, lemma, pos, start, end)"
        " VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
        verified,
    )
    dropped = len(by_key) - len({(r[0], r[1]) for r in verified})
    print(f"  Done: {len({(r[0], r[1]) for r in verified})} headwords decomposed"
          f" ({len(verified)} pieces){f', {dropped} dropped as non-reconstructing' if dropped else ''}")


# Readings of a numeral before a counter, longest first so きゅう is not read as く. Value -> spellings.
NUMERAL_PREFIXES = {
    1: ["いっ", "いち"], 2: ["に"], 3: ["さん"], 4: ["よん", "よ", "し"], 5: ["ご"], 6: ["ろっ", "ろく"],
    7: ["なな", "しち"], 8: ["はっ", "はち"], 9: ["きゅう", "く"], 10: ["じゅっ", "じっ", "じゅう"],
}
DEFAULT_NUMERAL_READING = {1: "いち", 2: "に", 3: "さん", 4: "よん", 5: "ご", 6: "ろく", 7: "なな", 8: "はち", 9: "きゅう"}
# Counter surface -> surface it is ranked as, for the frequency materializers (digit compounds have no
# rank of their own).
COUNTER_COMPOUND_RANK_SOURCE = {}
HIRAGANA_PLAIN_TO_SEMIVOICED = dict(zip("はひふへほ", "ぱぴぷぺぽ"))
GEMINATING_ONSETS = set("かきくけこさしすせそたちつてとぱぴぷぺぽ")


def counter_numeral_classes(prefix):
    # How a numeral reading ends decides what the counter's first sound does: ん (さん), a geminate
    # っ (いっ), or anything else.
    if prefix.endswith("ん"):
        return "n"
    if prefix.endswith("っ"):
        return "x"
    return "v"


def counter_lexical_readings(conn, counter_kanji, counter_entry_ids):
    # What JMdict itself records for 一..十 + this counter: value -> (numeral prefix, remainder).
    # Returns None when some listed compound has a numeral reading outside NUMERAL_PREFIXES (一人
    # ひとり, 三日 みっか): an irregular counter is not composed.
    lexical = {}
    for value, kanji_numeral in enumerate("一二三四五六七八九十", start=1):
        rows = conn.execute(
            """SELECT DISTINCT kf.text FROM kanji k
               JOIN kanji_kana_links l ON l.kanji_id = k.id JOIN kana_forms kf ON kf.id = l.kana_id
               WHERE k.text = ? AND k.info IS NOT 'sK' AND (kf.info IS NULL OR kf.info NOT LIKE '%sk%')
               ORDER BY kf.id""",
            (kanji_numeral + counter_kanji,),
        ).fetchall()
        if not rows:
            continue
        found = None
        for (reading,) in rows:
            for prefix in NUMERAL_PREFIXES[value]:
                if reading.startswith(prefix) and len(reading) > len(prefix):
                    found = (prefix, reading[len(prefix):])
                    break
            if found:
                break
        if found is None:
            return None
        lexical[value] = found
    return lexical


def compose_counter_reading(number, counter_reading, lexical):
    # The reading of `number` (1-99) + counter, from the counter's own recorded sound changes
    # (lexical) and, where it records none for a class of numerals, the plain default.
    remainder = {}
    geminates = None
    for prefix, rest in lexical.values():
        cls = counter_numeral_classes(prefix)
        remainder.setdefault(cls, rest)
        if cls == "x":
            geminates = True
    for value, (prefix, rest) in lexical.items():
        if value in (1, 6, 8, 10) and counter_numeral_classes(prefix) == "v":
            geminates = False if geminates is None else geminates
    onset = counter_reading[0]
    default_x = HIRAGANA_PLAIN_TO_SEMIVOICED.get(onset, onset) + counter_reading[1:]
    if geminates is None:
        geminates = onset in GEMINATING_ONSETS or onset in HIRAGANA_PLAIN_TO_SEMIVOICED
    rest_x = remainder.get("x", default_x if geminates else counter_reading)
    rest_n = remainder.get("n", rest_x if rest_x != counter_reading and geminates else counter_reading)
    rest_v = remainder.get("v", counter_reading)

    tens, unit = divmod(number, 10)
    tens_reading = "" if tens == 0 else ("じゅう" if tens == 1 else DEFAULT_NUMERAL_READING[tens] + "じゅう")
    if unit == 0:
        if geminates:
            return tens_reading[:-1] + "っ" + rest_x
        return tens_reading + rest_v
    lexical_unit = lexical.get(unit)
    unit_reading = lexical_unit[0] if lexical_unit else DEFAULT_NUMERAL_READING[unit]
    if tens > 0 and unit_reading.endswith("っ"):
        unit_reading = {"いっ": "いち", "ろっ": "ろく", "はっ": "はち"}[unit_reading] if unit != 10 else unit_reading
    if unit in (1, 6, 8) and geminates and unit_reading in ("いち", "ろく", "はち"):
        unit_reading = unit_reading[:-1] + "っ"
    cls = counter_numeral_classes(unit_reading)
    rest = {"n": rest_n, "x": rest_x, "v": rest_v}[cls]
    return tens_reading + unit_reading + rest


def add_counter_compounds(conn):
    # Numeral + counter written as one word (3発, 11本, ３分), for counters JMdict has no such
    # compound for: the number belongs to the segment and the whole reads as one (さんぱつ, じゅういっぽん),
    # not a bare number beside a counter. The spellings ride on the counter's entry as search-only
    # forms (sK / sk) linked only to each other, so every lookup path finds them and no reading list
    # shows them. Sound changes come from the compounds JMdict does list for that counter; a counter
    # with an irregular one (日, 人) is left alone.
    existing = {text for (text,) in conn.execute("SELECT text FROM kanji")}
    counters = conn.execute(
        """SELECT DISTINCT e.id, k.text FROM entries e
           JOIN kanji k ON k.entry_id = e.id AND k.info IS NOT 'sK' AND length(k.text) = 1
           JOIN senses s ON s.entry_id = e.id AND (',' || s.pos || ',') LIKE '%,ctr,%'
           WHERE k.text NOT IN ('一','二','三','四','五','六','七','八','九','十')"""
    ).fetchall()
    added = 0
    skipped_irregular = 0
    for entry_id, counter_kanji in counters:
        reading_row = conn.execute(
            """SELECT kf.text, l.frequency_rank FROM kanji k
               JOIN kanji_kana_links l ON l.kanji_id = k.id JOIN kana_forms kf ON kf.id = l.kana_id
               WHERE k.entry_id = ? AND k.text = ? AND (kf.info IS NULL OR kf.info NOT LIKE '%sk%')
               ORDER BY kf.id LIMIT 1""",
            (entry_id, counter_kanji),
        ).fetchone()
        if reading_row is None:
            continue
        counter_reading, counter_rank = reading_row
        lexical = counter_lexical_readings(conn, counter_kanji, {entry_id})
        if lexical is None:
            skipped_irregular += 1
            continue
        for number in range(1, 100):
            digits = str(number)
            surfaces = [digits + counter_kanji, "".join(chr(ord(ch) + 0xFEE0) for ch in digits) + counter_kanji]
            if number <= 10:
                surfaces.append("一二三四五六七八九十"[number - 1] + counter_kanji)
            surfaces = [surface for surface in surfaces if surface not in existing]
            if not surfaces:
                continue
            reading = compose_counter_reading(number, counter_reading, lexical)
            kana_id = conn.execute(
                "INSERT INTO kana_forms (text, entry_id, priority, info, re_nokanji) VALUES (?, ?, NULL, 'sk', 0)",
                (reading, entry_id),
            ).lastrowid
            for surface in surfaces:
                kanji_id = conn.execute(
                    "INSERT INTO kanji (text, entry_id, priority, info) VALUES (?, ?, NULL, 'sK')",
                    (surface, entry_id),
                ).lastrowid
                conn.execute(
                    "INSERT INTO kanji_kana_links (kanji_id, kana_id, frequency_rank) VALUES (?, ?, ?)",
                    (kanji_id, kana_id, counter_rank),
                )
                existing.add(surface)
                COUNTER_COMPOUND_RANK_SOURCE[surface] = counter_kanji
                added += 1
    print(f"  Done: {added} number+counter spellings added ({skipped_irregular} counters skipped as irregular)")


def import_frequency_ranks(conn):
    # Populates frequency_rank on kanji_kana_links from Jiten's global frequency list (fetched and
    # extracted by ensure_sources; see data-manifest.json). Only Shape B entries without the ㋕ marker
    # are used (kanji expression + kana reading). Jiten gives every reading of a word the same rank,
    # so materialize_surface_readings breaks those ties by JMdict's reading order.
    if not FREQUENCY_PATH.exists():
        raise RuntimeError(f"Frequency list not found at {FREQUENCY_PATH}; see data-manifest.json.")

    print(f"  Importing frequency ranks from {FREQUENCY_PATH.name}...")

    # Build lookup: (kanji_text, kana_text) → (kanji_id, kana_id)
    cur = conn.execute(
        """
        SELECT k.text, kf.text, kkl.kanji_id, kkl.kana_id
        FROM kanji_kana_links kkl
        JOIN kanji k ON k.id = kkl.kanji_id
        JOIN kana_forms kf ON kf.id = kkl.kana_id
        """
    )
    link_map = {}
    for kanji_text, kana_text, kanji_id, kana_id in cur.fetchall():
        link_map[(kanji_text, kana_text)] = (kanji_id, kana_id)

    with open(FREQUENCY_PATH, "r", encoding="utf-8") as f:
        rows = json.load(f)

    updated = 0
    for row in rows:
        if len(row) < 3 or row[1] != "freq":
            continue

        payload = row[2]

        # Shape A: kana-only entry — no "reading" key. Not imported into kanji_kana_links.
        if "reading" not in payload:
            continue

        # Shape B: kanji expression with kana reading.
        # Only import non-㋕ entries (the kanji-context rank).
        freq_info = payload.get("frequency", {})
        display = freq_info.get("displayValue", "")
        if display.endswith("㋕"):
            continue

        kanji_text = row[0]
        kana_text = payload.get("reading", "")
        rank = freq_info.get("value")

        if rank is None:
            continue

        key = (kanji_text, kana_text)
        if key in link_map:
            kanji_id, kana_id = link_map[key]
            conn.execute(
                "UPDATE kanji_kana_links SET frequency_rank = ? WHERE kanji_id = ? AND kana_id = ?",
                (rank, kanji_id, kana_id),
            )
            updated += 1

    print(f"  Done: {updated} kanji_kana_links updated with frequency rank")

    # A digit spelling (1発) is the same word as its kanji form (一発): it takes that form's rank per
    # reading, or the segmenter would price it as an unseen word and split the number off.
    inherited = 0
    digit_forms = conn.execute(
        "SELECT id, entry_id, text FROM kanji WHERE info = 'sK' AND (text GLOB '[0-9]*' OR text GLOB '[０-９]*')"
    ).fetchall()
    for digit_id, entry_id, digit_text in digit_forms:
        # The original spells the same remainder behind a kanji numeral (一 + 発 for 1発).
        for original_id, original_text in conn.execute(
            "SELECT id, text FROM kanji WHERE entry_id = ? AND id <> ? AND info IS NOT 'sK'", (entry_id, digit_id)
        ).fetchall():
            if original_text[1:] != digit_text[1:] or original_text[0] not in NUMERAL_DIGITS:
                continue
            inherited += conn.execute(
                """UPDATE kanji_kana_links SET frequency_rank = (
                       SELECT o.frequency_rank FROM kanji_kana_links o
                       WHERE o.kanji_id = ? AND o.kana_id = kanji_kana_links.kana_id)
                   WHERE kanji_id = ? AND frequency_rank IS NULL""",
                (original_id, digit_id),
            ).rowcount
    print(f"  Done: {inherited} digit-spelling links took their kanji form's rank")


def import_kanjidic2(conn):
    # Populates kanji_characters and kanji_readings from the scriptin/jmdict-simplified
    # kanjidic2-all JSON. Readings are nested under readingMeaning.groups[].readings[].
    # File must be downloaded separately; see data-manifest.json.
    if not KANJIDIC2_PATH.exists():
        print(f"  KANJIDIC2 file not found at {KANJIDIC2_PATH} — skipping")
        return

    print(f"  Importing KANJIDIC2 from {KANJIDIC2_PATH.name}...")

    with open(KANJIDIC2_PATH, "r", encoding="utf-8") as f:
        data = json.load(f)

    characters = data.get("characters", [])
    count = 0

    for char in characters:
        literal = char.get("literal")
        if not literal:
            continue

        misc = char.get("misc", {})
        grade = misc.get("grade")
        stroke_counts = misc.get("strokeCounts", [])
        stroke_count = stroke_counts[0] if stroke_counts else None
        freq_mainichi = misc.get("frequency")
        jlpt_level = misc.get("jlptLevel")

        # Kangxi radical: radicals is an array of {type, value} objects.
        radical = None
        for rad in char.get("radicals", []):
            if rad.get("type") == "classical":
                radical = rad.get("value")
                break

        cur = conn.execute(
            "INSERT INTO kanji_characters (literal, grade, stroke_count, freq_mainichi, radical, jlpt_level)"
            " VALUES (?, ?, ?, ?, ?, ?)",
            (literal, grade, stroke_count, freq_mainichi, radical, jlpt_level),
        )
        kanji_char_id = cur.lastrowid

        # Readings: ja_on and ja_kun are in readingMeaning.groups[].readings[].
        # Nanori are a separate flat array at readingMeaning.nanori[].
        reading_meaning = char.get("readingMeaning") or {}
        for group in reading_meaning.get("groups", []):
            for r in group.get("readings", []):
                r_type = r.get("type")
                value = r.get("value")
                if not value or r_type not in ("ja_on", "ja_kun"):
                    continue
                db_type = "on" if r_type == "ja_on" else "kun"
                on_type = r.get("onType") if r_type == "ja_on" else None
                conn.execute(
                    "INSERT INTO kanji_readings (kanji_id, reading, type, on_type) VALUES (?, ?, ?, ?)",
                    (kanji_char_id, value, db_type, on_type),
                )
            for m in group.get("meanings", []):
                lang = m.get("lang")
                meaning = m.get("value")
                if lang and meaning:
                    conn.execute(
                        "INSERT INTO kanji_meanings (kanji_id, lang, meaning) VALUES (?, ?, ?)",
                        (kanji_char_id, lang, meaning),
                    )

        for nanori in reading_meaning.get("nanori", []):
            if nanori:
                conn.execute(
                    "INSERT INTO kanji_readings (kanji_id, reading, type, on_type) VALUES (?, ?, 'nanori', NULL)",
                    (kanji_char_id, nanori),
                )

        for variant in misc.get("variants", []):
            v_type = variant.get("type")
            v_value = variant.get("value")
            if v_type and v_value:
                conn.execute(
                    "INSERT INTO kanji_variants (kanji_id, type, value) VALUES (?, ?, ?)",
                    (kanji_char_id, v_type, v_value),
                )

        count += 1

    print(f"  Done: {count} kanji characters imported")


# Imports JMnedict (proper names) into name_entries / name_forms: one entry per name with its JMnedict
# type tags (surname, place, fem…) and English renderings, and one form row per written surface and
# reading the entry pairs (a reading restricted to some kanji pairs with those only; a kana-only name
# is its own surface). Separate from entries/kanji/kana_forms on purpose: the trie, the segmenter and
# every word lookup read those, and 743k names would merge ordinary text (中, あい) into names.
# JMnedict carries no frequency, and its entry order puts rare readings first (鈴木 すすき before
# すずき), so each form gets a rank: 0 when its reading is the one MeCab's IPA dictionary gives the
# surface (the usual reading of a common name), 1 otherwise. The lookup sheet sorts on it.
def import_names(conn):
    if not JMNEDICT_PATH.exists():
        print(f"  JMnedict file not found at {JMNEDICT_PATH} — skipping")
        return
    conn.executescript(
        """
        CREATE TABLE name_entries (
            id INTEGER PRIMARY KEY,
            types TEXT NOT NULL,
            gloss TEXT NOT NULL
        );
        CREATE TABLE name_forms (
            surface TEXT NOT NULL,
            reading TEXT NOT NULL,
            entry_id INTEGER NOT NULL REFERENCES name_entries(id),
            rank INTEGER NOT NULL
        );
        """
    )
    with open(JMNEDICT_PATH, "r", encoding="utf-8") as f:
        words = json.load(f)["words"]
    entry_rows, form_rows = [], []
    for word in words:
        entry_id = int(word["id"])
        types = []
        glosses = []
        for translation in word["translation"]:
            types += [t for t in translation["type"] if t not in types]
            glosses += [t["text"] for t in translation["translation"] if t["lang"] == "eng" and t["text"] not in glosses]
        entry_rows.append((entry_id, ",".join(types), "; ".join(glosses)))
        kanji = [k["text"] for k in word["kanji"]]
        for kana in word["kana"]:
            applies = kanji if kana["appliesToKanji"] == ["*"] else [k for k in kanji if k in kana["appliesToKanji"]]
            for surface in applies:
                form_rows.append((surface, kana["text"], entry_id))
            if not kanji:
                form_rows.append((kana["text"], kana["text"], entry_id))
    usual = mecab_readings(sorted({surface for surface, _, _ in form_rows}))
    form_rows = [(surface, reading, entry_id, 0 if usual.get(surface) == reading else 1)
                 for surface, reading, entry_id in form_rows]
    conn.executemany("INSERT INTO name_entries VALUES (?, ?, ?)", entry_rows)
    conn.executemany("INSERT INTO name_forms VALUES (?, ?, ?, ?)", form_rows)
    conn.execute("CREATE INDEX idx_name_forms_surface ON name_forms(surface)")
    print(f"  {len(entry_rows)} names, {len(form_rows)} written forms, "
          f"{sum(1 for row in form_rows if row[3] == 0)} with MeCab's usual reading")
    materialize_segmenter_names(conn)


# The name spellings the segmenter loads as lattice edges (Segmenter+Names.swift), filtered here once
# instead of on every app launch: two or more characters, no hiragana, some kanji or all katakana.
# Single characters (中, 森) and hiragana names (まこと) are nearly always ordinary words. A name that
# splits into another name plus a dictionary suffix (森氏 = 森 + 氏) is left out unless one of its
# readings is the usual one (name_forms.rank 0: 田中, 富良野市 stay), since in running text it is the
# name and the suffix. The script tests match ScriptClassifier.swift (isKanjiScalar, isPureKatakana).
def materialize_segmenter_names(conn):
    def has_hiragana(text):
        return any(0x3041 <= ord(ch) <= 0x309F for ch in text)

    def has_kanji(text):
        return any(0x4E00 <= ord(ch) <= 0x9FFF or 0x3400 <= ord(ch) <= 0x4DBF or 0xF900 <= ord(ch) <= 0xFAFF
                   for ch in text)

    def is_pure_katakana(text):
        return bool(text) and all(0x30A0 <= ord(ch) <= 0x30FF for ch in text)

    all_names = {row[0] for row in conn.execute("SELECT DISTINCT surface FROM name_forms")}
    usual = {row[0] for row in conn.execute("SELECT DISTINCT surface FROM name_forms WHERE rank = 0")}
    suffixes = {row[0] for row in conn.execute(
        "SELECT DISTINCT k.text FROM kanji k JOIN senses s ON s.entry_id = k.entry_id WHERE s.pos LIKE '%suf%'")}

    def is_name_plus_suffix(text):
        return any(text[split:] in suffixes and text[:split] in all_names for split in range(1, len(text)))

    kept = sorted(
        surface for surface in all_names
        if len(surface) >= 2 and not has_hiragana(surface)
        and (has_kanji(surface) or is_pure_katakana(surface))
        and (surface in usual or not is_name_plus_suffix(surface))
    )
    conn.execute("CREATE TABLE segmenter_names (surface TEXT PRIMARY KEY) WITHOUT ROWID")
    conn.executemany("INSERT INTO segmenter_names VALUES (?)", ((surface,) for surface in kept))
    print(f"  {len(kept)} name spellings for the segmenter")


# The hiragana reading MeCab (IPA dictionary) gives each surface: its tokens' readings joined, or
# nothing when a token has no reading (unknown to MeCab). Used to rank JMnedict's readings.
def mecab_readings(surfaces):
    surfaces = [s for s in surfaces if s and "\n" not in s and "\t" not in s]
    proc = subprocess.run(
        [shutil.which("mecab"), "--node-format=%f[7]\n", "--unk-format=*\n", "--eos-format=__EOS__\n"],
        input="\n".join(surfaces) + "\n", capture_output=True, text=True, check=True,
    )
    readings, pieces, index = {}, [], 0
    for line in proc.stdout.splitlines():
        if line == "__EOS__":
            if pieces and "*" not in pieces and index < len(surfaces):
                readings[surfaces[index]] = katakana_to_hiragana("".join(pieces))
            pieces, index = [], index + 1
        else:
            pieces.append(line)
    return readings


def import_pitch_accent(conn):
    # Populates pitch_accent from rows derived out of UniDic's kana-accent lexicon
    # (derive_pitch_accent_rows): id, word, kana, kind, accent, morae.
    print("  Importing pitch accent derived from UniDic kana-accent lex.csv...")

    count = 0
    for row_id, word, kana, kind, accent, morae in derive_pitch_accent_rows():
        conn.execute(
            "INSERT INTO pitch_accent (id, word, kana, kind, accent, morae) VALUES (?, ?, ?, ?, ?, ?)",
            (row_id, word, kana, kind or None, accent, morae),
        )
        count += 1

    print(f"  Done: {count} pitch accent entries imported")


# Generates the deinflection rules from UniDic's conjugation data (the archive pitch accent already
# uses), the grammar table and the hand-added exceptions, into deinflection_rules (one row per rule,
# grouped as the lookup sheet captions them) and deinflection_lists (the godan verbs that look
# ichidan, and the steps that are never a dictionary form). The app's Deinflector loads both.
def import_deinflection_rules(conn):
    import importlib.util
    spec = importlib.util.spec_from_file_location("generate_rules", DEINFLECTION_GENERATOR_PATH)
    generate_rules = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(generate_rules)
    entry = load_manifest()["unidic-kana-accent-src"]
    archive = fetch_archive(entry)
    with open_source_member(entry["fetch"], archive) as raw:
        lex_lines = io.TextIOWrapper(raw, encoding="utf-8", newline="")
        rules = generate_rules.build_rules(lex_lines, DEINFLECTION_GRAMMAR_PATH, DEINFLECTION_EXTRAS_PATH, entry["sha256"])
    conn.execute("""
        CREATE TABLE deinflection_rules (
            id INTEGER PRIMARY KEY, rule_group TEXT NOT NULL, kana_in TEXT NOT NULL, kana_out TEXT NOT NULL,
            rules_in TEXT NOT NULL, rules_out TEXT NOT NULL, helper TEXT, source TEXT
        )""")
    conn.execute("CREATE TABLE deinflection_lists (list TEXT NOT NULL, value TEXT NOT NULL)")
    count = 0
    for group, value in rules.items():
        if group == "build" or not (isinstance(value, list) and value and isinstance(value[0], dict)):
            continue
        for rule in value:
            count += 1
            conn.execute(
                "INSERT INTO deinflection_rules VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                (count, group, rule["kanaIn"], rule["kanaOut"], ",".join(rule["rulesIn"]), ",".join(rule["rulesOut"]),
                 rule.get("helper"), rule.get("source")),
            )
    for name in ("nonIchidanRuVerbs", "intermediateForms"):
        for value in rules[name]:
            conn.execute("INSERT INTO deinflection_lists VALUES (?, ?)", (name, value))
    print(f"  Done: {count} deinflection rules")


# ---------------------------------------------------------------------------------------------
# Reading counts by register, and the register classifier
#
# Furigana chooses among a word's readings with Tatoeba's usage counts (ReadingContextTable), which
# are everyday sentences. Web and business writing reads some kanji differently (その後 → ご,
# 方 → かた, 等 → とう), so the dictionary also carries:
#   reading_register_counts (register, kanji, reading, count)
#     web: KWDLC (Kyoto University Web Document Leads Corpus), its training documents (id/train.id;
#       its id/test.id documents are the benchmark's): every morpheme written as its dictionary form
#       whose one kanji run the dictionary lists with several readings, with its annotated reading.
#   register_grams (gram, everyday, web), register_totals (register, grams, vocabulary)
#     Character unigram and bigram counts of each register's text (everyday: Tatoeba's sentences
#     with even ids, the training half; web: KWDLC's training sentences), pruned to grams seen
#     REGISTER_MIN_GRAM_COUNT times; the totals are before pruning. RegisterClassifier (the app) picks
#     a note's register from them by naive Bayes.
# Only counts are stored, never text. Aozora Bunko ruby was tried as a literature register and
# dropped (2026-10-13): editors add ruby where a reading is unusual, so its counts favour わたくし for
# 私 and わけ for 理由, and song lyrics classed as literature read worse.
# ---------------------------------------------------------------------------------------------

REGISTER_KANJI_RUN = re.compile(r'[㐀-䶿一-鿿豈-﫿々〆ヶ]+')
REGISTER_MIN_GRAM_COUNT = 5
REGISTERS = ('everyday', 'web')


# The character unigrams and bigrams RegisterClassifier scores, with ^ and $ marking the ends.
def register_grams(text):
    marked = f'^{text}$'
    return [marked[i:i + 2] for i in range(len(marked) - 1)] + list(marked)


# Kanji runs the dictionary lists with more than one reading: the only ones furigana chooses for.
def kanji_runs_with_several_readings(conn):
    readings = collections.defaultdict(set)
    for surface, reading in conn.execute('SELECT surface, reading FROM surface_readings'):
        readings[surface].add(katakana_to_hiragana(reading))
    return {surface for surface, values in readings.items() if len(values) > 1}


# KWDLC's training sentences from its GitHub archive, each a list of (surface, reading, dictionary
# form) morphemes. A backslash morpheme is KWDLC's escaped space and is skipped.
def kwdlc_training_sentences(archive):
    with zipfile.ZipFile(archive) as z:
        root = z.namelist()[0].split('/')[0]
        for document in z.read(f'{root}/id/train.id').decode().split():
            morphemes = []
            for line in z.read(f'{root}/knp/{document[:13]}/{document}.knp').decode().splitlines():
                if line.startswith('EOS'):
                    if morphemes:
                        yield morphemes
                    morphemes = []
                elif line and line[0] not in '#*+':
                    fields = line.split(' ')
                    if len(fields) > 3 and fields[0] != '\\':
                        morphemes.append((fields[0], fields[1], fields[2]))


# The kanji run of a word with one, and the run's own reading: `reading` less the kana before and
# after it (来る くる → 来, く). (None, None) when the word has no single run or the kana don't match.
def kanji_run_reading(word, reading):
    runs = list(REGISTER_KANJI_RUN.finditer(word))
    if len(runs) != 1:
        return None, None
    before = katakana_to_hiragana(word[:runs[0].start()])
    after = katakana_to_hiragana(word[runs[0].end():])
    reading = katakana_to_hiragana(reading)
    if not reading.startswith(before) or not reading.endswith(after):
        return None, None
    return runs[0].group(), reading[len(before):len(reading) - len(after)] or None


# Builds reading_register_counts, register_grams and register_totals (see the section comment).
# Needs surface_readings and sentence_pairs.
def import_reading_registers(conn):
    manifest = load_manifest()
    kwdlc = fetch_archive(manifest["kwdlc"])
    choosable = kanji_runs_with_several_readings(conn)
    readings = collections.Counter()
    gram_counts = {register: collections.Counter() for register in REGISTERS}

    for (japanese,) in conn.execute('SELECT DISTINCT japanese FROM sentence_pairs WHERE ja_id % 2 = 0'):
        gram_counts['everyday'].update(register_grams(japanese))

    for morphemes in kwdlc_training_sentences(kwdlc):
        gram_counts['web'].update(register_grams(''.join(surface for surface, _, _ in morphemes)))
        for surface, reading, headword in morphemes:
            if surface == headword:
                run, run_reading = kanji_run_reading(surface, reading)
                if run in choosable and run_reading:
                    readings[('web', run, run_reading)] += 1

    conn.execute("""
        CREATE TABLE reading_register_counts (
            register TEXT NOT NULL, kanji TEXT NOT NULL, reading TEXT NOT NULL, count INTEGER NOT NULL,
            PRIMARY KEY (register, kanji, reading)
        )""")
    conn.executemany("INSERT INTO reading_register_counts VALUES (?, ?, ?, ?)",
                     [(r, k, reading, n) for (r, k, reading), n in sorted(readings.items())])
    vocabulary = set().union(*gram_counts.values())
    conn.execute("CREATE TABLE register_totals (register TEXT PRIMARY KEY, grams INTEGER NOT NULL, vocabulary INTEGER NOT NULL)")
    conn.executemany("INSERT INTO register_totals VALUES (?, ?, ?)",
                     [(r, sum(gram_counts[r].values()), len(vocabulary)) for r in REGISTERS])
    conn.execute("""
        CREATE TABLE register_grams (
            gram TEXT PRIMARY KEY, everyday INTEGER NOT NULL, web INTEGER NOT NULL
        ) WITHOUT ROWID""")
    rows = [(g, *(gram_counts[r][g] for r in REGISTERS)) for g in sorted(vocabulary)]
    kept = [row for row in rows if sum(row[1:]) >= REGISTER_MIN_GRAM_COUNT]
    conn.executemany("INSERT INTO register_grams VALUES (?, ?, ?)", kept)
    by_register = collections.Counter()
    for (register, _, _), n in readings.items():
        by_register[register] += n
    print(f"  Done: {by_register['web']} web reading counts ({len(readings)} rows); "
          f"register grams {len(kept)} of {len(vocabulary)} kept")


# Writes the segmenter's transition costs and furigana's reading model (segmenter_transitions,
# reading_contexts, word_vectors), counted and fitted from Tatoeba's Japanese indices and fastText's
# Japanese word vectors by scripts/calibration/usage_tables.py and reading_model.py.
# The word classes come from the app's own code run against this database: segcli is compiled from
# the app's sources and classes every gold token, so the build commits what it has so far first.
# Needs everything the segmenter loads (entries, ranks, deinflection rules, names) and sentence_pairs.
def import_usage_tables(conn):
    sys.path.insert(0, str(USAGE_TABLES_PATH.parent))
    import reading_model
    import usage_tables
    entry = load_manifest()["tatoeba-jpn-indices"]
    archive = fetch_archive(entry)
    sentences = {str(ja_id): japanese for ja_id, japanese in conn.execute("SELECT DISTINCT ja_id, japanese FROM sentence_pairs")}
    conn.commit()
    env = dict(os.environ, DB=str(OUTPUT_DB), KIOKU_CHECKOUT=str(PROJECT_ROOT), SWIFT_DETERMINISTIC_HASHING="1")
    build_log = WORK_DIR / "segcli-build.log"
    with open(build_log, "w") as log:
        if subprocess.run(["zsh", str(SEGCLI_BUILD_PATH)], env=env, stdout=log, stderr=subprocess.STDOUT).returncode != 0:
            raise RuntimeError(f"segcli failed to build; see {build_log}")

    # Segments titles with the shipped segmenter (`segcli run`), one output line per title.
    def segment(titles):
        proc = subprocess.run([str(SEGCLI_PATH), "run"], input="\n".join(titles) + "\n", capture_output=True,
                              text=True, env=env)
        if proc.returncode != 0:
            raise RuntimeError(f"segcli run failed: {proc.stderr[-2000:]}")
        return proc.stdout.split("\n")[:-1]

    # Classes every gold token through `segcli count`, one output line per record.
    def classify(lexical, records):
        lexical_path = WORK_DIR / "usage-lexical.txt"
        lexical_path.write_text("\n".join(lexical) + "\n", encoding="utf-8")
        gold = "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in records)
        proc = subprocess.run([str(SEGCLI_PATH), "count", str(lexical_path)], input=gold, capture_output=True,
                              text=True, env=env)
        if proc.returncode != 0:
            raise RuntimeError(f"segcli count failed: {proc.stderr[-2000:]}")
        return proc.stdout.splitlines()

    # Kanji spellings whose stem reading changes when they inflect (来る → 来て き, いい → 良かった よ):
    # their conjugated tokens can't be read by cropping the headword's reading.
    irregular = {text for (text,) in conn.execute(
        "SELECT DISTINCT k.text FROM kanji k JOIN senses s ON s.entry_id = k.entry_id "
        "WHERE ',' || s.pos || ',' LIKE '%,vk,%' OR ',' || s.pos || ',' LIKE '%,adj-ix,%'")}
    # Every (spelling, hiragana reading) pair the dictionary reads: a token written in another kanji
    # spelling than its headword (身体 for 体) counts under the spelling as written when it is one.
    spellings = {(surface, usage_tables.to_hiragana(reading))
                 for surface, reading in conn.execute("SELECT surface, reading FROM surface_readings")}
    with open_source_member(entry["fetch"], archive) as raw:
        tables = usage_tables.build(io.TextIOWrapper(raw, encoding="utf-8-sig"), sentences, EVAL_DATA_DIR, classify)
    # The reading model: logistic regressions over the words around each ambiguous kanji run, on word
    # vectors cut to the dictionary's spellings (see reading_model.py).
    tokens = list(reading_model.training_tokens(tables["records"], tables["class_lines"], irregular, spellings))
    idf, unseen_idf = reading_model.inverse_document_frequency(tables["records"], tables["class_lines"])
    accepted = {text for (text,) in conn.execute("SELECT text FROM kanji UNION SELECT text FROM kana_forms")}
    vectors_entry = load_manifest()["fasttext-ja-vectors"]
    with open_source_member(vectors_entry["fetch"], fetch_archive(vectors_entry)) as raw:
        vectors = reading_model.read_vectors(io.TextIOWrapper(raw, encoding="utf-8"), accepted)
    # Tatoeba's kana-written spellings of kanji words (様に written ように) as further contexts for the same readings.
    kana_tokens = list(reading_model.training_tokens(tables["records"], tables["class_lines"], irregular, spellings, kana=True))
    readings = reading_model.reading_rows(tokens, vectors, idf, unseen_idf, kana_tokens)
    USAGE_MODEL_INPUTS.update(records=tables["records"], class_lines=tables["class_lines"],
                              vectors=vectors, idf=idf, unseen_idf=unseen_idf)
    conn.execute("BEGIN")
    conn.execute("""
        CREATE TABLE segmenter_transitions (
            previous TEXT NOT NULL, next TEXT NOT NULL, pmi REAL NOT NULL, PRIMARY KEY (previous, next)
        ) WITHOUT ROWID""")
    conn.executemany("INSERT INTO segmenter_transitions VALUES (?, ?, ?)", tables["transitions"])
    conn.execute("""
        CREATE TABLE reading_contexts (
            kanji TEXT NOT NULL, reading TEXT NOT NULL, count INTEGER NOT NULL,
            bias REAL NOT NULL, weights BLOB,
            PRIMARY KEY (kanji, reading)
        ) WITHOUT ROWID""")
    conn.executemany("INSERT INTO reading_contexts VALUES (?, ?, ?, ?, ?)", readings)
    conn.execute("""
        CREATE TABLE word_vectors (
            word TEXT PRIMARY KEY, idf REAL NOT NULL, vector BLOB NOT NULL
        ) WITHOUT ROWID""")
    conn.executemany("INSERT INTO word_vectors VALUES (?, ?, ?)",
                     reading_model.word_vector_rows(vectors, idf, unseen_idf))
    print(f"  Done: {len(tables['transitions'])} transition pairs from {tables['transition_sentences']} sentences; "
          f"{len(readings)} reading rows ({sum(1 for r in readings if r[4])} with a model) from {tables['sentences']}; "
          f"{len(vectors)} word vectors, {len(kana_tokens)} kana-written tokens")


# What import_usage_tables read and import_sense_contexts needs again, once sentence_tokens exists.
USAGE_MODEL_INPUTS = {}


# Sentences kept per entry in sentence_tokens. The app reads an entry's shortest 40 sentences
# (fetchIndexedSentencePairs: ORDER BY LENGTH(japanese) LIMIT 40, then at most 20 shown), so links past
# the shortest 40 sentences are never read. Equal lengths break by ja_id, the order the reader meets them in.
SENTENCE_TOKENS_PER_ENTRY = 40


# Shrinks sentence_tokens to SENTENCE_TOKENS_PER_ENTRY sentences per entry once everything that learns
# from the full table (import_sense_contexts) has run. Function words (の, は, する) hold tens of
# thousands of links each, so the full table is 3.2M rows (~60 MB) of which the app can reach ~260k.
def cap_sentence_tokens(conn):
    before = conn.execute("SELECT COUNT(*) FROM sentence_tokens").fetchone()[0]
    conn.execute("""
        CREATE TABLE sentence_tokens_capped (
            entry_id INTEGER NOT NULL, ja_id INTEGER NOT NULL, surface TEXT NOT NULL,
            PRIMARY KEY (entry_id, ja_id, surface)
        ) WITHOUT ROWID""")
    conn.execute(f"""
        INSERT INTO sentence_tokens_capped
        WITH lengths AS (SELECT ja_id, MIN(LENGTH(japanese)) AS len FROM sentence_pairs GROUP BY ja_id),
        ranked AS (
            SELECT entry_id, ja_id,
                   DENSE_RANK() OVER (PARTITION BY entry_id ORDER BY lengths.len, ja_id) AS position
            FROM (SELECT DISTINCT entry_id, ja_id FROM sentence_tokens) JOIN lengths USING (ja_id)
        )
        SELECT st.entry_id, st.ja_id, st.surface
        FROM sentence_tokens st
        JOIN ranked r ON r.entry_id = st.entry_id AND r.ja_id = st.ja_id
        WHERE r.position <= {SENTENCE_TOKENS_PER_ENTRY}
        ORDER BY st.entry_id, st.ja_id, st.surface""")
    conn.execute("DROP TABLE sentence_tokens")
    conn.execute("ALTER TABLE sentence_tokens_capped RENAME TO sentence_tokens")
    after = conn.execute("SELECT COUNT(*) FROM sentence_tokens").fetchone()[0]
    print(f"  Done: {after} entry-sentence links kept of {before}")


# Writes sense_contexts: for words whose sense the surrounding words reliably give away, the model that
# picks it (scripts/calibration/sense_model.py). Runs after import_sentence_tokens, whose rows say which
# entry each Tatoeba token is; tokens listed under several entries are left out.
def import_sense_contexts(conn):
    import sense_model
    labels, shared = {}, set()
    for entry_id, ja_id, surface in conn.execute("SELECT entry_id, ja_id, surface FROM sentence_tokens"):
        if labels.setdefault((int(ja_id), surface), entry_id) != entry_id:
            shared.add((int(ja_id), surface))
    for key in shared:
        del labels[key]
    sense_ids = {}
    for entry_id, sense_id in conn.execute("SELECT entry_id, id FROM senses ORDER BY entry_id, id"):
        sense_ids.setdefault(entry_id, []).append(sense_id)
    entry = load_manifest()["tatoeba-jpn-indices"]
    with open_source_member(entry["fetch"], fetch_archive(entry)) as raw:
        numbers = sense_model.sense_numbers(io.TextIOWrapper(raw, encoding="utf-8-sig"))
    rows, summary = sense_model.rows(labels=labels, numbers=numbers, sense_ids=sense_ids, **USAGE_MODEL_INPUTS)
    conn.execute("""
        CREATE TABLE sense_contexts (
            entry_id INTEGER NOT NULL, sense_id INTEGER NOT NULL, bias REAL NOT NULL, weights BLOB NOT NULL,
            PRIMARY KEY (entry_id, sense_id)
        ) WITHOUT ROWID""")
    conn.executemany("INSERT INTO sense_contexts VALUES (?, ?, ?, ?)", rows)
    print(f"  Done: {summary}")


# Writes wordnet_words and wordnet_links (wordnet_import.py), which name how a related word relates,
# and entry_tags, the subject tag shown on a word.
def import_wordnet_relations(conn):
    import wordnet_import
    manifest = load_manifest()
    japanese, english = manifest["japanese-wordnet"], manifest["english-wordnet"]
    with open_source_member(japanese["fetch"], fetch_archive(japanese)) as ja_stream, \
         open_source_member(english["fetch"], fetch_archive(english)) as en_stream:
        conn.execute("""
            CREATE TABLE wordnet_words (
                word TEXT NOT NULL, synset INTEGER NOT NULL, PRIMARY KEY (word, synset)
            ) WITHOUT ROWID""")
        conn.execute("""
            CREATE TABLE wordnet_links (
                synset INTEGER NOT NULL, relation TEXT NOT NULL, target INTEGER NOT NULL,
                PRIMARY KEY (synset, relation, target)
            ) WITHOUT ROWID""")
        conn.execute("CREATE TABLE entry_tags (entry_id INTEGER PRIMARY KEY, tag TEXT NOT NULL)")
        wordnet_import.import_wordnet(conn, ja_stream, en_stream)


# Writes phrase_readings (phrase, kanji, reading): how a kanji reads inside JMdict's set phrases, so
# furigana can tell a reading that makes the text spell a phrase (態をみろ read ざま is ざまをみろ) from
# kana that only happen to line up with one (保 も + に → にも). For every expression entry, each kanji
# spelling is aligned with each kana spelling: the kanji runs become groups between the spelling's
# kana (様を見ろ against ざまをみろ: 様 = ざま, 見 = み). A run's other kanji spellings that JMdict
# reads the same way join it (様 and 態 are both ざま in one entry). One row per spelling of the phrase,
# kana or kanji, as the lattice matches it, and per run and reading; kana-only phrases have none.
def import_phrase_readings(conn):
    kanji_run = re.compile(r'[㐀-䶿一-鿿豈-﫿々]+')
    phrases = collections.defaultdict(lambda: (set(), set()))
    exp = "SELECT DISTINCT entry_id FROM senses WHERE ',' || pos || ',' LIKE '%,exp,%'"
    for entry_id, text in conn.execute(f"SELECT entry_id, text FROM kanji WHERE entry_id IN ({exp})"):
        phrases[entry_id][0].add(text)
    for entry_id, text in conn.execute(f"SELECT entry_id, text FROM kana_forms WHERE entry_id IN ({exp})"):
        phrases[entry_id][1].add(text)
    rows, aligned = set(), set()
    for kanji_forms, kana_forms in phrases.values():
        for form in kanji_forms:
            runs = kanji_run.findall(form)
            if not runs:
                continue
            # The spelling split into kanji runs and the kana between them (re.split keeps the runs).
            parts = [part for part in re.split(f'({kanji_run.pattern})', form) if part]
            pattern = re.compile('^' + ''.join('(.+?)' if kanji_run.fullmatch(part) else re.escape(katakana_to_hiragana(part))
                                               for part in parts) + '$')
            for kana in kana_forms:
                match = pattern.match(katakana_to_hiragana(kana))
                if not match:
                    continue
                for run, reading in zip(runs, match.groups()):
                    aligned.add((run, reading))
                    for spelling in kanji_forms | kana_forms:
                        rows.add((spelling, run, reading))
    # The other kanji spellings of each run's word at that reading.
    alternates = collections.defaultdict(set)
    spellings_by_entry = collections.defaultdict(set)
    for entry_id, text in conn.execute("SELECT entry_id, text FROM kanji"):
        if kanji_run.fullmatch(text):
            spellings_by_entry[entry_id].add(text)
    readings_by_entry = collections.defaultdict(set)
    for entry_id, text in conn.execute("SELECT entry_id, text FROM kana_forms"):
        readings_by_entry[entry_id].add(katakana_to_hiragana(text))
    for entry_id, spellings in spellings_by_entry.items():
        if len(spellings) < 2:
            continue
        for reading in readings_by_entry[entry_id]:
            for spelling in spellings:
                if (spelling, reading) in aligned:
                    alternates[(spelling, reading)] |= spellings - {spelling}
    for phrase, run, reading in list(rows):
        for other in alternates.get((run, reading), ()):
            rows.add((phrase, other, reading))
    conn.execute("DROP TABLE IF EXISTS phrase_readings")
    conn.execute("""
        CREATE TABLE phrase_readings (
            phrase TEXT NOT NULL, kanji TEXT NOT NULL, reading TEXT NOT NULL, PRIMARY KEY (phrase, kanji, reading)
        ) WITHOUT ROWID""")
    conn.executemany("INSERT INTO phrase_readings VALUES (?, ?, ?)", sorted(rows))
    print(f"  Done: {len(rows)} phrase readings from {len(phrases)} expressions")


# The ruby a token's kanji runs take in a sentence: (offset in the surface, run length, reading) for
# each run, from the headword's reading (`lemma_reading`, hiragana). The reading is cut at the
# headword's own okurigana (見積り: みつもり -> 見積 = みつも), so a conjugated surface (見積もり, 戻って) takes the
# same run reading as its dictionary form. Nothing when the headword has anything but kanji and kana
# (ヶ月, 3発), when the reading does not fit the headword, or when the surface does not begin with the
# headword's kanji (来る -> 来て changes its stem, 為る -> し loses it). An honorific お/ご before the
# surface (お贈り for 贈る) shifts the runs by one.
SENTENCE_KANJI_RUN = re.compile(r"[㐀-䶿一-鿿豈-﫿々]+")
SENTENCE_KANA_OR_KANJI = re.compile(r"^[㐀-䶿一-鿿豈-﫿々ぁ-ゖァ-ヺー]+$")


def token_ruby(head, surface, lemma_reading):
    runs = list(SENTENCE_KANJI_RUN.finditer(head))
    if not runs or SENTENCE_KANA_OR_KANJI.match(head) is None or head.endswith("来る"):
        return []
    to_hiragana = lambda text: "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in text)
    pattern, cursor = "^", 0
    for run in runs:
        pattern += re.escape(to_hiragana(head[cursor:run.start()])) + "(.+?)"
        cursor = run.end()
    pattern += re.escape(to_hiragana(head[cursor:])) + "$"
    fit = re.match(pattern, lemma_reading)
    if fit is None:
        return []
    kanji_part = head[:runs[-1].end()]
    if surface.startswith(kanji_part):
        base = 0
    elif len(surface) > 1 and surface[0] in "おご" and surface[1:].startswith(kanji_part):
        base = 1
    else:
        return []
    return [(base + run.start(), run.end() - run.start(), fit.group(i + 1)) for i, run in enumerate(runs)]


# Writes sentence_tokens (entry_id, ja_id, surface): which dictionary entries each Tatoeba sentence uses
# and how it is written there (突きつけられた for 突きつける), which the example list highlights,
# so a word's examples are the sentences that contain the word, not every sentence that merely
# contains its spelling (痛み inside 痛みます, which is 痛む). Tatoeba's Japanese indices tokenize every
# sentence into JMdict headwords, marking a reading where a headword has several (方(かた)) and the
# JMdict sequence number where two entries share both (が(#2028930)). A token resolves to the entry
# with that sequence number, else to the entries holding its headword (a kanji or kana form), narrowed
# to those with its reading when that leaves any. A headword shared by several entries keeps all of
# them. A surface led by an honorific お/ご/御 that the entry's own forms don't begin with is stored
# without it. Needs entries, kanji, kana_forms and sentence_pairs.
# Also writes sentence_ruby (ja_id, loc, len, reading): the ruby of each token's kanji runs, as UTF-16
# locations in the sentence, so an example sentence shows the readings the index gives it instead of the
# segmenter's guess. A token takes its reading from the index when it carries one, else from its
# entries when they all agree on a single kana form; any other token gets no row and is read by the
# resolver as usual. A token is placed by searching for its surface after the previous token (the index
# drops punctuation), and left out when it is not found near there.
def import_sentence_tokens(conn):
    entry = load_manifest()["tatoeba-jpn-indices"]
    archive = fetch_archive(entry)
    token_pattern = re.compile(r"^(?P<head>[^(\[{~|]+)(?:\|\d+)?(?:\((?P<read>[^)]*)\))?(?:\[\d+\])?(?:\{(?P<surf>[^}]*)\})?")

    def hiragana(text):
        return "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in text)

    sequence_to_id = dict(conn.execute("SELECT ent_seq, id FROM entries"))
    by_head = {}
    kana_of = {}
    initials_of = {}
    for text, entry_id in conn.execute("SELECT text, entry_id FROM kanji"):
        by_head.setdefault(text, set()).add(entry_id)
        initials_of.setdefault(entry_id, set()).add(text[:1])
    for text, entry_id in conn.execute("SELECT text, entry_id FROM kana_forms"):
        by_head.setdefault(text, set()).add(entry_id)
        kana_of.setdefault(entry_id, set()).add(hiragana(text))
        initials_of.setdefault(entry_id, set()).add(text[:1])
    sentence_ids = {ja_id for (ja_id,) in conn.execute("SELECT DISTINCT ja_id FROM sentence_pairs")}

    rows = set()
    ruby_rows = set()
    sentence_text = dict(conn.execute("SELECT ja_id, japanese FROM sentence_pairs"))
    unresolved = 0
    with open_source_member(entry["fetch"], archive) as raw:
        for line in io.TextIOWrapper(raw, encoding="utf-8-sig"):
            fields = line.rstrip("\n").split("\t")
            if len(fields) < 3 or fields[0].isdigit() is False or int(fields[0]) not in sentence_ids:
                continue
            ja_id = int(fields[0])
            text = sentence_text.get(ja_id, "")
            text_cursor = 0
            for token in fields[2].split():
                match = token_pattern.match(token)
                if match is None:
                    unresolved += 1
                    continue
                reading = match.group("read") or ""
                if reading.startswith("#"):
                    entry_id = sequence_to_id.get(int(reading[1:]) if reading[1:].isdigit() else -1)
                    candidates = {entry_id} if entry_id is not None else set()
                else:
                    candidates = by_head.get(match.group("head"), set())
                    if reading:
                        wanted = hiragana(reading)
                        candidates = {c for c in candidates if wanted in kana_of.get(c, ())} or candidates
                if candidates:
                    surface = match.group("surf") or match.group("head")
                    # Where the token sits in the sentence, to place its ruby.
                    found = text.find(surface, text_cursor)
                    if found != -1 and found - text_cursor <= 12:
                        text_cursor = found + len(surface)
                        if reading and reading.startswith("#") is False:
                            lemma_reading = hiragana(reading)
                        else:
                            readings = set().union(*(kana_of.get(c, set()) for c in candidates))
                            lemma_reading = next(iter(readings)) if len(readings) == 1 else None
                        if lemma_reading:
                            for offset, length, run_reading in token_ruby(match.group("head"), surface, lemma_reading):
                                start = len(text[:found + offset].encode("utf-16-le")) // 2
                                size = len(text[found + offset:found + offset + length].encode("utf-16-le")) // 2
                                ruby_rows.add((ja_id, start, size, run_reading))
                    # Tatoeba writes the honorific prefix into the token (贈る{お贈り}); an entry none of whose
                    # forms begins with it (贈る) owns only what follows, so the example highlights that.
                    rows.update((entry_id, ja_id, surface[1:] if len(surface) > 1 and surface[0] in "おご御"
                                 and surface[0] not in initials_of.get(entry_id, ()) else surface)
                                for entry_id in candidates)
                else:
                    unresolved += 1
    conn.execute("""
        CREATE TABLE sentence_tokens (
            entry_id INTEGER NOT NULL, ja_id INTEGER NOT NULL, surface TEXT NOT NULL,
            PRIMARY KEY (entry_id, ja_id, surface)
        ) WITHOUT ROWID""")
    conn.executemany("INSERT INTO sentence_tokens VALUES (?, ?, ?)", sorted(rows))
    conn.execute("""
        CREATE TABLE sentence_ruby (
            ja_id INTEGER NOT NULL, loc INTEGER NOT NULL, len INTEGER NOT NULL, reading TEXT NOT NULL,
            PRIMARY KEY (ja_id, loc)
        ) WITHOUT ROWID""")
    # A location two tokens both claim keeps one row (the first by reading), so the primary key holds.
    first_by_location = {}
    for row in sorted(ruby_rows):
        first_by_location.setdefault((row[0], row[1]), row)
    conn.executemany("INSERT INTO sentence_ruby VALUES (?, ?, ?, ?)", sorted(first_by_location.values()))
    print(f"  Done: {len(rows)} entry-sentence links; {unresolved} tokens matched no entry; {len(first_by_location)} ruby runs")


def import_sentence_pairs(conn):
    # Populates sentence_pairs from Japanese-English pairs derived out of Tatoeba's exports
    # (derive_sentence_pairs_rows): ja_id, japanese, en_id, english.
    print("  Importing sentence pairs derived from Tatoeba exports...")

    count = 0
    for ja_id, japanese, en_id, english in derive_sentence_pairs_rows():
        conn.execute(
            "INSERT OR IGNORE INTO sentence_pairs (ja_id, japanese, en_id, english) VALUES (?, ?, ?, ?)",
            (ja_id, japanese, en_id, english),
        )
        count += 1

    print(f"  Done: {count} sentence pairs imported")


def import_jlpt_levels(conn):
    # Populates entry_jlpt_level from the Tanos-derived JLPT vocab list (Resources/jlpt-vocab.tsv,
    # columns: surface, reading, level — where level is the N-number, 5 = N5 easiest … 1 = N1 hardest).
    #
    # JLPT is a *vocabulary* list, so levels attach to JMdict ENTRIES, not kanji characters
    # (kanji_characters.jlpt_level is the separate, old 4-level per-character scale). Source rows are
    # matched to entries by surface: kanji form first (preferring an entry whose kana reading also
    # matches the list's reading, to disambiguate homographs), then a kana-form fallback for
    # kana-only words. A surface shared by multiple entries (homographs) tags all of them — we can't
    # know the intended sense, and over-tagging is the safe direction for a study filter.
    #
    # Owns its table + index (like materialize_word_frequency owns word_frequency). Idempotent:
    # re-running rebuilds the table from scratch.
    #
    # Source data: Jonathan Waller's JLPT lists (https://www.tanos.co.uk/jlpt/), CC BY. These are
    # unofficial estimates — no official JLPT vocab lists exist post-2010.
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS entry_jlpt_level (
            entry_id INTEGER PRIMARY KEY,
            level INTEGER NOT NULL,
            is_estimated INTEGER NOT NULL DEFAULT 0,
            FOREIGN KEY(entry_id) REFERENCES entries(id)
        )
        """
    )
    conn.execute("CREATE INDEX IF NOT EXISTS idx_entry_jlpt_level ON entry_jlpt_level(level)")
    conn.execute("DELETE FROM entry_jlpt_level")

    print("  Importing JLPT levels derived from the JLPT vocabulary CSV...")

    # Surface → entry ids, built once from the dictionary.
    kanji_map = {}
    for text, entry_id in conn.execute("SELECT text, entry_id FROM kanji"):
        kanji_map.setdefault(text, set()).add(entry_id)
    kana_map = {}
    entry_readings = {}
    for text, entry_id in conn.execute("SELECT text, entry_id FROM kana_forms"):
        kana_map.setdefault(text, set()).add(entry_id)
        entry_readings.setdefault(entry_id, set()).add(text)

    best = {}  # entry_id → easiest (highest N-number) level seen
    total_rows = 0
    matched_rows = 0
    for surface, reading, level in derive_jlpt_vocab_rows():
        total_rows += 1

        ids = set()
        if surface in kanji_map:
            kanji_ids = kanji_map[surface]
            if reading:
                reading_matched = {e for e in kanji_ids if reading in entry_readings.get(e, ())}
                ids = reading_matched or set(kanji_ids)
            else:
                ids = set(kanji_ids)
        elif surface in kana_map:
            ids = set(kana_map[surface])

        if not ids:
            continue
        matched_rows += 1
        for entry_id in ids:
            if entry_id not in best or level > best[entry_id]:
                best[entry_id] = level

    conn.executemany(
        "INSERT OR REPLACE INTO entry_jlpt_level (entry_id, level) VALUES (?, ?)",
        list(best.items()),
    )
    print(
        f"  Done: {len(best)} entries tagged ({matched_rows}/{total_rows} source rows matched)"
    )


def estimate_jlpt_levels_from_frequency(conn):
    # Extends entry_jlpt_level with best-effort estimates for entries the Tanos list didn't cover,
    # via a k-nearest-neighbors vote over wordfreq_zipf trained on the entries Tanos DID label.
    # Must run after materialize_word_frequency (needs word_frequency populated) and after
    # import_jlpt_levels (needs the labeled training set).
    #
    # Quantile analysis of the labeled set showed frequency only weakly separates JLPT levels: N1
    # and N2 are statistically indistinguishable (medians 4.03 vs 3.96, IQRs almost fully
    # overlapping), and N3/N4/N5 overlap heavily too despite a real median gradient (4.56/4.67/
    # 4.88 — more common as the level gets easier, as expected). A plain nearest-mean classifier
    # would misclassify constantly around the N1/N2 boundary; k-NN at least reflects the true
    # local density at each frequency rather than collapsing every level to one number. These are
    # estimates, not verified labels — is_estimated=1 lets callers tell the difference.
    has_table = conn.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='word_frequency'"
    ).fetchone()
    if not has_table:
        print("  word_frequency table missing — skipping frequency-based JLPT estimation")
        return

    entry_zipf = dict(conn.execute(
        "SELECT entry_id, MAX(wordfreq_zipf) FROM word_frequency "
        "WHERE wordfreq_zipf IS NOT NULL GROUP BY entry_id"
    ))

    labeled = conn.execute("SELECT entry_id, level FROM entry_jlpt_level").fetchall()
    labeled_ids = {entry_id for entry_id, _ in labeled}
    training = sorted(
        (
            (entry_zipf[entry_id], level)
            for entry_id, level in labeled
            if entry_id in entry_zipf
        ),
        key=lambda pair: pair[0],
    )
    if len(training) < 50:
        print("  Not enough labeled+frequency-scored entries to train a JLPT estimator — skipping")
        return
    training_zipf = [z for z, _ in training]

    # Raw neighbor-count voting is biased by training-set density, not true class likelihood: N1
    # has both the most labeled examples (3162) AND the widest frequency spread (it reaches deep
    # into the same low-frequency territory most of the ~190k uncovered dictionary occupies), so
    # N1 examples are locally present near almost any word's frequency and structurally dominate
    # a raw vote — a first attempt classified 86% of new entries as N1 for exactly this reason.
    # Weighting each neighbor's vote by 1/class_size approximates a proper posterior (P(level|zipf)
    # instead of raw local count) so a level's sheer training-set size stops mattering — only how
    # concentrated it is AT THIS zipf value relative to its own overall spread does.
    class_counts = {}
    for _, level in training:
        class_counts[level] = class_counts.get(level, 0) + 1

    k = 25

    # Finds the k training points nearest `zipf` by absolute distance (a simple two-pointer
    # expansion from the sorted-array insertion point — no need for a proper spatial index at
    # this scale), then returns the class-size-weighted majority vote among them.
    def estimate_level(zipf):
        insertion = bisect.bisect_left(training_zipf, zipf)
        lo, hi = insertion, insertion
        neighbors = []
        while len(neighbors) < k and (lo > 0 or hi < len(training)):
            left_dist = zipf - training_zipf[lo - 1] if lo > 0 else float("inf")
            right_dist = training_zipf[hi] - zipf if hi < len(training) else float("inf")
            if left_dist <= right_dist:
                lo -= 1
                neighbors.append(training[lo])
            else:
                neighbors.append(training[hi])
                hi += 1
        votes = {}
        for _, level in neighbors:
            votes[level] = votes.get(level, 0) + 1 / class_counts[level]
        return max(votes.items(), key=lambda kv: kv[1])[0]

    to_insert = [
        (entry_id, estimate_level(zipf))
        for entry_id, zipf in entry_zipf.items()
        if entry_id not in labeled_ids
    ]
    conn.executemany(
        "INSERT OR IGNORE INTO entry_jlpt_level (entry_id, level, is_estimated) VALUES (?, ?, 1)",
        to_insert,
    )
    print(f"  Done: {len(to_insert)} additional entries estimated via frequency k-NN (k={k})")


# Functional/deictic POS tags (particle, copula, auxiliary, pre-noun adjectival) — an entry
# with any sense tagged this way is what a bare-kana lookup almost always intends (は → topic
# particle, not 派 "faction"). Must match DictionaryStore.FrequencySQL.functionalPosMatch's
# tag set exactly — see that Swift file for why this needs to be one shared definition.
_FUNCTIONAL_POS_TAGS = {"prt", "cop", "aux", "adj-pn"}


def _is_functional_pos(pos_field):
    # pos is a comma-joined tag string (e.g. "prt,exp"); aux-* (aux-v, aux-adj, …) counts too.
    if not pos_field:
        return False
    tags = pos_field.split(",")
    return any(tag in _FUNCTIONAL_POS_TAGS or tag.startswith("aux-") for tag in tags)


def _load_kana_ranges_from_swift():
    # Parses the hiragana/katakana Unicode range bounds straight out of isPureKana in
    # ScriptClassifier.swift instead of hand-copying the hex literals here, so there's exactly
    # one place they're written down. This decides which fetchMatchedEntries mode (matchKana-only
    # vs matchKanji-only) a surface is ranked under, so materialize_canonical_entry_ids's
    # functional-POS gate has to classify a surface identically to the Swift app or the two
    # ranking implementations silently disagree again — the exact bug class
    # testCanonicalEntryIDMapAgreesWithLiveRankingForEveryAmbiguousSurface exists to catch, and
    # a hand-copied second literal that nothing forces to stay in sync was how the kanji-surface
    # half of that bug happened in the first place. Fails loudly (not a silent fallback to a
    # possibly-stale hardcoded copy) if isPureKana's source ever changes shape enough that this
    # regex stops matching — update the regex to match the new shape.
    text = SCRIPT_CLASSIFIER_SWIFT_PATH.read_text(encoding="utf-8")
    match = re.search(
        r"func isPureKana.*?"
        r"isHiragana = \(0x([0-9A-Fa-f]+)\.\.\.0x([0-9A-Fa-f]+)\).*?"
        r"isKatakana = \(0x([0-9A-Fa-f]+)\.\.\.0x([0-9A-Fa-f]+)\)",
        text,
        re.DOTALL,
    )
    if not match:
        raise RuntimeError(
            f"Could not find isPureKana's hiragana/katakana Unicode ranges in "
            f"{SCRIPT_CLASSIFIER_SWIFT_PATH} — materialize_canonical_entry_ids's pure-kana gate "
            "depends on parsing this exact shape to stay in sync with the Swift implementation."
        )
    hira_lo, hira_hi, kata_lo, kata_hi = match.groups()
    return ((int(hira_lo, 16), int(hira_hi, 16)), (int(kata_lo, 16), int(kata_hi, 16)))


_KANA_RANGES = _load_kana_ranges_from_swift()


def _is_pure_kana(text):
    # Registered as a SQLite scalar function (IS_PURE_KANA) applied to surface, a NOT NULL TEXT
    # column, so SQLite itself never hands this a non-str/NULL value in practice — but a Python
    # UDF that raises on unexpected input aborts the whole materialize_canonical_entry_ids query
    # rather than just misclassifying one row, so guard defensively anyway.
    if not isinstance(text, str) or not text:
        return False
    return all(any(lo <= ord(ch) <= hi for lo, hi in _KANA_RANGES) for ch in text)


def populate_functional_pos(conn):
    # Precomputes DictionaryStore.FrequencySQL.functionalPosMatch's "does this entry have a
    # functional-POS sense" check into a plain indexed table instead of a correlated EXISTS +
    # LIKE '%,tag,%' subquery re-evaluated at every app startup. That subquery is fine for the
    # live interactive lookup (one entry checked at a time) but was the dominant cost — ~4s of
    # a ~7s cold start — when populateCanonicalEntryIDMap ran it across all ~450k dictionary
    # surfaces. A primary-key EXISTS lookup against this table replaces it at query time.
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS entry_functional_pos (
            entry_id INTEGER PRIMARY KEY,
            FOREIGN KEY(entry_id) REFERENCES entries(id)
        )
        """
    )
    conn.execute("DELETE FROM entry_functional_pos")

    matched_entry_ids = {
        entry_id
        for entry_id, pos in conn.execute("SELECT entry_id, pos FROM senses")
        if _is_functional_pos(pos)
    }

    conn.executemany(
        "INSERT INTO entry_functional_pos (entry_id) VALUES (?)",
        [(entry_id,) for entry_id in matched_entry_ids],
    )
    print(f"  Done: {len(matched_entry_ids)} entries tagged as functional/deictic POS")


def import_radicals(conn):
    # Populates `radicals` and `kanji_radicals` from RADKFILE2 + KRADFILE2 (EDRDG).
    # RADKFILE format: header lines start with '#' and are skipped. A '$' line introduces one
    # radical and looks like "$ <radical> <stroke_count> [unicode_hex]". Subsequent non-$/non-#
    # lines hold the kanji that contain that radical (space-separated). KRADFILE format: each
    # data line is "<kanji> : <radical1> <radical2> ...". We use RADKFILE for stroke counts and
    # KRADFILE for the kanji→radical edges (RADKFILE gives the same edges from the other direction
    # but KRADFILE's per-kanji rows are simpler to parse).
    if not RADKFILE_PATH.exists() and not KRADFILE_PATH.exists():
        print(f"  Radical files not found in {RESOURCES_DIR} — skipping multi-radical input")
        return

    radical_strokes = {}
    if RADKFILE_PATH.exists():
        print(f"  Parsing radicals from {RADKFILE_PATH.name}...")
        with open(RADKFILE_PATH, encoding="utf-8") as f:
            for raw in f:
                line = raw.rstrip("\n")
                if line.startswith("#") or not line.strip():
                    continue
                if line.startswith("$"):
                    # "$ <radical> <strokes> [...]"
                    parts = line.split()
                    if len(parts) >= 3:
                        radical = parts[1]
                        try:
                            strokes = int(parts[2])
                        except ValueError:
                            continue
                        radical_strokes[radical] = strokes
        print(f"  Done: {len(radical_strokes)} radicals indexed")
    else:
        print(f"  RADKFILE not found at {RADKFILE_PATH} — radicals table will be sparse")

    # Buffer the kanji→radical edges and insert them AFTER the radicals rows so the FK
    # (kanji_radicals.radical → radicals.radical) can resolve. SQLite enforces FKs per-statement
    # when PRAGMA foreign_keys = ON, so we cannot interleave the edge inserts with the parse.
    edge_rows = []
    if KRADFILE_PATH.exists():
        print(f"  Parsing kanji decompositions from {KRADFILE_PATH.name}...")
        with open(KRADFILE_PATH, encoding="utf-8") as f:
            for raw in f:
                line = raw.rstrip("\n")
                if line.startswith("#") or ":" not in line:
                    continue
                left, _, right = line.partition(":")
                kanji = left.strip()
                if not kanji:
                    continue
                for radical in right.split():
                    radical = radical.strip()
                    if not radical:
                        continue
                    # Backfill the stroke count if RADKFILE didn't ship a $-record for this radical.
                    if radical not in radical_strokes:
                        radical_strokes[radical] = 0
                    edge_rows.append((kanji, radical))
        print(f"  Done: {len(edge_rows)} kanji→radical edges parsed")
    else:
        print(f"  KRADFILE not found at {KRADFILE_PATH} — kanji_radicals table will be empty")

    for radical, strokes in radical_strokes.items():
        conn.execute(
            "INSERT OR REPLACE INTO radicals (radical, stroke_count) VALUES (?, ?)",
            (radical, strokes),
        )

    if edge_rows:
        conn.executemany(
            "INSERT OR IGNORE INTO kanji_radicals (kanji, radical) VALUES (?, ?)",
            edge_rows,
        )


# Fills kanji_etymology from Resources/kanji-etymology.json (manifest entry wiktionary-en), the
# committed lossless extract of Wiktionary's Glyph origin sections, for every kanji in
# kanji_characters. The dump itself is never fetched here; generate_db.py --refresh-kanji-etymology
# regenerates the file. Must run after import_kanjidic2, which supplies the kanji list.
CJK_CHAR = re.compile(r"^[㐀-䶿一-鿿豈-﫿\U00020000-\U0002ffff]$")
HEADING = re.compile(r"^(={2,6})\s*(.+?)\s*\1\s*$")
SUB_HEADING = re.compile(r"^={3,}[^=\n]+={3,}\s*$", re.M)

# Liu shu (六書) type codes of {{liushu|..}} and {{Han compound|..|ls=..}}.
LIUSHU = {
    "p": "Pictogram", "i": "Ideogram", "ic": "Compound ideogram",
    "psc": "Phono-semantic compound", "j": "Phonetic loan",
}
# Component roles of {{Han compound|..|c1=s|c2=p}}.
COMPONENT_ROLES = {"s": "semantic", "p": "phonetic"}
# Templates that only carry structure or citations; dropping them loses no reading content.
HARMLESS_TEMPLATES = {"han etym", "han etyl", "reflist", "zh-ref", "etystub"}
# Templates whose content is dropped, which makes the entry lossy.
LOSSY_TEMPLATES = {
    "han simp", "rfe", "col3", "zh-pron", "zh-forms", "zh-see", "head", "och-retrieve-pron",
    "shuowen", "zh-x", "lb", "ja-r",
}

_lossy = []


# Splits a template body on top-level pipes, keeping nested [[a|b]] and {{..}} whole, so
# positional and named arguments can be told apart.
def split_args(body):
    parts, depth_square, depth_brace, current, i = [], 0, 0, "", 0
    while i < len(body):
        two = body[i:i + 2]
        if two == "[[":
            depth_square += 1; current += two; i += 2; continue
        if two == "]]":
            depth_square -= 1; current += two; i += 2; continue
        if two == "{{":
            depth_brace += 1; current += two; i += 2; continue
        if two == "}}":
            depth_brace -= 1; current += two; i += 2; continue
        if body[i] == "|" and depth_square == 0 and depth_brace == 0:
            parts.append(current); current = ""
        else:
            current += body[i]
        i += 1
    parts.append(current)
    return parts


# An argument's text without the leading "*" Wiktionary uses to mark a reconstructed form.
def plain_arg(arg):
    return arg.strip().lstrip("*")


# Renders one template body as the plain text it stands for, recording in _lossy any template
# whose content had to be dropped. Unknown templates are dropped and recorded.
def render_template(body):
    args = split_args(body)
    name = args[0].strip().lower()
    positional, named = [], {}
    for arg in args[1:]:
        if "=" in arg.split("[[")[0]:
            key, value = arg.split("=", 1)
            named[key.strip()] = value.strip()
        else:
            positional.append(arg)
    if name in ("han simp", "han etym") and positional and plain_arg(positional[0]):
        return f"Simplified from {plain_arg(positional[0])}."
    if name in HARMLESS_TEMPLATES or name.startswith("r:") or name.startswith("cite"):
        return ""
    if name in LOSSY_TEMPLATES:
        _lossy.append(name)
        return ""
    if name == "liushu":
        code = positional[0].strip() if positional else ""
        return f"{LIUSHU[code]} –" if code in LIUSHU else ""
    if name == "han compound":
        parts = []
        for index, component in enumerate(positional, 1):
            if plain_arg(component) == "":
                continue
            gloss = named.get(f"t{index}", "")
            role = COMPONENT_ROLES.get(named.get(f"c{index}", ""), "")
            note = ", ".join(part for part in (gloss, role) if part)
            parts.append(f"{plain_arg(component)} ({note})" if note else plain_arg(component))
        label = LIUSHU.get(named.get("ls", ""), "")
        text = " + ".join(parts)
        return f"{label}: {text}" if label else text
    if name in ("zh-etym-double", "zh-etym-triple"):
        pairs = [positional[k:k + 2] for k in range(0, len(positional), 2)]
        return " + ".join(
            f"{plain_arg(pair[0])} ({pair[1].strip()})" if len(pair) == 2 else plain_arg(pair[0]) for pair in pairs
        )
    if name in ("l-lite", "m-lite", "lang-lite", "l", "m", "lw", "lang", "m-g") and len(positional) >= 2:
        return plain_arg(positional[1])
    if name in ("zh-l", "och-l", "zh-m") and positional:
        return plain_arg(positional[0])
    if name in ("w", "wp") and positional:
        return plain_arg(positional[0])
    if name == "ja-etym-kokuji":
        return "Kokuji (created in Japan)."
    _lossy.append(name)
    return ""


# Removes every {{opener ...}} including templates nested inside it, for templates whose body
# holds single braces (the pinyin in {{zh-x|..{jié}..}}) that the innermost-first pass cannot match.
def strip_balanced(text, opener):
    out, i = "", 0
    while True:
        start = text.find(opener, i)
        if start < 0:
            return out + text[i:]
        out += text[i:start]
        depth, k = 0, start
        while k < len(text):
            if text.startswith("{{", k):
                depth += 1; k += 2
            elif text.startswith("}}", k):
                depth -= 1; k += 2
                if depth == 0:
                    break
            else:
                k += 1
        i = k


# Plain text of a glyph-origin wikitext section.
def convert(wikitext):
    # Sub-headings (===References===, ====Pronunciation 1====) start other sections that rode along.
    wikitext = SUB_HEADING.split(wikitext, maxsplit=1)[0]
    if "{{zh-x" in wikitext:
        _lossy.append("zh-x")
    wikitext = strip_balanced(wikitext, "{{zh-x")
    if "{|" in wikitext:
        _lossy.append("table")
    wikitext = re.sub(r"\{\|.*?\|\}", "", wikitext, flags=re.S)
    text = re.sub(r"<ref[^>]*?/>", "", wikitext)
    text = re.sub(r"<ref[^>]*>.*?</ref>", "", text, flags=re.S)
    text = re.sub(r"<!--.*?-->", "", text, flags=re.S)
    text = re.sub(r"\[\[(?:File|Image):(?:[^\[\]]|\[\[[^\]]*\]\])*\]\]", "", text)
    text = re.sub(r"^thumb\|.*$", "", text, flags=re.M)
    # Innermost templates first, until none remain.
    for _ in range(8):
        rendered = re.sub(r"\{\{([^{}]*)\}\}", lambda match: render_template(match.group(1)), text)
        if rendered == text:
            break
        text = rendered
    text = re.sub(r"\[\[(?:[^\]|]*\|)?([^\]]*)\]\]", r"\1", text)
    text = re.sub(r"'{2,}", "", text)
    text = re.sub(r"<[^>]+>", "", text)
    text = re.sub(r"^[:*#]+\s*", "", text, flags=re.M)
    text = re.sub(r"[ \t]+", " ", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    text = re.sub(r"\s+([,.;:])", r"\1", text)
    text = re.sub(r"–\s*–", "–", text)
    text = re.sub(r"–\s*:", ":", text)
    return text.strip()


# The converted text and the reasons it is not trustworthy as a whole (empty when it is).
def convert_strict(wikitext):
    _lossy.clear()
    text = convert(wikitext)
    reasons = list(dict.fromkeys(_lossy))
    if re.search(r"[:;]\s*(\n|$)", text):
        reasons.append("dangling lead-in")
    if re.search(r"\b(zh|Mandarin|Cantonese|Hokkien|Hakka)\b", text):
        reasons.append("chinese-specific")
    if re.search(r"\{\{|\}\}|\[\[|\]\]|\|", text):
        reasons.append("markup")
    return text, reasons


# The Glyph origin section bodies of one page's wikitext, keyed by the language heading they sit under.
def glyph_sections(wikitext):
    language, found, lines, i = None, {}, wikitext.split("\n"), 0
    while i < len(lines):
        match = HEADING.match(lines[i])
        if match:
            level, name = len(match.group(1)), match.group(2)
            if level == 2:
                language = name
            elif name.lower().startswith("glyph origin") and language in ("Translingual", "Chinese", "Japanese"):
                body = []
                i += 1
                while i < len(lines):
                    heading = HEADING.match(lines[i])
                    if heading and len(heading.group(1)) <= level:
                        break
                    body.append(lines[i])
                    i += 1
                found.setdefault(language, "\n".join(body).strip())
                continue
        i += 1
    return found


# Streams the dump and yields (character, wikitext) for each one-character CJK page.
def single_character_pages(dump_path):
    title, buffer, in_text = None, [], False
    with bz2.open(dump_path, "rt", encoding="utf-8") as dump:
        for line in dump:
            if line.startswith("    <title>"):
                title = html.unescape(line.strip()[7:-8])
            elif "<text" in line and title is not None and CJK_CHAR.match(title):
                in_text = True
                buffer = [line.split(">", 1)[1]]
            elif in_text:
                buffer.append(line)
            if in_text and "</text>" in buffer[-1]:
                buffer[-1] = buffer[-1].split("</text>")[0]
                yield title, html.unescape("\n".join(buffer))
                in_text, buffer = False, []
            if line.startswith("  </page>"):
                title, buffer, in_text = None, [], False


# {character: text} for every kanji in `wanted` (every one-character page when None) whose glyph
# origin converts losslessly. The first of Translingual, Chinese and Japanese with any text decides
# the entry.
# Normalises the converted text and drops entries that still read wrong, so what the app shows is
# either clean Wiktionary wording or nothing. Template output leaves a space before punctuation,
# empty parentheses where a citation sat, doubled full stops and HTML entities; those are
# tidied. Entries that merge several "Etymology N" headings, open with a dangling lead-in
# ("interprets it as ..."), carry a dash with nothing after it or use private-use characters
# cannot be repaired from the text, so they are dropped (None).
def tidy_etymology(text):
    if re.search(r"Etymology \d", text):
        return None
    text = html.unescape(text)
    text = re.sub(r"\s*\(\s*,[^)]*\)", "", text)
    text = re.sub(r"\s*\(\s*\)", "", text)
    text = re.sub(r"\s*–\s*—\s*", " – ", text)
    text = re.sub(r"[ \t]+([,.:;)])", r"\1", text)
    text = re.sub(r"(?<!\.)\.\.(?!\.)", ".", text)
    text = re.sub(r"[ \t]{2,}", " ", text).strip()
    if not text:
        return None
    if re.search(r"(^|\n)[a-z;,:)]", text):
        return None
    if re.search(r"[–—]\s*[.,;)]", text) or re.search(r"[\ue000-\uf8ff]", text):
        return None
    return text


def extract_etymologies(dump_path, wanted=None):
    result = {}
    for character, wikitext in single_character_pages(dump_path):
        if wanted is not None and character not in wanted:
            continue
        sections = glyph_sections(wikitext)
        for language in ("Translingual", "Chinese", "Japanese"):
            if not sections.get(language):
                continue
            text, reasons = convert_strict(sections[language])
            if text:
                if not reasons:
                    tidied = tidy_etymology(text)
                    if tidied:
                        result[character] = tidied
                break
    return result


WIKTIONARY_DUMP_URL = "https://dumps.wikimedia.org/enwiktionary/latest/enwiktionary-latest-pages-articles.xml.bz2"
KANJI_ETYMOLOGY_PATH = Path(__file__).resolve().parent / "kanji-etymology.json"


# Rewrites Resources/kanji-etymology.json from the English Wiktionary dump. Run by hand
# (--refresh-kanji-etymology) when the etymology should move to a newer edition; builds read the
# committed JSON and never download the dump. The dump (about 1.7 GB) goes to a temporary folder
# that is deleted afterwards, or --dump points at one already on disk.
def refresh_kanji_etymology(dump_arg):
    work = Path(tempfile.mkdtemp(prefix="kioku-wiktionary-"))
    try:
        last_modified = None
        if dump_arg:
            dump = Path(dump_arg)
        else:
            dump = work / "dump.xml.bz2"
            request = urllib.request.Request(WIKTIONARY_DUMP_URL, headers={"User-Agent": "Kioku-dictionary-builder"})
            print(f"Downloading {WIKTIONARY_DUMP_URL}")
            with urllib.request.urlopen(request, timeout=120) as response, open(dump, "wb") as out:
                last_modified = response.headers.get("Last-Modified")
                shutil.copyfileobj(response, out, 1 << 20)
        print("Extracting glyph origins...")
        entries = extract_etymologies(dump)
        document = {
            "source": {
                "name": "English Wiktionary, Glyph origin sections",
                "url": WIKTIONARY_DUMP_URL,
                "dumpLastModified": last_modified,
                "extractedAt": datetime.now(timezone.utc).isoformat(timespec="seconds"),
                "license": "CC BY-SA 4.0 and GFDL (Wiktionary contributors)",
            },
            "entries": dict(sorted(entries.items())),
        }
        KANJI_ETYMOLOGY_PATH.write_text(json.dumps(document, ensure_ascii=False, indent=0) + "\n", encoding="utf-8")
        print(f"Wrote {len(entries)} entries to {KANJI_ETYMOLOGY_PATH}")
    finally:
        shutil.rmtree(work, ignore_errors=True)


def import_kanji_etymology(conn):
    path = KANJI_ETYMOLOGY_PATH
    if not path.exists():
        print(f"  {path.name} not found - skipping kanji etymology")
        return
    wanted = {row[0] for row in conn.execute("SELECT literal FROM kanji_characters")}
    entries = json.loads(path.read_text(encoding="utf-8"))["entries"]
    rows = sorted((literal, text) for literal, text in entries.items() if literal in wanted)
    conn.executemany("INSERT INTO kanji_etymology (literal, text) VALUES (?, ?)", rows)
    print(f"  {len(rows)} kanji have a lossless glyph origin")


def import_kanjivg(conn):
    # Parses the KanjiVG single-file XML and populates kanji_strokes with one row per stroke.
    # Each <kanji id="kvg:kanji_XXXXX"> in the XML wraps nested <g> groups; we don't care about
    # the grouping structure — we just want all <path> elements in document order, which gives
    # us the canonical stroke sequence (matches what KanjiVG's documentation describes).
    if not KANJIVG_PATH.exists():
        print(f"  KanjiVG file not found at {KANJIVG_PATH} — skipping stroke order data")
        return

    import xml.etree.ElementTree as ET

    print(f"  Parsing strokes from {KANJIVG_PATH.name}...")
    # KanjiVG uses the SVG namespace as default; we strip namespaces while parsing so .tag works
    # without the {namespace}Tag prefix everywhere.
    iterator = ET.iterparse(KANJIVG_PATH, events=("end",))
    kanji_count = 0
    stroke_count = 0
    for _event, elem in iterator:
        tag = elem.tag.split("}", 1)[-1]
        if tag != "kanji":
            continue
        # Element id looks like "kvg:kanji_06f22" → take the trailing hex and convert.
        elem_id = elem.get("id", "")
        if "_" not in elem_id:
            elem.clear()
            continue
        hex_part = elem_id.split("_", 1)[1]
        try:
            literal = chr(int(hex_part, 16))
        except ValueError:
            elem.clear()
            continue

        order = 0
        for path in elem.iter():
            inner_tag = path.tag.split("}", 1)[-1]
            if inner_tag != "path":
                continue
            d = path.get("d")
            if not d:
                continue
            order += 1
            conn.execute(
                "INSERT OR IGNORE INTO kanji_strokes (kanji, stroke_order, path_d) VALUES (?, ?, ?)",
                (literal, order, d),
            )
            stroke_count += 1

        if order > 0:
            kanji_count += 1

        # iterparse retains a reference to every parsed element by default — clearing keeps
        # memory bounded on the 14 MB XML file.
        elem.clear()

    print(f"  Done: {stroke_count} strokes across {kanji_count} kanji")


def katakana_to_hiragana(text):
    # Converts full-width katakana to hiragana (subtract 96 from each katakana codepoint).
    return "".join(chr(ord(ch) - 96) if 0x30A1 <= ord(ch) <= 0x30F6 else ch for ch in text)


def is_kanji(ch):
    # Returns True for CJK Unified Ideographs (main block + extension A).
    cp = ord(ch)
    return (0x4E00 <= cp <= 0x9FFF) or (0x3400 <= cp <= 0x4DBF)


def classify_reading_type(kanji_surface, kana_reading, readings_map):
    # Classifies a (kanji surface, kana reading) pair as 'on', 'kun', 'mixed', or 'unknown'.
    # Greedy left-to-right: for each kanji in the surface, match the longest on or kun
    # prefix in the remaining kana. On-readings are stored as hiragana; kun stems are before '.'.
    kanji_chars = [c for c in kanji_surface if is_kanji(c)]
    if not kanji_chars:
        return "kun"

    remaining = katakana_to_hiragana(kana_reading)
    types = []

    for char in kanji_chars:
        char_data = readings_map.get(char)
        if not char_data:
            types.append("unknown")
            continue

        best_type = None
        best_len = 0

        for r in char_data.get("on", []):
            if remaining.startswith(r) and len(r) > best_len:
                best_type = "on"
                best_len = len(r)

        for r in char_data.get("kun", []):
            if remaining.startswith(r) and len(r) > best_len:
                best_type = "kun"
                best_len = len(r)

        types.append(best_type or "unknown")
        if best_len > 0:
            remaining = remaining[best_len:]

    known = [t for t in types if t != "unknown"]
    if not known:
        return "unknown"
    unique = set(known)
    return unique.pop() if len(unique) == 1 else "mixed"


def classify_reading_types(conn):
    # Populates reading_type on kanji_kana_links by decomposing each kana reading
    # against per-character on/kun readings from KANJIDIC2.
    # Must run after import_kanjidic2. Skips gracefully if kanji_characters is empty.
    cur = conn.execute("SELECT COUNT(*) FROM kanji_characters")
    if cur.fetchone()[0] == 0:
        print("  KANJIDIC2 data absent — skipping reading type classification")
        return

    print("  Classifying reading types (on/kun)...")

    # Build lookup: literal -> {on: [hiragana_readings], kun: [hiragana_stems]}
    cur = conn.execute(
        "SELECT kc.literal, kr.type, kr.reading"
        " FROM kanji_characters kc JOIN kanji_readings kr ON kr.kanji_id = kc.id"
        " WHERE kr.type IN ('on', 'kun')"
    )
    readings_map = {}
    for literal, r_type, reading in cur.fetchall():
        if literal not in readings_map:
            readings_map[literal] = {"on": [], "kun": []}
        if r_type == "on":
            readings_map[literal]["on"].append(katakana_to_hiragana(reading))
        else:
            stem = reading.split(".")[0]
            if stem:
                readings_map[literal]["kun"].append(stem)

    cur = conn.execute(
        "SELECT kkl.kanji_id, kkl.kana_id, k.text, kf.text"
        " FROM kanji_kana_links kkl"
        " JOIN kanji k ON k.id = kkl.kanji_id"
        " JOIN kana_forms kf ON kf.id = kkl.kana_id"
    )
    links = cur.fetchall()

    for kanji_id, kana_id, kanji_text, kana_text in links:
        r_type = classify_reading_type(kanji_text, kana_text, readings_map)
        conn.execute(
            "UPDATE kanji_kana_links SET reading_type = ? WHERE kanji_id = ? AND kana_id = ?",
            (r_type, kanji_id, kana_id),
        )

    print(f"  Done: {len(links)} links classified")


# (label, seconds) for every build phase, so a run self-reports where its time goes instead
# of relying on memory or stale comments. Populated by phase(); cleared at the start of each
# build_database() call so repeated in-process builds don't accumulate.
_PHASE_TIMINGS = []


# Time one build phase: print its label, run the wrapped body, then record and echo the elapsed
# seconds. Wrapping every phase in build_database() lets print_phase_summary() show a per-phase
# breakdown — the concrete measurement that settles how long a full rebuild actually takes.
@contextmanager
def phase(label):
    print(label)
    start = time.perf_counter()
    try:
        yield
    finally:
        elapsed = time.perf_counter() - start
        _PHASE_TIMINGS.append((label, elapsed))
        print(f"  → {elapsed:.2f}s")


# Print the recorded phases as a duration table sorted longest-first (with each phase's share of
# the total), so the slowest step is obvious at a glance. Called by main() after the build.
def print_phase_summary(total_elapsed):
    if not _PHASE_TIMINGS:
        return
    labels = [label.rstrip(". ") for label, _ in _PHASE_TIMINGS]
    label_width = max(len(label) for label in labels)
    print("\nBuild phase durations (longest first):")
    ordered = sorted(zip(labels, (t for _, t in _PHASE_TIMINGS)), key=lambda item: item[1], reverse=True)
    for label, elapsed in ordered:
        share = (elapsed / total_elapsed * 100) if total_elapsed else 0
        print(f"  {label.ljust(label_width)}  {elapsed:8.2f}s  {share:5.1f}%")
    print(f"  {'TOTAL'.ljust(label_width)}  {total_elapsed:8.2f}s")


def build_database():
    _PHASE_TIMINGS.clear()

    if OUTPUT_DB.exists():
        OUTPUT_DB.unlink()

    conn = sqlite3.connect(OUTPUT_DB)
    conn.execute("PRAGMA foreign_keys = ON")
    conn.execute("BEGIN")

    with phase("Creating schema..."):
        create_schema(conn)

    with phase("Loading and inserting JMdict entries..."):
        PRIORITY_BY_FORM.clear()
        PRIORITY_BY_FORM.update(load_jmdict_priorities())
        print(f"  {len(PRIORITY_BY_FORM)} JMdict forms carry priority tags")
        # extras.json is not built in: the app ships it and writes it in at runtime as the
        # Custom Words defaults (CustomWordStore, CustomWordApplier).
        for entry in load_jmdict_entries():
            insert_entry(conn, entry, int(entry.get("id")))

    with phase("Importing frequency data..."):
        import_wordfreq(conn)
        import_frequency_ranks(conn)
        add_counter_compounds(conn)

    with phase("Decomposing multi-word headwords..."):
        import_entry_decomposition(conn)

    with phase("Importing KANJIDIC2 data..."):
        import_kanjidic2(conn)
        classify_reading_types(conn)

    with phase("Importing JMnedict names..."):
        import_names(conn)

    with phase("Importing pitch accent data..."):
        import_pitch_accent(conn)

    with phase("Generating deinflection rules..."):
        import_deinflection_rules(conn)

    with phase("Importing sentence pairs..."):
        import_sentence_pairs(conn)

    with phase("Importing WordNet relations..."):
        import_wordnet_relations(conn)

    with phase("Importing JLPT vocabulary levels..."):
        import_jlpt_levels(conn)

    with phase("Precomputing functional/deictic POS entries..."):
        populate_functional_pos(conn)

    with phase("Building sentence FTS index..."):
        conn.execute("INSERT INTO sentence_pairs_fts(sentence_pairs_fts) VALUES('rebuild')")

    with phase("Building trigram FTS indexes for Words-tab substring search..."):
        # `rebuild` repopulates an external-content FTS5 table by scanning its content table —
        # cleaner than a manual INSERT...SELECT and tolerant of partial rebuilds.
        conn.execute("INSERT INTO glosses_fts(glosses_fts) VALUES('rebuild')")
        conn.execute("INSERT INTO kanji_fts(kanji_fts) VALUES('rebuild')")
        conn.execute("INSERT INTO kana_forms_fts(kana_forms_fts) VALUES('rebuild')")

    with phase("Importing radical decomposition data..."):
        import_radicals(conn)

    with phase("Importing KanjiVG stroke data..."):
        import_kanjivg(conn)

    with phase("Importing kanji etymology from Wiktionary..."):
        import_kanji_etymology(conn)

    with phase("Materializing frequency lookup tables..."):
        materialize_surface_readings(conn)
        materialize_word_frequency(conn)
        materialize_surface_frequency(conn)
        materialize_noun_kana_entry_rank(conn)

    with phase("Aligning kanji readings inside set phrases..."):
        import_phrase_readings(conn)

    with phase("Estimating JLPT levels for unlabeled entries from frequency..."):
        estimate_jlpt_levels_from_frequency(conn)

    with phase("Materializing canonical entry id lookup table..."):
        materialize_canonical_entry_ids(conn)

    with phase("Counting web readings and the register classifier..."):
        import_reading_registers(conn)

    with phase("Counting transition costs and reading contexts (segcli)..."):
        import_usage_tables(conn)

    with phase("Linking example sentences to the entries they use..."):
        import_sentence_tokens(conn)

    with phase("Learning which sense a sentence uses..."):
        import_sense_contexts(conn)

    with phase("Keeping each entry's shortest example sentences..."):
        cap_sentence_tokens(conn)

    with phase("Recording build provenance..."):
        record_build_provenance(conn)

    with phase("Finalizing (commit, ANALYZE, optimize)..."):
        conn.commit()
        # The cap and the rebuilt tables leave free pages behind; VACUUM gives them back to the file.
        conn.execute("VACUUM")
        conn.execute("ANALYZE")
        conn.execute("PRAGMA optimize")
        conn.close()


# Writes exactly what this build used into the database itself, so the record travels with every
# published copy: build_sources has one row per upstream source (URL, final URL, fetch time, the
# upstream's own edition stamp, Last-Modified/ETag, size and sha256 of the downloaded archive and of
# any file extracted from it); build_info has the repo commit, whether the tree was dirty, the
# hashes of the local files it reads and the versions of the tools that shape the output.
def record_build_provenance(conn):
    conn.execute("""
        CREATE TABLE build_sources (
            name TEXT PRIMARY KEY, url TEXT NOT NULL, final_url TEXT, fetched_at TEXT NOT NULL,
            upstream_version TEXT, last_modified TEXT, etag TEXT, archive TEXT NOT NULL,
            bytes INTEGER NOT NULL, sha256 TEXT NOT NULL, pinned INTEGER NOT NULL,
            extracted_file TEXT, extracted_sha256 TEXT
        )""")
    for name, r in sorted(SOURCES_USED.items()):
        conn.execute(
            "INSERT INTO build_sources VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (name, r["url"], r.get("final_url"), r["fetched_at"], r.get("upstream_version"), r.get("last_modified"),
             r.get("etag"), r["archive"], r["bytes"], r["sha256"], int(r["pinned"]), r.get("extracted_file"),
             r.get("extracted_sha256")),
        )
    conn.execute("CREATE TABLE build_info (key TEXT PRIMARY KEY, value TEXT)")
    for key, value in build_info().items():
        conn.execute("INSERT INTO build_info VALUES (?, ?)", (key, value))


# The non-download inputs of this build: the commit, uncommitted changes, the local files the
# generator reads (the manifest, ScriptClassifier.swift's kana ranges, the deinflection
# grammar, exceptions and generator, itself) and the tool versions (wordfreq ranks and MeCab splits
# both land in the database).
def build_info():
    def run(*cmd):
        try:
            return subprocess.run(cmd, capture_output=True, text=True, check=True, cwd=PROJECT_ROOT).stdout.strip()
        except (OSError, subprocess.CalledProcessError) as error:
            return f"unavailable ({error})"
    try:
        import wordfreq
        wordfreq_version = getattr(wordfreq, "__version__", None) or run(sys.executable, "-m", "pip", "show", "wordfreq").split("Version: ")[-1].split()[0]
    except ImportError:
        wordfreq_version = "not installed"
    info = {
        "built_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "git_commit": run("git", "rev-parse", "HEAD"),
        "git_dirty_files": run("git", "status", "--porcelain") or "none",
        "python": platform.python_version(),
        "wordfreq": wordfreq_version,
        "mecab": run("mecab", "--version"),
        "swiftc": (run("swiftc", "--version").splitlines() or ["unknown"])[0] if shutil.which("swiftc") else "not installed",
    }
    for local in (MANIFEST_PATH, SCRIPT_CLASSIFIER_SWIFT_PATH, DEINFLECTION_GRAMMAR_PATH,
                  DEINFLECTION_EXTRAS_PATH, DEINFLECTION_GENERATOR_PATH, USAGE_TABLES_PATH, Path(__file__).resolve()):
        if local.exists():
            info[f"sha256 {local.relative_to(PROJECT_ROOT)}"] = sha256_of_file(local)
    return info


# The two materialization passes below are split into standalone functions as a single source
# of truth for both consumers of wordfreq/frequency-rank data. DROP ... IF EXISTS makes them safe to
# re-run against an already-built database.
def materialize_surface_readings(conn):
    print("Materializing surface_readings lookup table...")
    # Exact-tag membership test against a comma-joined kana_forms.info string, wrapped in
    # delimiters so e.g. "ok" can't spuriously match inside a longer tag name.
    deprioritized_predicate = " OR ".join(
        f"(',' || COALESCE(kf.info, '') || ',') LIKE '%,{tag},%'"
        for tag in DEPRIORITIZED_READING_TAGS
    )
    conn.executescript(
        f"""
        DROP TABLE IF EXISTS surface_readings;

        CREATE TABLE surface_readings (
            surface TEXT NOT NULL,
            reading TEXT NOT NULL,
            best_rank INTEGER NOT NULL,
            frequency_rank INTEGER,
            wordfreq_zipf REAL,
            -- 1 when this exact (surface, reading) pair has its OWN kanji_kana_links.frequency_rank
            -- (a real, directly-measured rank for this specific reading), 0 when frequency_rank above
            -- is only inherited from the entry's headword rank (er.rank) because the pair itself
            -- was never ranked. frequency_rank alone can't tell these apart (both cases end up with a
            -- non-NULL, entry-shared value) — see the ORDER BY below for why that distinction
            -- matters: 夜 defaulted to よ (inherited rank 357, same as よる's real rank 357, then
            -- won the wordfreq_zipf tiebreak on corpus noise) instead of よる.
            has_direct_rank INTEGER NOT NULL DEFAULT 0,
            -- JMdict's own order for this reading (the smallest kana_forms.id behind the pair).
            -- JMdict lists an entry's common reading first, so this breaks best_rank ties before
            -- wordfreq_zipf does: Jiten gives every reading of an entry the same rank (今日 = 93
            -- for きょう, こんにち, こんじつ, こんち), and wordfreq then picked こんにち.
            reading_order INTEGER NOT NULL
        );

        WITH entry_rank AS (
            -- Per-entry best (lowest) frequency rank, sourced from the kanji-kana links that carry it.
            -- The frequency list ranks an entry's written forms (the kanji headword), so propagating that
            -- rank to every writing lets kana spellings (こと, する) and alternate writings inherit it
            -- instead of reading as rank-none. Mirrors fetchBestRankBySurface()/word_frequency so
            -- surface_readings agrees, surface-for-surface, with every other frequency consumer.
            SELECT k.entry_id AS entry_id, MIN(kkl.frequency_rank) AS rank
            FROM kanji_kana_links kkl
            JOIN kanji k ON k.id = kkl.kanji_id
            WHERE kkl.frequency_rank IS NOT NULL
            GROUP BY k.entry_id
        )
        INSERT INTO surface_readings (surface, reading, best_rank, frequency_rank, wordfreq_zipf, has_direct_rank, reading_order)
        SELECT surface, reading,
               MIN(best_rank) AS best_rank,
               MIN(frequency_rank) AS frequency_rank,
               MAX(wordfreq_zipf) AS wordfreq_zipf,
               MAX(has_direct_rank) AS has_direct_rank,
               MIN(reading_order) AS reading_order
        FROM (
            -- Kanji form as surface, kana form as reading. Joins through kanji_kana_links (built
            -- from each reading's re_restr/appliesToKanji, see build_entry()) rather than raw
            -- entry_id, so a reading restricted to one kanji spelling in a multi-spelling entry
            -- can't leak onto a sibling spelling it was never valid for — entry_id alone doesn't
            -- imply validity once an entry has more than one kanji form. Prefers the exact
            -- (kanji,kana) pair rank, then falls back to the entry's best rank so the headword
            -- still sorts/scores when the specific pair is unranked. That fallback is deliberately
            -- entry-wide (same value for EVERY reading of a multi-reading entry, e.g. 二人's ににん
            -- and ふたり both inherit 474) — it exists so the surface still sorts/scores when
            -- NEITHER reading has its own pair-level rank, not to imply the readings are equally
            -- common. wordfreq_zipf is sourced per-READING (kf.wordfreq_zipf), not per-surface
            -- (kj.wordfreq_zipf) — this is the tiebreaker that actually distinguishes ににん (no
            -- real usage, NULL) from ふたり (real usage, ~4.27) when best_rank ties; see the ORDER
            -- BY below. Getting this from kj instead of kf was the root cause of 二人 defaulting to
            -- ににん and 一人 to いちにん — both readings shared one borrowed rank, so the tie broke
            -- alphabetically by reading (に before ふ, い before ひ) instead of by actual frequency.
            SELECT kj.text AS surface, kf.text AS reading,
                   COALESCE(kkl.frequency_rank, er.rank, {UNRANKED_RANK_SENTINEL})
                       + CASE WHEN {deprioritized_predicate} THEN {DEPRIORITIZED_READING_RANK_PENALTY} ELSE 0 END
                       AS best_rank,
                   COALESCE(kkl.frequency_rank, er.rank) AS frequency_rank,
                   kf.wordfreq_zipf AS wordfreq_zipf,
                   CASE WHEN kkl.frequency_rank IS NOT NULL THEN 1 ELSE 0 END AS has_direct_rank,
                   kf.id AS reading_order
            FROM kanji kj
            JOIN kanji_kana_links kkl ON kkl.kanji_id = kj.id
            JOIN kana_forms kf ON kf.id = kkl.kana_id
            LEFT JOIN entry_rank er ON er.entry_id = kj.entry_id
            UNION ALL
            -- Every kana form as its own surface. Without this branch the segmenter
            -- could only see kana surfaces for entries with NO kanji form at all, which
            -- silently excluded any word predominantly written in kana that also has
            -- a rare kanji form: このまま (この儘), ありがとう (有り難う), gikun like
            -- たゆたう (揺蕩う), and anything JMdict tags "usually written in kana alone."
            -- Hiragana-rendered text would then fall through to the unknown-token path,
            -- producing the kind of garbage segmentation 流されてたゆたうのこのまま showed.
            -- frequency_rank/best_rank are INHERITED from the entry's headword rank (er.rank) — was NULL —
            -- so common kana spellings carry frequency instead of rendering "–" in the lookup/split
            -- editor; wordfreq_zipf is still carried from the kana form itself.
            SELECT kf.text AS surface, kf.text AS reading,
                   COALESCE(er.rank, {UNRANKED_RANK_SENTINEL})
                       + CASE WHEN {deprioritized_predicate} THEN {DEPRIORITIZED_READING_RANK_PENALTY} ELSE 0 END
                       AS best_rank,
                   er.rank AS frequency_rank,
                   kf.wordfreq_zipf AS wordfreq_zipf,
                   0 AS has_direct_rank,
                   kf.id AS reading_order
            FROM kana_forms kf
            LEFT JOIN entry_rank er ON er.entry_id = kf.entry_id
        )
        GROUP BY surface, reading
        -- has_direct_rank DESC comes FIRST: a reading with its own real frequency_rank must never lose
        -- a tie to a sibling that merely inherited the same entry-wide best_rank (see the
        -- has_direct_rank column comment above — this is what fixes 夜 defaulting to よ). Then
        -- reading_order puts JMdict's first-listed reading ahead of a sibling with the same rank,
        -- and wordfreq_zipf DESC breaks any remaining tie by per-reading usage before falling back
        -- to alphabetical — SQLite sorts NULL first in ASC / last in DESC, so a reading with no
        -- real frequency signal (e.g. ににん) correctly loses to one that has it (ふたり) instead
        -- of winning-by-coincidence on kana ordering. See the branch-1 comment above.
        -- Rows go in in display order, so their rowids are that order: the app reads them back
        -- ORDER BY rowid (DictionaryStore.fetchSurfaceReadingData) instead of sorting at launch.
        ORDER BY surface ASC, MAX(has_direct_rank) DESC, MIN(best_rank) ASC, MIN(reading_order) ASC, MAX(wordfreq_zipf) DESC, reading ASC;

        CREATE INDEX idx_surface_readings_surface ON surface_readings(surface);
        """
    )
    surface_count = conn.execute("SELECT COUNT(*) FROM surface_readings").fetchone()[0]
    print(f"  Done: {surface_count} surface_readings rows materialized")


def materialize_word_frequency(conn):
    # Materialize word_frequency as an indexed table now that wordfreq_zipf (on kanji/kana_forms)
    # and frequency_rank (on kanji_kana_links) are fully populated. See the schema-phase note above for
    # why this is a table, not a view: the per-lookup LEFT JOIN was re-materializing the whole
    # view + building a throwaway index every call (~310ms). idx_wf_entry_id makes it an O(log n)
    # seek; kana_id/kanji_id indexes serve the reading-constrained frequency subqueries.
    print("Materializing word_frequency table...")
    conn.executescript(
        """
        DROP TABLE IF EXISTS word_frequency;

        CREATE TABLE word_frequency AS
            SELECT k.entry_id, k.id AS kanji_id, kf.id AS kana_id,
                   kkl.frequency_rank, k.wordfreq_zipf
            FROM kanji_kana_links kkl
            JOIN kanji k ON k.id = kkl.kanji_id
            JOIN kana_forms kf ON kf.id = kkl.kana_id
            UNION ALL
            SELECT kf.entry_id, NULL AS kanji_id, kf.id AS kana_id,
                   NULL AS frequency_rank,
                   -- A kana form JMdict flags as outdated, irregular, search-only or rare (ok, ik, sk,
                   -- rk, gikun) is not how the word is written, so its string's count is not the
                   -- word's: 麻's obsolete お (re_inf ok) carried the particle お's 6.32 and outranked 朝.
                   CASE WHEN COALESCE(kf.info, '') = '' THEN kf.wordfreq_zipf END
            FROM kana_forms kf;

        CREATE INDEX idx_wf_entry_id ON word_frequency(entry_id);
        """
    )
    wf_count = conn.execute("SELECT COUNT(*) FROM word_frequency").fetchone()[0]
    print(f"  Done: {wf_count} word_frequency rows materialized")


def materialize_surface_frequency(conn):
    # Builds surface_frequency: written surface → the frequency rank of THAT spelling. The list measures
    # each word twice — once as written in kanji, once as written in kana (the ㋕ rows) — and the
    # segmenter needs the one matching the text it is looking at: する is rank 10 in kana while its
    # kanji form 為る is rank 14848; 箱 is rank 1975 while kana はこ is 36205. import_frequency_ranks keeps only the kanji-spelling
    # rank (it lives on kanji_kana_links, which has no row for a kana-only spelling), so this table
    # is the only place the kana-spelling ranks land. Restricted to surfaces the dictionary
    # actually contains so it stays small. Owns its table (idempotent), like word_frequency.
    if not FREQUENCY_PATH.exists():
        raise RuntimeError(
            f"Frequency list not found at {FREQUENCY_PATH} — surface_frequency is required by the "
            "segmenter's cost model; see data-manifest.json."
        )

    print("Materializing surface_frequency table...")
    with open(FREQUENCY_PATH, "r", encoding="utf-8") as f:
        rows = json.load(f)

    best_rank_by_surface = {}

    def keep_best(surface, rank):
        # Several homographs share a spelling (する = 為る/刷る/掏る…); the surface's rank is its commonest.
        if not surface or rank is None:
            return
        existing = best_rank_by_surface.get(surface)
        if existing is None or rank < existing:
            best_rank_by_surface[surface] = rank

    for row in rows:
        if len(row) < 3 or row[1] != "freq":
            continue
        payload = row[2]
        if isinstance(payload, dict) and "reading" in payload:
            freq_info = payload.get("frequency", {})
            if str(freq_info.get("displayValue", "")).endswith("㋕"):
                keep_best(payload.get("reading"), freq_info.get("value"))
            else:
                keep_best(row[0], freq_info.get("value"))
        elif isinstance(payload, dict):
            keep_best(row[0], payload.get("value"))
        elif isinstance(payload, int):
            keep_best(row[0], payload)

    known_surfaces = {
        text for (text,) in conn.execute("SELECT text FROM kana_forms UNION SELECT text FROM kanji")
    }
    # A digit spelling (1発) is ranked as its kanji spelling (一発): the list only measures the latter.
    for kanji_text, rank in list(best_rank_by_surface.items()):
        for digit_text in digit_spellings(kanji_text):
            keep_best(digit_text, rank)
    # Number + counter compounds (3発) are ranked as their counter.
    for compound, counter_kanji in COUNTER_COMPOUND_RANK_SOURCE.items():
        keep_best(compound, best_rank_by_surface.get(counter_kanji))
    conn.executescript(
        """
        DROP TABLE IF EXISTS surface_frequency;
        CREATE TABLE surface_frequency (
            surface TEXT PRIMARY KEY,
            frequency_rank INTEGER NOT NULL
        ) WITHOUT ROWID;
        """
    )
    conn.executemany(
        "INSERT INTO surface_frequency (surface, frequency_rank) VALUES (?, ?)",
        ((surface, rank) for surface, rank in best_rank_by_surface.items() if surface in known_surfaces),
    )
    count = conn.execute("SELECT COUNT(*) FROM surface_frequency").fetchone()[0]
    print(f"  Done: {count} surface_frequency rows materialized")


# Every kana spelling of a noun entry with that entry's best frequency rank, the input to the app's
# fallback score for kana spellings the frequency list never ranked (DictionaryStore+Frequency.swift,
# addEntryFallbackScoresForUnlistedKana). The same query the app ran at launch, run once here:
# about a third of a second on the Mac, more on a phone.
def materialize_noun_kana_entry_rank(conn):
    conn.execute("""
        CREATE TABLE noun_kana_entry_rank (text TEXT PRIMARY KEY, rank INTEGER NOT NULL) WITHOUT ROWID
    """)
    conn.execute("""
        INSERT INTO noun_kana_entry_rank (text, rank)
        WITH entry_rank AS (
            SELECT entry_id, MIN(frequency_rank) AS rank
            FROM word_frequency WHERE frequency_rank IS NOT NULL GROUP BY entry_id
        )
        SELECT kf.text, MIN(er.rank)
        FROM kana_forms kf JOIN entry_rank er ON er.entry_id = kf.entry_id
        WHERE EXISTS (
            SELECT 1 FROM senses s
            WHERE s.entry_id = kf.entry_id AND ',' || s.pos || ',' GLOB '*,n,*'
        )
        GROUP BY kf.text
    """)
    count = conn.execute("SELECT COUNT(*) FROM noun_kana_entry_rank").fetchone()[0]
    print(f"  {count} noun kana spellings with an entry rank")


def materialize_canonical_entry_ids(conn):
    # Materializes DictionaryStore.fetchCanonicalEntryIDMap's surface → canonical entry id
    # ranking (same selection priority as fetchMatchedEntries: functional/deictic POS first,
    # then kana-only, then frequency-rank/wordfreq rank, then sense order, then entry id) as a plain
    # indexed table instead of recomputing it at every app startup. The ranking is a pure
    # function of the dictionary data — it never depends on anything at runtime — so there's
    # no reason to pay its cost (a window function over a multi-way join across all ~450k
    # surfaces) on the user's device instead of once here. Must be run after word_frequency
    # and entry_functional_pos are materialized, and kept in exact lockstep with
    # DictionaryStore.FrequencySQL — see that Swift file for the shared-definition rationale.
    #
    # The functional/deictic POS boost is gated to pure-kana surfaces (IS_PURE_KANA below),
    # mirroring fetchMatchedEntries's `matchKana && !matchKanji` gate on the same tier
    # (DictionaryStore+RowFetching.swift): particles like が/の have archaic kanji forms
    # (我, 乃), so an entry's functional-POS tag must not promote it over the kanji word a
    # kanji-surface lookup (tapping 我 in text) clearly intended. Without this gate here, this
    # table would rank kanji surfaces differently than the live query does — exactly the drift
    # testCanonicalEntryIDMapAgreesWithLiveRankingForEveryAmbiguousSurface exists to catch.
    conn.create_function("IS_PURE_KANA", 1, lambda text: 1 if _is_pure_kana(text) else 0)

    print("Materializing surface_canonical_entry lookup table...")
    conn.executescript(
        """
        DROP TABLE IF EXISTS surface_canonical_entry;

        CREATE TABLE surface_canonical_entry (
            surface TEXT PRIMARY KEY,
            entry_id INTEGER NOT NULL
        );

        WITH surfaces_with_entries AS (
            SELECT text AS surface, entry_id FROM kanji
            UNION ALL
            SELECT text AS surface, entry_id FROM kana_forms
        ),
        m AS (
            SELECT s.surface, s.entry_id,
                   MIN(wf.frequency_rank) AS rank,
                   MAX(wf.wordfreq_zipf) AS best_zipf,
                   EXISTS (SELECT 1 FROM kanji k WHERE k.entry_id = s.entry_id) AS has_kanji,
                   EXISTS (SELECT 1 FROM entry_functional_pos efp WHERE efp.entry_id = s.entry_id) AS is_functional,
                   NOT EXISTS (SELECT 1 FROM senses ps WHERE ps.entry_id = s.entry_id AND COALESCE(ps.misc, '') NOT LIKE '%work%' AND COALESCE(ps.pos, '') NOT LIKE '%n-pr%') AS is_proper_only,
                   COALESCE(MIN(sn.order_index), 2147483647) AS min_sense
            FROM surfaces_with_entries s
            LEFT JOIN word_frequency wf ON wf.entry_id = s.entry_id
                AND (EXISTS (SELECT 1 FROM kana_forms kf2 WHERE kf2.id = wf.kana_id AND kf2.text = s.surface)
                  OR EXISTS (SELECT 1 FROM kanji kj2 WHERE kj2.id = wf.kanji_id AND kj2.text = s.surface))
            LEFT JOIN senses sn ON sn.entry_id = s.entry_id
            GROUP BY s.surface, s.entry_id
        ),
        -- Adds a group-wide "does ANY entry sharing this surface have a real frequency rank" signal
        -- (mirrors DictionaryStore.FrequencySQL.siblingRealRankTier). A kanji row's wordfreq_zipf
        -- is scored on the literal string, identically for every entry that writes it — it can't
        -- tell 日-the-common-noun (ひ, frequency_rank 223) apart from 日-the-colloquial-counter-suffix
        -- (ち, no rank of its own), it's just repeating 日-the-character's overall corpus
        -- ubiquity. Without surface_best_rank below, that borrowed zipf fell into the pseudo-rank
        -- bucket table and numerically beat the noun's real rank.
        m2 AS (
            SELECT *, MIN(rank) OVER (PARTITION BY surface) AS surface_best_rank
            FROM m
        ),
        ranked AS (
            SELECT surface, entry_id,
                   ROW_NUMBER() OVER (
                       PARTITION BY surface
                       ORDER BY
                           is_proper_only ASC,
                           CASE WHEN is_functional = 1 AND IS_PURE_KANA(surface) THEN 0 ELSE 1 END ASC,
                           has_kanji ASC,
                           -- Don't let a zipf pseudo-rank rescue this entry past a sibling (same
                           -- surface) that has a genuine rank; a no-op when nobody in the group
                           -- has any real rank (then everyone lands in tier 0, unchanged from
                           -- before, and the zipf-beats-a-weak-rank COALESCE below still applies).
                           CASE
                               WHEN rank IS NOT NULL THEN 0
                               WHEN surface_best_rank IS NOT NULL THEN 1
                               ELSE 0
                           END ASC,
                           COALESCE(
                               rank,
                               CASE
                                   WHEN best_zipf >= 7.0 THEN 5
                                   WHEN best_zipf >= 6.5 THEN 25
                                   WHEN best_zipf >= 6.0 THEN 100
                                   WHEN best_zipf >= 5.5 THEN 300
                                   WHEN best_zipf >= 5.0 THEN 1000
                                   WHEN best_zipf >= 4.5 THEN 3000
                                   WHEN best_zipf >= 4.0 THEN 10000
                                   WHEN best_zipf >= 3.5 THEN 30000
                                   WHEN best_zipf >= 3.0 THEN 100000
                                   ELSE 500000
                               END,
                               9999999
                           ) ASC,
                           min_sense ASC,
                           entry_id ASC
                   ) AS rn
            FROM m2
        )
        INSERT INTO surface_canonical_entry (surface, entry_id)
        SELECT surface, entry_id FROM ranked WHERE rn = 1;
        """
    )
    sce_count = conn.execute("SELECT COUNT(*) FROM surface_canonical_entry").fetchone()[0]
    print(f"  Done: {sce_count} surfaces mapped to a canonical entry id")


def main():
    global OUTPUT_DB
    parser = argparse.ArgumentParser(description="Builds dictionary.sqlite from the upstream sources in data-manifest.json.")
    parser.add_argument("--output", type=Path, help="write the database here instead of Resources/dictionary.sqlite")
    parser.add_argument("--sources-only", action="store_true", help="fetch and verify every source, then exit")
    parser.add_argument("--emit-derived", type=Path, metavar="DIR", help="write the derived TSVs (pitch-accent, sentence-pairs, jlpt-vocab) to DIR, then exit")
    parser.add_argument("--refresh-kanji-etymology", action="store_true", help="rewrite Resources/kanji-etymology.json from the Wiktionary dump, then exit")
    parser.add_argument("--dump", metavar="PATH", help="with --refresh-kanji-etymology: use this already-downloaded dump instead of fetching one")
    args = parser.parse_args()
    if args.refresh_kanji_etymology:
        refresh_kanji_etymology(args.dump)
        return
    if args.output:
        OUTPUT_DB = args.output.resolve()

    start = time.time()
    if not (args.sources_only or args.emit_derived):
        check_build_tools()
    open_work_dir()
    try:
        ensure_sources()
        if args.sources_only:
            return
        if args.emit_derived:
            emit_derived_files(args.emit_derived)
            return
        build(start)
    finally:
        close_work_dir()


# Builds the database from the sources ensure_sources fetched into the work folder.
def build(start):
    print("Building dictionary.sqlite...")
    print(f"JMdict SHA256: {sha256_of_file(JMDICT_PATH)}")
    print(f"Frequency ranks: {FREQUENCY_PATH.name} ({sha256_of_file(FREQUENCY_PATH)})")

    build_database()
    print("Sources used:")
    for name, r in sorted(SOURCES_USED.items()):
        print(f"  {name}: {r.get('upstream_version') or r.get('last_modified') or '-'}  sha256 {r['sha256'][:16]}…  ({r['fetched_at']})")

    total = time.time() - start
    print_phase_summary(total)
    print(f"Done in {total:.2f}s")
    print(f"Output: {OUTPUT_DB}")


if __name__ == "__main__":
    main()
