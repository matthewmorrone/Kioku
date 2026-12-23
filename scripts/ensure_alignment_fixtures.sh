#!/usr/bin/env bash
set -euo pipefail

DEST="${1:?usage: ensure_alignment_fixtures.sh <destination folder>}"
SOURCE="${ALIGNMENT_DATA:-$HOME/Projects/alignment}/fixtures"
REPO="${ALIGNMENT_DATA_REPO:-https://github.com/matthewmorrone/alignment-data.git}"
LIST="$DEST/alignment-songs.txt"
mkdir -p "$DEST"

if [[ ! -d "$SOURCE" ]]; then
  if compgen -G "$DEST/*.note.txt" > /dev/null; then
    echo "✓ Alignment songs already in $DEST"
    exit 0
  fi
  CLONE="$(mktemp -d)"
  trap 'rm -rf "$CLONE"' EXIT
  echo "→ No alignment songs at $SOURCE; cloning $REPO"
  if ! GIT_TERMINAL_PROMPT=0 git clone -q --depth 1 "$REPO" "$CLONE/data"; then
    echo "note: the alignment songs are in a private repo this machine can't read; tests that need them will skip"
    [[ -f "$LIST" ]] || echo "no songs" > "$LIST"
    exit 0
  fi
  SOURCE="$CLONE/data/fixtures"
fi

rsync -a --exclude .DS_Store "$SOURCE/" "$DEST/"
CONTENTS="$(cd "$SOURCE" && shasum -a 256 -- *)"
if [[ ! -f "$LIST" || "$CONTENTS" != "$(cat "$LIST")" ]]; then
  echo "$CONTENTS" > "$LIST"
fi
echo "✓ $(ls "$SOURCE" | grep -c '\.note\.txt$') alignment songs copied from $SOURCE to $DEST"
