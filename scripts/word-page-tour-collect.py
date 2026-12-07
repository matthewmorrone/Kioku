"""Names the exported UI-test attachments of a word tour: word-page-tour-collect.py <shots dir> <out dir>.

xcresulttool exports attachments under UUID file names with a manifest.json; this copies the tour's
screenshots to <out>/<name>.png and the "word-tour-report" to <out>/report.txt.
"""
import json
import shutil
import sys
from pathlib import Path

shots, out = Path(sys.argv[1]), Path(sys.argv[2])
manifest = shots / "manifest.json"
if not manifest.exists():
    print(f"no manifest in {shots}")
    sys.exit(0)
for test in json.loads(manifest.read_text()):
    for attachment in test.get("attachments", []):
        name = attachment.get("suggestedHumanReadableName", "")
        source = shots / attachment["exportedFileName"]
        if name.startswith("word-tour-report"):
            shutil.copy(source, out / "report.txt")
        elif name[:2].isdigit() and source.suffix == ".png":
            # "01-word-00_0_<uuid>.png" → "01-word-00.png"
            shutil.copy(source, out / (name.split("_0_")[0] + ".png"))
