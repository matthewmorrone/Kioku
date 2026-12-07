#!/usr/bin/env bash
# Opens N random word detail pages on a connected iPhone, scrolls each one top to bottom with
# screenshots, checks for obvious breakage, and collects the results. Two ways to run it:
#
#   MODE=inapp (default)  the tour runs inside a debug build of Kioku (Kioku/Words/WordPageTour.swift).
#                         No extra app on the phone, Kioku stays open, one stitched full-length image
#                         per page. A red "WORD TOUR n/N" pill shows on screen while it runs.
#   MODE=ui               the KiokuUITests target drives the app the way a person would: types the word
#                         into Words search and taps the result. Installs the icon-less UI-test runner
#                         app, shows iOS's "running UI automation" indicator, and kills Kioku at the end.
#                         Screenshots are screen-sized steps, not stitched.
#
# The phone must stay awake and unlocked either way; the tour takes a few minutes.
#
#   [MODE=inapp|ui] DEVICE=<udid> scripts/word-page-tour.sh [count=20] [seed] [dictionary.sqlite]
#
# Words are drawn here, seeded, from the dictionary (default: the dictionary-dev release, fetched into
# a temp folder). Output: .word-tour/<seed>/ with NN-word-PP.png scroll steps, NN-word-full.png
# stitched pages, and report.txt. Same seed + same dictionary = same words.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEVICE="${DEVICE:?set DEVICE to the UDID of the phone (xcrun devicectl list devices)}"
COUNT="${1:-20}"
SEED="${2:-$(date +%s)}"
DICT="${3:-}"
OUT="$ROOT/.word-tour/$SEED"
BUNDLE_ID="matthewmorrone.Kioku"
MODE="${MODE:-inapp}"
mkdir -p "$OUT"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if [[ -z "$DICT" ]]; then
  echo "→ Fetching the dictionary-dev database"
  gh release download dictionary-dev --repo matthewmorrone/Kioku --pattern dictionary.sqlite.xz --dir "$TMP"
  xz -d "$TMP/dictionary.sqlite.xz"
  DICT="$TMP/dictionary.sqlite"
fi

WORDS=$(python3 "$ROOT/scripts/word-page-tour-words.py" "$DICT" "$SEED" "$COUNT")

if [[ "$MODE" == "ui" ]]; then
  echo "→ Running the UI-test tour ($COUNT words, seed $SEED) on the phone; keep it unlocked"
  TEST_RUNNER_WORD_TOUR_WORDS="$WORDS" \
    xcodebuild test -project "$ROOT/Kioku.xcodeproj" -scheme Kioku -destination "id=$DEVICE" \
      -only-testing KiokuUITests/WordPageTourUITests -resultBundlePath "$OUT/Tour.xcresult" > "$OUT/xcodebuild.log" 2>&1 \
    || echo "(xcodebuild reported failures; the report below says which)"
  xcrun xcresulttool export attachments --path "$OUT/Tour.xcresult" --output-path "$OUT/shots" > /dev/null 2>&1 || true
  python3 "$ROOT/scripts/word-page-tour-collect.py" "$OUT/shots" "$OUT"
  echo "→ Results in $OUT"
  [[ -f "$OUT/report.txt" ]] && cat "$OUT/report.txt"
  exit 0
fi

echo "→ Building the debug app for the phone"
xcodebuild build -project "$ROOT/Kioku.xcodeproj" -scheme Kioku -destination "id=$DEVICE" > "$OUT/build.log" 2>&1 \
  || { echo "build failed, see $OUT/build.log"; tail -20 "$OUT/build.log"; exit 1; }
BUILD_DIR=$(xcodebuild -showBuildSettings -project "$ROOT/Kioku.xcodeproj" -scheme Kioku -destination "id=$DEVICE" 2>/dev/null | sed -n 's/^ *TARGET_BUILD_DIR = //p')
PRODUCT=$(xcodebuild -showBuildSettings -project "$ROOT/Kioku.xcodeproj" -scheme Kioku -destination "id=$DEVICE" 2>/dev/null | sed -n 's/^ *FULL_PRODUCT_NAME = //p' | head -1)
APP="$BUILD_DIR/$PRODUCT"
echo "→ Installing $APP"
xcrun devicectl device install app --device "$DEVICE" "$APP" > "$OUT/install.log" 2>&1 \
  || { echo "install failed, see $OUT/install.log"; exit 1; }

echo "→ Launching the tour ($COUNT words, seed $SEED); keep the phone unlocked"
xcrun devicectl device process launch --device "$DEVICE" --terminate-existing \
  --environment-variables "$(python3 "$ROOT/scripts/word-page-tour-env.py" "$WORDS" "$SEED")" \
  "$BUNDLE_ID" > "$OUT/launch.log" 2>&1 || { echo "launch failed, see $OUT/launch.log"; exit 1; }

# DONE appears when the report is written. 20 words take ~4 min; allow 12 s per word plus a minute.
DEADLINE=$(( $(date +%s) + COUNT * 12 + 60 ))
FOUND=0
while [[ $(date +%s) -lt $DEADLINE && $FOUND -eq 0 ]]; do
  sleep 10
  if xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer --domain-identifier "$BUNDLE_ID" \
       --source "Documents/word-tour/$SEED/DONE" --destination "$TMP/DONE" > /dev/null 2>&1; then FOUND=1; fi
done
[[ $FOUND -eq 1 ]] || echo "(tour did not finish in time; pulling what exists)"

xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer --domain-identifier "$BUNDLE_ID" \
  --source "Documents/word-tour/$SEED" --destination "$OUT" > "$OUT/pull.log" 2>&1 || echo "pull failed, see $OUT/pull.log"
python3 "$ROOT/scripts/word-page-tour-stitch.py" "$OUT"
echo "→ Results in $OUT"
[[ -f "$OUT/report.txt" ]] && cat "$OUT/report.txt"
