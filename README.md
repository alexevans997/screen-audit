<p align="center"><img src="assets/AppIcon.png" width="160" alt="Screen Audit icon"></p>

# Screen Audit

A small, local-only macOS app that keeps an honest record of how you spend your work time.
While you are actively using your Mac during the hours you choose, it saves a low-res screenshot
every few seconds and logs which app and window were in front. Later you can review the day,
build time audits, or write SOPs from what you actually did.

Nothing is uploaded. There is no account, no server, and no analytics.

## What it does

- **Screen Audit** (main app, menu bar + small floating panel)
  - Saves a JPEG of each display every `interval_sec` (default 5s), only while you are active
    (keyboard/mouse input within `active_within_sec`) and inside your schedule.
  - Skips frames that look identical to the last one, to save space.
  - Logs every capture, app switch, idle start/end, pause/resume and lock to a daily `activity.csv`.
  - Pause/resume any time from the menu bar or the floating panel.
  - Optional voice notes: the **Mic** button records an `.m4a` only while you have it switched on.
- **Screen Audit Camera** (optional helper, off by default)
  - If you turn on `webcam_enabled`, it takes a couple of small webcam photos every
    `webcam_interval_sec` (default 10 min), only while the main app is actively recording.
    Useful for a focus/mood log. The camera is never opened at any other time.
- **Screen Audit Nudge** (helper)
  - If you leave capture paused while working, it asks once whether to resume, with a snooze.
  - Auto-resumes after wake, unlock or login if capture was paused inside your hours.
  - Logs when you appear to be in a Zoom, FaceTime, Teams, Google Meet or Slack huddle call,
    using only permission-free signals (front app, running processes, whether the mic is in use).

## Privacy

Everything stays on your Mac, in `~/ScreenAudit`:

```
~/ScreenAudit/
  config.json            your settings (re-read every 30s, no rebuild needed)
  2026-01-31/
    activity.csv         timestamp, event, app, bundle id, window title, idle seconds, files
    screens/             screenshots (JPEG)
    webcam/              webcam photos, only if enabled
    audio/               voice notes, only when you turned the Mic on
```

The apps make no network requests. Screenshots can contain anything that was on screen
(messages, passwords you typed in plain text fields, client data), so treat the folder as
sensitive: exclude it from cloud sync if you need to, and delete old days when you are done.
Times are recorded in your Mac's local time zone.

## Requirements

- macOS 14 (Sonoma) or later, Apple silicon or Intel
- Xcode Command Line Tools for `swiftc`: `xcode-select --install`

## Install

```bash
git clone https://github.com/alexevans997/screen-audit.git
cd screen-audit
./install.sh
```

The installer:

1. Builds three apps into `~/Applications` (Screen Audit, Screen Audit Camera, Screen Audit Nudge)
   and signs them ad hoc on your machine.
2. Copies `src/config.json` to `~/ScreenAudit/config.json` (only if you don't already have one).
3. Installs four LaunchAgents in `~/Library/LaunchAgents` so the apps start at login and the
   main app restarts if it quits unexpectedly (a 60s watchdog).

On first launch, Screen Audit shows a one-time prompt asking if you'd like to leave a Google review
for the author's agency. Pick either button and it never appears again. It opens a link only if you
click **Leave a review**.

## Permissions it asks for

| Permission | Which app | Why |
|---|---|---|
| Screen Recording | Screen Audit | To take the screenshots. Required. |
| Microphone | Screen Audit | Only when you press the Mic button for a voice note. |
| Camera | Screen Audit Camera | Only if `webcam_enabled` is true. |
| Accessibility (optional) | Screen Audit | Lets it read window titles for apps that hide them. |

Grant them in **System Settings > Privacy & Security**. The build scripts sign each app with a
fixed identity, so permissions you grant survive rebuilds and updates.

If macOS keeps asking for Screen Recording even though the toggle is on (common if you installed an
older build), reset it once and grant it again:

```bash
tccutil reset ScreenCapture io.github.screenaudit
```

Then reopen Screen Audit, click **Open System Settings**, and switch it on.

## Configure

Edit `~/ScreenAudit/config.json`. Key settings:

| Key | Default | Meaning |
|---|---|---|
| `interval_sec` | 5 | Seconds between screenshots |
| `active_within_sec` | 30 | Only capture if you used the keyboard/mouse this recently |
| `start` / `end` | `09:00` / `18:00` | Daily capture hours (local time) |
| `days` | `[2,3,4,5,6]` | Days to capture, 1 = Sunday ... 7 = Saturday |
| `window_start` / `window_end` | 2000-01-01 / 2099-12-31 | Optional date range, e.g. for a one-week audit |
| `max_width`, `jpeg_quality` | 1280, 0.5 | Screenshot size and quality |
| `skip_unchanged` | true | Don't save a frame identical to the previous one |
| `show_panel` | true | Show the floating control panel |
| `webcam_enabled` | false | Turn on the optional webcam photos |
| `webcam_allow_external` | false | Allow a USB webcam if there is no built-in camera |
| `nudge_work_apps` | `[]` | Bundle ids or app names that trigger a "resume?" prompt while paused, e.g. `["com.microsoft.VSCode", "Xcode"]` |

Create an empty file `~/ScreenAudit/.force_on` to ignore the schedule while testing.

## iPhone / Continuity Camera note

macOS can hand a nearby iPhone to apps as a camera (Continuity Camera), especially when a
MacBook's lid is closed. A generic "default camera" request can then wake your iPhone with a
green camera indicator. Screen Audit Camera avoids this: it only uses the Mac's **built-in**
camera, and if none is available (for example the lid is closed) it skips the photo and logs
`webcam_skipped`. Set `webcam_allow_external` to true to allow a wired USB webcam instead.
iPhone cameras are never used.

## Uninstall

```bash
./uninstall.sh                # removes the apps and LaunchAgents, keeps ~/ScreenAudit
./uninstall.sh --delete-data  # also deletes all captures
```

## Rebuilding the icon

The icon is original artwork drawn in code. To regenerate it:

```bash
pip install cairosvg pillow
python3 tools/make_icon.py
```

## License

MIT. See [LICENSE](LICENSE).
