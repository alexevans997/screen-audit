#!/bin/sh
# Screen Audit watchdog (every 60s via launchd): if the app is not running, start it.
/usr/bin/pgrep -x ScreenAudit >/dev/null || /bin/launchctl kickstart "gui/$(id -u)/io.github.screenaudit"
exit 0
