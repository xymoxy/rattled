#!/usr/bin/env bash
# app.sh : builds the game and packs it as RATTLED.app.
#
# SIGN="Developer ID Application: ..." signs it with that certificate. NOTARY=PROFILE also has Apple check it, with a profile
# that `xcrun notarytool store-credentials PROFILE` has saved.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
WORK="$(mktemp -d)"; ICONS="$WORK/rattled.iconset"; APP="$WORK/RATTLED.app"
mkdir -p "$ICONS" "$APP/Contents/MacOS" "$APP/Contents/Resources"
for n in 16 32 128 256 512; do
  sips -z $n $n assets/icon.png --out "$ICONS/icon_${n}x${n}.png" >/dev/null
  sips -z $((n * 2)) $((n * 2)) assets/icon.png --out "$ICONS/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns "$ICONS" -o "$APP/Contents/Resources/rattled.icns"
cp build/rattled "$APP/Contents/MacOS/rattled"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>RATTLED</string>
<key>CFBundleDisplayName</key><string>RATTLED</string>
<key>CFBundleIdentifier</key><string>local.rattle.rattled</string>
<key>CFBundleExecutable</key><string>rattled</string>
<key>CFBundleIconFile</key><string>rattled</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSApplicationCategoryType</key><string>public.app-category.games</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
cp LICENSE NOTICE "$APP/Contents/Resources/"
if [ -n "${SIGN:-}" ]; then
  codesign --force --options runtime --timestamp --sign "$SIGN" "$APP"
  if [ -n "${NOTARY:-}" ]; then
    ditto -c -k --keepParent "$APP" "$WORK/check.zip"
    xcrun notarytool submit "$WORK/check.zip" --keychain-profile "$NOTARY" --wait
    xcrun stapler staple "$APP"
  fi
else
  codesign --force --sign - "$APP"
fi
rm -rf RATTLED.app; mv "$APP" RATTLED.app; rm -rf "$WORK"
codesign --verify --strict RATTLED.app && du -sh RATTLED.app
