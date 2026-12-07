"""Stitches a word tour's scroll-step screenshots into one full-length image per page.

Usage: word-page-tour-stitch.py <run folder>. Reads NN-word.json (scroll geometry written by
WordPageTour) and NN-word-PP.png, writes NN-word-full.png. The pinned header comes from the first
step; each later step contributes the scrolling region below the header, placed by its scroll offset.
"""
import json
import sys
from pathlib import Path

from PIL import Image, ImageChops


def header_bottom(first, second):
    # The pinned header is identical in both steps; the first differing row is where scrolling content starts.
    diff = ImageChops.difference(first.convert("RGB"), second.convert("RGB")).convert("L")
    box = diff.point(lambda v: 255 if v > 24 else 0).getbbox()
    return box[1] if box else 0


def stitch(run, geometry_file):
    geometry = json.loads(geometry_file.read_text())
    stem = geometry_file.stem
    pieces = sorted(geometry["pieces"], key=lambda p: p["index"])
    images = [Image.open(run / f"{stem}-{int(p['index']):02d}.png") for p in pieces]
    if len(images) < 2:
        images[0].save(run / f"{stem}-full.png")
        return
    scale = images[0].width / geometry["windowWidth"]
    top = header_bottom(images[0], images[1])
    base = pieces[0]["offset"]
    scroll_bottom = int((geometry["scrollFrame"][1] + geometry["scrollFrame"][3]) * scale)
    last_shift = int((pieces[-1]["offset"] - base) * scale)
    canvas = Image.new("RGB", (images[0].width, scroll_bottom + last_shift))
    canvas.paste(images[0].convert("RGB"), (0, 0))
    for piece, image in zip(pieces[1:], images[1:]):
        shift = int((piece["offset"] - base) * scale)
        canvas.paste(image.convert("RGB").crop((0, top, image.width, scroll_bottom)), (0, top + shift))
    canvas.save(run / f"{stem}-full.png")


def main():
    run = Path(sys.argv[1])
    for geometry_file in sorted(run.glob("*.json")):
        try:
            stitch(run, geometry_file)
        except (OSError, KeyError, ValueError) as error:
            print(f"could not stitch {geometry_file.name}: {error}")


if __name__ == "__main__":
    main()
