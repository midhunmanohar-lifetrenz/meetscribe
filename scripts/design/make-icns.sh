#!/usr/bin/env bash
# Builds MeetScribe/AppIcon.icns (all ten sizes) from a 1024 px master PNG, e.g. the output
# of: scripts/design/make-icons.swift <folder> final   (writes <folder>/AppIcon-1024.png)
# Usage: scripts/design/make-icns.sh AppIcon-1024.png
set -euo pipefail
cd "$(dirname "$0")/../.."
MASTER="${1:?usage: make-icns.sh AppIcon-1024.png}"
SET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$SET"
for pt in 16 32 128 256 512; do
  sips -z "$pt" "$pt" "$MASTER" --out "$SET/icon_${pt}x${pt}.png" >/dev/null
  sips -z "$((pt * 2))" "$((pt * 2))" "$MASTER" --out "$SET/icon_${pt}x${pt}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o MeetScribe/AppIcon.icns
echo "Built MeetScribe/AppIcon.icns ($(du -h MeetScribe/AppIcon.icns | cut -f1))"
