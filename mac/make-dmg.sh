#!/bin/sh
# Packages Diptych.app into a drag-to-Applications disk image.
set -e
cd "$(dirname "$0")"
./make-app.sh
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
DMG="Diptych-$VERSION-$(uname -m).dmg"
STAGE=$(mktemp -d)
cp -R Diptych.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname Diptych -srcfolder "$STAGE" -ov -format UDZO "$DMG"
rm -rf "$STAGE"
echo "Built mac/$DMG"
