#!/bin/bash
# Builds the main Screen Audit app into ~/Applications. Called by install.sh.
set -e
cd "$(dirname "$0")"
APP="$HOME/Applications/Screen Audit.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -o "$APP/Contents/MacOS/ScreenAudit" main.swift \
  -framework AppKit -framework ScreenCaptureKit -framework AVFoundation
cp Info.plist "$APP/Contents/Info.plist"
cp "../assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier io.github.screenaudit -r="designated => identifier \"io.github.screenaudit\"" "$APP"
codesign -dv "$APP" 2>&1 | grep -E "Identifier|Signature"
