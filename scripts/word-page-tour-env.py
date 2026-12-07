"""Prints the launch environment JSON for a word page tour: word-page-tour-env.py <words json> <run name>."""
import json
import sys

print(json.dumps({"KIOKU_WORD_TOUR": sys.argv[1], "KIOKU_WORD_TOUR_RUN": sys.argv[2]}))
