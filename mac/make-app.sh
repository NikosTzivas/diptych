#!/bin/sh
# Builds Diptych.app with the Command Line Tools (Xcode is not required).
set -e
cd "$(dirname "$0")"
swift build -c release
APP=Diptych.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Diptych "$APP/Contents/MacOS/Diptych"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/logo.png "$APP/Contents/Resources/logo.png"
SET=$(mktemp -d)/Diptych.iconset
mkdir -p "$SET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/logo.png --out "$SET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) Resources/logo.png --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$APP/Contents/Resources/Diptych.icns"
# A stable certificate keeps the Screen Recording permission across rebuilds.
if security find-identity -p codesigning | grep -q "Diptych Dev"; then
  codesign --force --sign "Diptych Dev" "$APP"
else
  codesign --force --sign - "$APP"
fi
echo "Built $APP"
