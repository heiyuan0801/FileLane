#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist .build
arch="$(uname -m)"
derived="$PWD/.build/filelane-xcode"
tmp="$(mktemp -d "$PWD/.build/package-XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT

# Set DEVELOPMENT_TEAM in Signing.local.xcconfig or pass it to this script.
# Sign inside Xcode, then ship the resulting bundle without modifying it.
xcodebuild -project FileLane.xcodeproj -scheme FileLane -configuration Release \
  -destination "platform=macOS,arch=$arch" -derivedDataPath "$derived" \
  -disableAutomaticPackageResolution ONLY_ACTIVE_ARCH=YES "$@" build
app="$derived/Build/Products/Release/FileLane.app"
scripts/verify-app.sh "$app"
zip="FileLane-$arch.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$tmp/$zip"
unzip -tq "$tmp/$zip"
if [[ -d dist/FileLane.app ]]; then mv dist/FileLane.app "$tmp/previous.app"; fi
if ! mv "$app" dist/FileLane.app; then
  if [[ -d "$tmp/previous.app" ]]; then mv "$tmp/previous.app" dist/FileLane.app; fi
  exit 1
fi
mv "$tmp/$zip" dist/
echo "$PWD/dist/FileLane.app"
