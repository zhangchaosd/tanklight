#!/bin/bash
# Builds dist/TankLight.app and a zip file of it.
#
# Without a certificate the app is signed ad hoc, which is enough to run it. To sign it for other
# people, set SIGN_IDENTITY to the name of a "Developer ID Application" certificate.
set -euo pipefail
cd "$(dirname "$0")/.."

app=dist/TankLight.app
version=$(plutil -extract CFBundleShortVersionString raw Support/Info.plist)

swift build -c release --arch arm64
binary=$(swift build -c release --arch arm64 --show-bin-path)/TankLight

rm -rf dist
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/TankLight"
strip -S -x "$app/Contents/MacOS/TankLight"          # the symbols contain paths of this computer
cp Support/Info.plist "$app/Contents/Info.plist"
cp -R Support/*.lproj "$app/Contents/Resources/"

icons=$(mktemp -d)
trap 'rm -rf "$icons"' EXIT
swift Scripts/make-icon.swift "$icons/AppIcon.iconset"
iconutil -c icns -o "$app/Contents/Resources/AppIcon.icns" "$icons/AppIcon.iconset"

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$app"
else
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"

archive="TankLight-$version-macos-arm64.zip"
ditto -c -k --keepParent "$app" "dist/$archive"
(cd dist && shasum -a 256 "$archive" | tee "$archive.sha256")
