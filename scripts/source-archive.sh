#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build dist
temp="$(mktemp -d "$PWD/.build/archive-XXXXXXXX")"
trap 'rm -rf "$temp"' EXIT
root="$temp/FileLane"
mkdir -p "$root/FileLane.xcodeproj"
cp -R Package.swift .gitignore README.md Sources Tests Resources docs scripts "$root/"
cp -R FileLane.xcodeproj/project.pbxproj FileLane.xcodeproj/xcshareddata "$root/FileLane.xcodeproj/"
find "$root" -name .DS_Store -delete
ditto -c -k --norsrc --keepParent "$root" "$temp/FileLane-Source.zip"
unzip -tq "$temp/FileLane-Source.zip"
mv "$temp/FileLane-Source.zip" dist/
