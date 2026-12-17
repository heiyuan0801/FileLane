#!/bin/bash
# Check the signed output, including the localized names Finder and AppKit read.
set -euo pipefail
app="$1"
contents="$app/Contents"
resources="$contents/Resources"
test -x "$contents/MacOS/FileLane"
test -s "$resources/AppIcon.icns"
test -s "$resources/Assets.car"
codesign --verify --deep --strict --verbose=2 "$app"
signature="$(codesign -dv --verbose=4 "$app" 2>&1)"
grep -q '^Authority=Apple Development:' <<< "$signature"
grep -q '^TeamIdentifier=[A-Z0-9]' <<< "$signature"
grep -q '^Identifier=local.wenjian.explorer$' <<< "$signature"
for key in CFBundleName CFBundleDisplayName CFBundleExecutable NSServices.0.NSPortName NSServices.1.NSPortName; do
  test "$(plutil -extract "$key" raw "$contents/Info.plist")" = FileLane
done
for lang in zh-Hans zh-Hant en ja; do
  dir="$resources/$lang.lproj"
  for name in CFBundleName CFBundleDisplayName; do
    test "$(plutil -extract "$name" raw "$dir/InfoPlist.strings")" = FileLane
  done
  test "$(plutil -extract FileLane raw "$dir/Localizable.strings")" = FileLane
  test "$(plutil -p "$dir/ServicesMenu.strings" | grep -c 'FileLane.*=>.*FileLane')" = 2
done
echo "FileLane signature, icon, four locales and Finder services verified."
