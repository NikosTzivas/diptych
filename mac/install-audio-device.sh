#!/bin/sh
# Adds "Diptych Tablet" to the Mac's sound outputs. Asks for your password.
# Remove it again with:  ./install-audio-device.sh remove
set -e
cd "$(dirname "$0")"
DEST=/Library/Audio/Plug-Ins/HAL/DiptychAudio.driver
if [ "$1" = "remove" ]; then
  sudo rm -rf "$DEST"
  sudo killall coreaudiod
  echo "Removed Diptych Tablet"
  exit 0
fi
# libASPL (MIT) does the Core Audio plug-in plumbing. Pinned to one release.
LIB=.build/libASPL
[ -d "$LIB" ] || git clone --depth 1 --branch v3.1.2 https://github.com/gavv/libASPL.git "$LIB"
OUT=.build/DiptychAudio.driver
rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS"
cp AudioDevice/Info.plist "$OUT/Contents/Info.plist"
clang++ -std=c++17 -O2 -bundle -I "$LIB/include" -I "$LIB/src" \
  "$LIB"/src/*.cpp AudioDevice/Driver.cpp \
  -framework CoreFoundation -framework CoreAudio \
  -o "$OUT/Contents/MacOS/DiptychAudio"
codesign --force --sign - "$OUT"
sudo mkdir -p /Library/Audio/Plug-Ins/HAL
sudo rm -rf "$DEST"
sudo cp -R "$OUT" "$DEST"
sudo chown -R root:wheel "$DEST"
sudo killall coreaudiod
echo "Installed: choose Diptych Tablet in the Sound menu"
