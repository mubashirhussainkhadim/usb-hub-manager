#!/bin/zsh
# Builds a universal "USB Hub Manager.app" (menu bar app, ad-hoc signed) and a release zip into ./dist.
set -e
cd "$(dirname "$0")"
APP="dist/USB Hub Manager.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"; cp AppIcon.icns "$APP/Contents/Resources/"
for arch in arm64 x86_64; do
  clang -O2 -arch $arch -mmacosx-version-min=14.0 -c usbpower.c -o dist/usbpower-$arch.o
  swiftc -O -swift-version 5 -target $arch-apple-macos14.0 main.swift dist/usbpower-$arch.o -import-objc-header bridge.h \
    -framework AppKit -framework IOKit -framework CoreAudio -framework ServiceManagement -framework UserNotifications \
    -o dist/uhm-$arch
done
lipo -create dist/uhm-arm64 dist/uhm-x86_64 -output "$APP/Contents/MacOS/USBHubManager"
rm dist/uhm-* dist/usbpower-*.o
codesign --force --sign - "$APP"
ditto -c -k --keepParent "$APP" dist/USBHubManager-macOS.zip
echo "Built: $APP"
