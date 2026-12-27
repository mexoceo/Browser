#!/usr/bin/env bash
# Fonts are stored in this repo as base64 text (*.ttf.b64) so the whole
# source tree can be pushed as text. Decode them before building.
set -euo pipefail
cd "$(dirname "$0")/.."
# Reassemble split files (large fonts are stored as .b64.partNN chunks).
for first in $(find crates vendor -name '*.ttf.b64.part01' | sort); do
  base="${first%.part01}"
  if [ ! -f "$base" ]; then
    cat "$base".part* > "$base"
  fi
done
count=0
while IFS= read -r -d '' f; do
  out="${f%.b64}"
  if [ ! -f "$out" ]; then
    base64 -d "$f" > "$out"
    count=$((count+1))
  fi
done < <(find crates vendor -name '*.ttf.b64' -print0)
echo "decoded $count font(s)"
