"""Japanese WordNet into the dictionary: which words share a meaning, and how meanings are linked.

wordnet_words maps a Japanese spelling to the meanings (synsets) it belongs to; wordnet_links holds
the relations between meanings (hypernym, antonym, meronym, ...). The Japanese package supplies the
words; the English package built on the same synsets (Princeton WordNet 3.0) supplies most links.
"""
import collections
import re
import xml.etree.ElementTree as ET


# WordNet's noun and verb categories under the names the app shows. Categories left out (adjectives,
# adverbs, the catch-alls) say nothing about a word's subject, so they tag nothing.
TAG_NAMES = {
    "noun.act": "Actions", "noun.animal": "Animals", "noun.artifact": "Things",
    "noun.attribute": "Qualities", "noun.body": "Body", "noun.cognition": "Mind",
    "noun.communication": "Communication", "noun.event": "Events", "noun.feeling": "Feelings",
    "noun.food": "Food", "noun.group": "Groups", "noun.location": "Places", "noun.motive": "Motives",
    "noun.object": "Nature", "noun.person": "People", "noun.phenomenon": "Phenomena",
    "noun.plant": "Plants", "noun.possession": "Money", "noun.process": "Processes",
    "noun.quantity": "Quantities", "noun.relation": "Relations", "noun.shape": "Shapes",
    "noun.state": "States", "noun.substance": "Materials", "noun.time": "Time",
    "verb.body": "Body", "verb.change": "Change", "verb.cognition": "Mind",
    "verb.communication": "Communication", "verb.competition": "Competition",
    "verb.consumption": "Food", "verb.contact": "Contact", "verb.creation": "Making",
    "verb.emotion": "Feelings", "verb.motion": "Movement", "verb.perception": "Senses",
    "verb.possession": "Money", "verb.social": "Social", "verb.stative": "States",
    "verb.weather": "Phenomena",
}


# Reads one WN-LMF file: (spelling, synset) pairs, the (synset, relation, synset) links including
# those recorded between two words' senses, each synset's interlingual id, and its category
# (the English package alone records one).
def _read_lmf(stream):
    words, links, sense_links, sense_synset, ili, lexfiles = [], [], [], {}, {}, {}
    for _, element in ET.iterparse(stream):
        if element.tag == "LexicalEntry":
            forms = [child.get("writtenForm") for child in element if child.tag in ("Lemma", "Form")]
            for sense in element.findall("Sense"):
                sense_synset[sense.get("id")] = sense.get("synset")
                words.extend((form, sense.get("synset")) for form in forms)
                sense_links.extend((sense.get("id"), r.get("relType"), r.get("target"))
                                   for r in sense.findall("SenseRelation"))
            element.clear()
        elif element.tag == "Synset":
            ili[element.get("id")] = element.get("ili")
            lexfiles[element.get("id")] = element.get("lexfile")
            links.extend((element.get("id"), r.get("relType"), r.get("target"))
                         for r in element.findall("SynsetRelation"))
            element.clear()
    links.extend((sense_synset[a], relation, sense_synset[b])
                 for a, relation, b in sense_links if a in sense_synset and b in sense_synset)
    return words, links, ili, lexfiles


# The identity a synset has across the two packages: its interlingual id, else its WordNet 3.0
# offset and part of speech from the end of the package-local id.
def _key(synset, ili):
    shared = ili.get(synset)
    return shared if shared and shared != "in" else synset.split("-", 2)[-1]


# One tag per dictionary entry, from the meaning its English gloss and Japanese spelling agree on:
# for each of the first two senses' glosses, the English word's meanings in WordNet's own order,
# taking the first that one of the entry's spellings also has. Spelling alone picks wrong meanings.
def _entry_tags(conn, japanese, english):
    spelled, named = collections.defaultdict(set), collections.defaultdict(list)
    for word, key in japanese:
        spelled[word].add(key)
    for word, key in english[0]:
        named[word.lower()].append(key)
    categories = english[1]
    forms = collections.defaultdict(set)
    for table in ("kanji", "kana_forms"):
        for entry_id, text in conn.execute(f"SELECT entry_id, text FROM {table}"):
            if text in spelled:
                forms[entry_id] |= spelled[text]
    glosses = collections.defaultdict(dict)
    for entry_id, sense_id, gloss in conn.execute(
            "SELECT s.entry_id, s.id, g.gloss FROM senses s JOIN glosses g ON g.sense_id = s.id ORDER BY s.id, g.id"):
        if entry_id in forms:
            glosses[entry_id].setdefault(sense_id, []).append(gloss)
    parenthesised = re.compile(r"\s*\([^()]*\)")
    for entry_id in sorted(glosses):
        for sense in list(glosses[entry_id].values())[:2]:
            # Twice, for one level of nesting: "dog (Canis (lupus) familiaris)".
            plain = (parenthesised.sub("", parenthesised.sub("", g)).lower().removeprefix("to ").strip() for g in sense)
            found = next((TAG_NAMES[categories[key]] for g in plain for key in named.get(g, ())
                          if key in forms[entry_id] and categories.get(key) in TAG_NAMES), None)
            if found:
                yield entry_id, found
                break


# Fills entry_tags, wordnet_words and wordnet_links (created by generate_db.py) from the two WN-LMF streams.
def import_wordnet(conn, japanese_stream, english_stream):
    japanese_words, japanese_links, japanese_ili, _ = _read_lmf(japanese_stream)
    english_words, english_links, english_ili, lexfiles = _read_lmf(english_stream)
    ids = {}

    # Small integers for synsets, assigned in reading order so rebuilds number them alike.
    def synset_id(key):
        return ids.setdefault(key, len(ids) + 1)

    words = sorted({(word, synset_id(_key(synset, japanese_ili))) for word, synset in japanese_words})
    links = set()
    for source, ili in ((japanese_links, japanese_ili), (english_links, english_ili)):
        for a, relation, b in source:
            links.add((_key(a, ili), relation, _key(b, ili)))
    rows = [(synset_id(a), relation, synset_id(b)) for a, relation, b in sorted(links)]
    if not words or not rows:
        raise RuntimeError(f"WordNet import found {len(words)} words and {len(rows)} links")
    conn.executemany("INSERT INTO wordnet_words VALUES (?, ?)", words)
    conn.executemany("INSERT INTO wordnet_links VALUES (?, ?, ?)", rows)
    tags = list(_entry_tags(
        conn,
        [(word, _key(synset, japanese_ili)) for word, synset in japanese_words],
        ([(word, _key(synset, english_ili)) for word, synset in english_words],
         {_key(synset, english_ili): category for synset, category in lexfiles.items()})))
    if not tags:
        raise RuntimeError("WordNet import tagged no entries")
    conn.executemany("INSERT INTO entry_tags VALUES (?, ?)", tags)
    print(f"  Done: {len(words)} WordNet word senses, {len(rows)} links, {len(tags)} entries tagged")
