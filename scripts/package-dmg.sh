#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

mkdir -p build
work=$(mktemp -d "$PWD/build/.codit-dmg.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

payload="$work/Codit"
app="$payload/Codit.app"
scripts/package-macos.sh "$app"
ln -s /Applications "$payload/Applications"

version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
arch=$(lipo -archs "$app/Contents/MacOS/Codit" | tr ' ' '-')
output="build/Codit-$version-$arch.dmg"
image="$work/Codit.dmg"

# Newer macOS uses diskutil for image creation. Both paths produce read-only LZMA images.
if diskutil image create from --help >/dev/null 2>&1; then
    diskutil image create from --format ULMO --volumeName Codit "$payload" "$image"
else
    hdiutil create -quiet -format ULMO -fs HFS+ -volname Codit -srcfolder "$payload" "$image"
fi
hdiutil verify -quiet "$image"
mv -f "$image" "$output"
printf '%s (%s bytes)\n' "$output" "$(stat -f %z "$output")"
