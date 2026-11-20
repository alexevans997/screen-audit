#!/bin/bash
# Removes Screen Audit's apps and background agents. Your captures in ~/ScreenAudit are kept
# unless you pass --delete-data.
U="gui/$(id -u)"; LA="$HOME/Library/LaunchAgents"
for l in io.github.screenaudit.gate io.github.screenaudit.camera io.github.screenaudit.nudge io.github.screenaudit; do
  launchctl bootout "$U/$l" 2>/dev/null || true
  rm -f "$LA/$l.plist"
done
for p in ScreenAudit ScreenAuditCamera ScreenAuditNudge; do pkill -x "$p" 2>/dev/null || true; done
rm -rf "$HOME/Applications/Screen Audit.app" "$HOME/Applications/Screen Audit Camera.app" "$HOME/Applications/Screen Audit Nudge.app" \
       "$HOME/Library/Application Support/ScreenAudit"
tccutil reset ScreenCapture io.github.screenaudit 2>/dev/null || true
tccutil reset Camera io.github.screenaudit.camera 2>/dev/null || true
tccutil reset Microphone io.github.screenaudit 2>/dev/null || true
if [ "$1" = "--delete-data" ]; then rm -rf "$HOME/ScreenAudit"; echo "Deleted ~/ScreenAudit."; else echo "Kept your data in ~/ScreenAudit."; fi
echo "Screen Audit removed."
