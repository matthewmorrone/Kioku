#!/bin/zsh
# Compiles the app's real segmenter sources (cli/kioku-sources.txt) into work/segcli — no app or
# device build. The only patch: absorbingBoundCharacters is made internal so `fit`
# can build the lattice once per sentence and re-run just the path search per setting.
# If the compiler reports a missing type, add that file to cli/kioku-sources.txt.
set -e
HERE=${0:a:h}; ROOT=${HERE:h:h:h}; SRC=$ROOT/Kioku; WORK=${HERE:h}/work
mkdir -p $WORK/build
sed -e 's/private func absorbingBoundCharacters/func absorbingBoundCharacters/' \
  $SRC/Dictionary/Segmenter/Segmenter.swift > $WORK/build/Segmenter.swift
# FuriganaAttributedString draws with UIKit; on the Mac the same CoreText code runs against AppKit's font.
sed -e 's/^import UIKit$/import AppKit\
typealias UIFont = NSFont/' \
  $SRC/Read/Furigana/FuriganaAttributedString.swift > $WORK/build/FuriganaAttributedString.swift
# The two reading votes read APPLE_VOTE / PHRASE_VOTE so a sweep needs one build, not one per value.
sed -e 's|static let appleVote = 2.0|static let appleVote = Double(ProcessInfo.processInfo.environment["APPLE_VOTE"] ?? "") ?? 2.0|' \
  -e 's|static let phraseVote = 2.0|static let phraseVote = Double(ProcessInfo.processInfo.environment["PHRASE_VOTE"] ?? "") ?? 2.0|' \
  $SRC/Read/Furigana/ReadingContextTable.swift > $WORK/build/ReadingContextTable.swift
cp $HERE/main.swift $WORK/build/main.swift
sed -i '' "s|URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path|\"$ROOT\"|" $WORK/build/main.swift
FILES=()
for f in $(cat $HERE/kioku-sources.txt); do
  case $f in
    Dictionary/Segmenter/Segmenter.swift) FILES+=($WORK/build/Segmenter.swift) ;;
    Read/Furigana/FuriganaAttributedString.swift) FILES+=($WORK/build/FuriganaAttributedString.swift) ;;
    Read/Furigana/ReadingContextTable.swift) FILES+=($WORK/build/ReadingContextTable.swift) ;;
    *) FILES+=($SRC/$f) ;;
  esac
done
# WordOfTheDayMirror lives in Shared/ (also compiled into the widget), outside Kioku/.
FILES+=($ROOT/Shared/WordOfTheDayMirror.swift)
swiftc -O -o $WORK/segcli.bin $FILES $HERE/Stub.swift $WORK/build/main.swift -lsqlite3
# work/segcli is a wrapper: without DB it downloads the pinned dictionary to a temp folder and deletes it on exit.
cat > $WORK/segcli <<WRAPPER
#!/bin/zsh
if [[ -z "\$DB" ]]; then
  TMP=\$(mktemp -d) || exit 1
  trap 'rm -rf "\$TMP"' EXIT INT TERM
  bash "$ROOT/scripts/ensure_dictionary.sh" "\$TMP/dictionary.sqlite" >&2 || exit 1
  export DB="\$TMP/dictionary.sqlite"
fi
"$WORK/segcli.bin" "\$@"
WRAPPER
chmod +x $WORK/segcli
echo "built $WORK/segcli"
