#!/bin/bash
# Builds the pause-nudge helper. Separate bundle; needs no privacy permissions.
set -e
cd "$(dirname "$0")"
APP="$HOME/Applications/Screen Audit Nudge.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -o "$APP/Contents/MacOS/ScreenAuditNudge" nudge.swift -framework AppKit -framework CoreAudio
cp Info.plist "$APP/Contents/Info.plist"
cp "../../assets/NudgeIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier io.github.screenaudit.nudge -r="designated => identifier \"io.github.screenaudit.nudge\"" "$APP"
