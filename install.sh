#!/bin/bash
# Screen Audit installer. Run from the repo folder:  ./install.sh
# Needs the Xcode Command Line Tools (xcode-select --install) for swiftc.
set -e
cd "$(dirname "$0")/src"
command -v swiftc >/dev/null || { echo "swiftc not found. Run: xcode-select --install"; exit 1; }
SUP="$HOME/Library/Application Support/ScreenAudit"; LA="$HOME/Library/LaunchAgents"; U="gui/$(id -u)"
mkdir -p "$HOME/ScreenAudit" "$SUP" "$LA" "$HOME/Applications"
[ -f "$HOME/ScreenAudit/config.json" ] || cp config.json "$HOME/ScreenAudit/config.json"
cp launch.sh gate.sh "$SUP/"; chmod +x "$SUP/launch.sh" "$SUP/gate.sh"
./build.sh; ./camera/build.sh; ./nudge/build.sh
for p in io.github.screenaudit.plist io.github.screenaudit.gate.plist camera/io.github.screenaudit.camera.plist nudge/io.github.screenaudit.nudge.plist; do
  f="$LA/$(basename "$p")"; sed "s#__HOME__#$HOME#g" "$p" > "$f"
  launchctl bootout "$U/$(basename "$p" .plist)" 2>/dev/null || true
  launchctl bootstrap "$U" "$f"
done
sleep 3
launchctl list | grep screenaudit || true
pgrep -lx ScreenAudit || true; pgrep -lx ScreenAuditCamera || true; pgrep -lx ScreenAuditNudge || true
echo "Installed. Grant Screen Recording when macOS asks (System Settings > Privacy & Security > Screen Recording)."
