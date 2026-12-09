#!/usr/bin/env bash
# Builds MeetScribe's built-in help (MeetScribe/Help, bundled in the app) from the
# tutorial (docs/tutorial) and the training videos (docs/videos).
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT=MeetScribe/Help
rm -rf "$OUT"
mkdir -p "$OUT/images/dark" "$OUT/videos"
cp docs/tutorial/images/*.png "$OUT/images/"
cp docs/tutorial/images/dark/*.png "$OUT/images/dark/" 2>/dev/null || true
cp docs/videos/*.mp4 docs/videos/*-poster.jpg "$OUT/videos/" 2>/dev/null || true
python3 scripts/docs/md2html.py docs/tutorial/Tutorial.md "$OUT/index.html" --videos docs/videos --dark-images
echo "Built $OUT ($(du -sh "$OUT" | cut -f1))"
