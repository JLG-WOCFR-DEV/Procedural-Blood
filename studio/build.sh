#!/bin/sh
# Builds the program, its window and "Procedural Blood.app", all in build/.
#   studio/build.sh            everything
#   studio/build.sh window     only the library of the window
set -eu
cd "$(dirname "$0")/.."
export PATH="$HOME/.blood/bin:$PATH"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/build/rune-target}"
mkdir -p build

cargo build --release --lib --manifest-path studio/Cargo.toml
# in one move: a studio that is open keeps the one it has
cp "$CARGO_TARGET_DIR/release/libpblood_studio.dylib" build/libpblood_studio.dylib.new
mv build/libpblood_studio.dylib.new build/libpblood_studio.dylib
[ "${1:-}" = window ] && exit 0

blood build pblood.main -o build/pblood.new
mv build/pblood.new build/pblood

app="build/Procedural Blood.app"
new="build/app.new"
rm -rf "$new"
mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources"
cp build/pblood build/libpblood_studio.dylib "$new/Contents/MacOS/"
cp -R films looks "$new/Contents/Resources/"
version="$(sed -n 's/^    version: "\(.*\)"/\1/p' package.blood)"
cat > "$new/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Procedural Blood</string>
<key>CFBundleIdentifier</key><string>dev.pblood.studio</string>
<key>CFBundleExecutable</key><string>pblood</string>
<key>CFBundleIconFile</key><string>icon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.video</string>
<key>NSHighResolutionCapable</key><true/>
$(for of in RemovableVolumes NetworkVolumes DesktopFolder DocumentsFolder DownloadsFolder; do
    echo "<key>NS${of}UsageDescription</key><string>Your films are kept there: the studio reads them, saves them and exports them.</string>"
done)
</dict></plist>
PLIST
set="build/icon.iconset"
rm -rf "$set"
mkdir "$set"
for n in 16 32 128 256 512; do
    sips -z $n $n studio/icon.png --out "$set/icon_${n}x${n}.png" >/dev/null
    sips -z $((n * 2)) $((n * 2)) studio/icon.png --out "$set/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns "$set" -o "$new/Contents/Resources/icon.icns"
rm -r "$set"
codesign --force --sign - "$new/Contents/MacOS/libpblood_studio.dylib"
# Without a certificate, macOS knows an application by the hash of its program, and asks again after
# each build whether it may read the disk. Known by its name, it keeps the leave it was given.
codesign --force --sign - --requirements '=designated => identifier "dev.pblood.studio"' "$new"
rm -rf "$app"
mv "$new" "$app"
echo "$app"
