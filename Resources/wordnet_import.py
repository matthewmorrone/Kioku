"""Japanese WordNet into the dictionary: which words share a meaning, and how meanings are linked.

wordnet_words maps a Japanese spelling to the meanings (synsets) it belongs to; wordnet_links holds
the relations between meanings (hypernym, antonym, meronym, ...). The Japanese package supplies the
words; the English package built on the same synsets (Princeton WordNet 3.0) supplies most links.
"""
import xml.etree.ElementTree as ET


# Reads one WN-LMF file: (spelling, synset) pairs, the (synset, relation, synset) links including
# those recorded between two words' senses, and each synset's interlingual id.
def _read_lmf(stream):
    words, links, sense_links, sense_synset, ili = [], [], [], {}, {}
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
            links.extend((element.get("id"), r.get("relType"), r.get("target"))
                         for r in element.findall("SynsetRelation"))
            element.clear()
    links.extend((sense_synset[a], relation, sense_synset[b])
                 for a, relation, b in sense_links if a in sense_synset and b in sense_synset)
    return words, links, ili


# The identity a synset has across the two packages: its interlingual id, else its WordNet 3.0
# offset and part of speech from the end of the package-local id.
def _key(synset, ili):
    shared = ili.get(synset)
    return shared if shared and shared != "in" else synset.split("-", 2)[-1]


# Fills wordnet_words and wordnet_links (created by generate_db.py) from the two WN-LMF streams.
def import_wordnet(conn, japanese_stream, english_stream):
    japanese_words, japanese_links, japanese_ili = _read_lmf(japanese_stream)
    _, english_links, english_ili = _read_lmf(english_stream)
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
    print(f"  Done: {len(words)} WordNet word senses, {len(rows)} links")
