#!/bin/bash
# Builds the webcam helper. Separate bundle, so the main app's Screen Recording permission is untouched.
set -e
cd "$(dirname "$0")"
APP="$HOME/Applications/Screen Audit Camera.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -o "$APP/Contents/MacOS/ScreenAuditCamera" camera.swift \
  -framework AppKit -framework AVFoundation -framework CoreImage -framework Vision
cp Info.plist "$APP/Contents/Info.plist"
cp "../../assets/CameraIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier io.github.screenaudit.camera -r="designated => identifier \"io.github.screenaudit.camera\"" "$APP"
