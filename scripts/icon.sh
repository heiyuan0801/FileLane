#!/bin/bash
# Export GPT Image's original transparent PNG at the ten macOS icon renditions.
set -euo pipefail
cd "$(dirname "$0")/.."
src="Resources/Artwork/FileLane.png"
catalog="Resources/Assets.xcassets"
setdir="$catalog/AppIcon.appiconset"
mkdir -p "$setdir"
printf '%s\n' '{"info":{"author":"xcode","version":1}}' > "$catalog/Contents.json"
{
  printf '{\n  "images": [\n'
  separator=""
  for points in 16 32 128 256 512; do
    for scale in 1 2; do
      pixels=$((points * scale))
      filename="FileLane-$points@$scale""x.png"
      /usr/bin/sips --resampleHeightWidth "$pixels" "$pixels" "$src" --out "$setdir/$filename" >/dev/null
      printf '%b    {"idiom":"mac","size":"%sx%s","scale":"%sx","filename":"%s"}' "$separator" "$points" "$points" "$scale" "$filename"
      separator=',\n'
    done
  done
  printf '\n  ],\n  "info": {"author":"xcode","version":1}\n}\n'
} > "$setdir/Contents.json"
