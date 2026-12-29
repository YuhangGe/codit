#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-12.0}"
cargo build --release --locked
release="${CARGO_TARGET_DIR:-target}/release"
# The DMG builder supplies a fresh destination inside its staging directory.
app=${1:-"$release/Codit.app"}
package=$(cargo pkgid --locked -p codit)
version=${package##*[#@]}
contents="$app/Contents"
resources="$contents/Resources"
mkdir -p "$contents/MacOS" "$resources"
cp "$release/codit" "$contents/MacOS/Codit"
cp THIRD_PARTY_LICENSES.txt "$resources/"
cp assets/Codit.icns "$resources/"
cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>Codit</string>
    <key>CFBundleName</key><string>Codit</string>
    <key>CFBundleIconFile</key><string>Codit.icns</string>
    <key>CFBundleIdentifier</key><string>local.codit.editor</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>$MACOSX_DEPLOYMENT_TARGET</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
# ScintillaView reads its custom mouse cursors from the main bundle.
res=vendor/scintilla/cocoa/res
for cursor in mac_cursor_busy mac_cursor_flipped; do
    sips -s format tiff "$res/$cursor@2x.png" --out "$resources/$cursor.tiff" >/dev/null
    sips -s dpiWidth 144 -s dpiHeight 144 "$resources/$cursor.tiff" >/dev/null
done
codesign --force --sign - "$app"
codesign --verify --strict "$app"
du -sh "$app"
