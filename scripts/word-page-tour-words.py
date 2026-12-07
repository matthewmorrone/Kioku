"""Draws the words for a word page tour: prints a JSON list [[entryID, "surface"], …].

Usage: word-page-tour-words.py <dictionary.sqlite> <seed> <count>. Common entries only (frequency
zipf >= 3.5), each with its first kanji form or, without one, its first kana form. The same seed
and dictionary give the same words.
"""
import json
import random
import sqlite3
import sys

db, seed, count = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
conn = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
pool = conn.execute(
    """SELECT f.entry_id, COALESCE((SELECT text FROM kanji WHERE entry_id = f.entry_id ORDER BY id LIMIT 1),
                                   (SELECT text FROM kana_forms WHERE entry_id = f.entry_id ORDER BY id LIMIT 1))
       FROM (SELECT entry_id FROM word_frequency WHERE wordfreq_zipf >= 3.5 GROUP BY entry_id ORDER BY entry_id) f"""
).fetchall()
print(json.dumps(random.Random(seed).sample(pool, count), ensure_ascii=False))
