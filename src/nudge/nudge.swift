import AppKit
import CoreAudio

// Screen Audit Nudge: tiny companion helper. When Screen Audit is PAUSED during capture
// hours/window, the screen is unlocked, and the user has been continuously active for
// nudge_active_sec (30s), it shows an always-on-top dialog: "Screen Audit is paused.
// Resume recording?" Resume writes "resume" to ~/ScreenAudit/.cmd. "Keep paused" snoozes
// for nudge_snooze_sec (15 min) of continued pause, then needs 30s of activity again.
// Snooze resets when recording resumes. Separate bundle: no rebuild of the main app or
// camera helper, and it needs no privacy permissions. Run with --status to print detection.
// Work-app trigger: while paused (in hours/window, unlocked), switching the frontmost app to one
// in nudge_work_apps (exact bundle id or app name) prompts immediately, at most once per
// nudge_work_app_min_gap_sec (5 min), even during a Keep-paused snooze.
// (Browser-tab titles are not readable without Screen Recording, so web apps in a browser are not matched.)
// Meeting context: logs meeting_context (start/change, then every 5 min) and meeting_context_end
// for Zoom calls, FaceTime, Teams, Google Meet and Slack huddles, using only permission-free
// signals: frontmost app, running processes, whether any app is using the mic (CoreAudio),
// and the window title in the main app's latest activity.csv row (only present while recording).
// Auto-resume: on system wake, screen unlock, and right after login (helper start within 10 min
// of boot), if Screen Audit is paused and inside hours/window, writes "resume" to .cmd (no
// dialog) and logs auto_resume_wake. (The main app itself also starts unpaused on launch and
// clears a pause at the start of each new day.)

let TZ = TimeZone.current // all times are in the Mac's local time zone
let baseDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("ScreenAudit")
let configURL = baseDir.appendingPathComponent("config.json")
func fmt(_ f: String) -> DateFormatter { let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.timeZone = TZ; d.dateFormat = f; return d }
let dayFmt = fmt("yyyy-MM-dd")
let isoFmt = fmt("yyyy-MM-dd'T'HH:mm:ssXXX")

struct Cfg { var enabled = true; var activeSec: Double = 30; var snooze: Double = 900; var startHM = 900; var endHM = 1800
  var days: Set<Int> = [2,3,4,5,6]; var wStart = "2000-01-01"; var wEnd = "2099-12-31"
  var workApps: [String] = [] // set nudge_work_apps in config.json, e.g. ["com.microsoft.VSCode", "Xcode"]
  var workGap: Double = 300 }
func hm(_ s: String) -> Int? { let p = s.split(separator: ":"); guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]) else { return nil }; return h * 100 + m }
func loadCfg() -> Cfg {
  var c = Cfg()
  if let d = try? Data(contentsOf: configURL), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
    if let v = j["nudge_enabled"] as? Bool { c.enabled = v }
    if let v = j["nudge_active_sec"] as? Double { c.activeSec = max(5, v) }
    if let v = j["nudge_snooze_sec"] as? Double { c.snooze = max(60, v) }
    if let v = j["nudge_work_apps"] as? [String] { c.workApps = v }
    if let v = j["nudge_work_app_min_gap_sec"] as? Double { c.workGap = max(60, v) }
    if let v = j["start"] as? String, let x = hm(v) { c.startHM = x }
    if let v = j["end"] as? String, let x = hm(v) { c.endHM = x }
    if let v = j["days"] as? [Int] { c.days = Set(v) }
    if let v = j["window_start"] as? String { c.wStart = v }
    if let v = j["window_end"] as? String { c.wEnd = v }
  }
  return c
}
func inSchedule(_ c: Cfg, _ d: Date) -> Bool {
  let day = dayFmt.string(from: d)
  guard day >= c.wStart && day <= c.wEnd else { return false }
  var cal = Calendar(identifier: .gregorian); cal.timeZone = TZ
  guard c.days.contains(cal.component(.weekday, from: d)) else { return false }
  let m = cal.component(.hour, from: d) * 100 + cal.component(.minute, from: d)
  return m >= c.startHM && m < c.endHM
}
func idleSeconds() -> Double { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) }
func screenLocked() -> Bool {
  guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
  if let l = d["CGSSessionScreenIsLocked"] as? Bool, l { return true }
  if let l = d["CGSSessionScreenIsLocked"] as? Int, l != 0 { return true }
  if let o = d["kCGSSessionOnConsoleKey"] as? Bool, !o { return true }
  return false
}
func csvField(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"").replacingOccurrences(of: "\n", with: " ") + "\"" }
func logEvent(_ event: String, app: String = "", bundle: String = "", title: String = "") {
  let now = Date(); let dir = baseDir.appendingPathComponent(dayFmt.string(from: now))
  try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let url = dir.appendingPathComponent("activity.csv")
  if !FileManager.default.fileExists(atPath: url.path) { try? "timestamp,event,app,bundle_id,window_title,idle_seconds,files\n".write(to: url, atomically: true, encoding: .utf8) }
  let line = [isoFmt.string(from: now), event, app, bundle, title, String(format: "%.0f", idleSeconds()), ""].map(csvField).joined(separator: ",") + "\n"
  let fd = open(url.path, O_WRONLY | O_APPEND); if fd >= 0 { line.withCString { _ = write(fd, $0, strlen($0)) }; close(fd) }
}

// Paused = main app running and, in today's activity.csv, the latest pause/resume-type event is a pause.
// (The main app auto-resumes on a new day and starts unpaused on launch.)
func mainAppPaused() -> Bool {
  guard !NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.screenaudit").isEmpty else { return false }
  let url = baseDir.appendingPathComponent(dayFmt.string(from: Date())).appendingPathComponent("activity.csv")
  guard let h = try? FileHandle(forReadingFrom: url) else { return false }
  defer { try? h.close() }
  let size = h.seekToEndOfFile(); h.seek(toFileOffset: size > 65536 ? size - 65536 : 0)
  guard let s = String(data: h.readDataToEndOfFile(), encoding: .utf8) else { return false }
  let on: Set<String> = ["pause", "state_paused"]
  let off: Set<String> = ["resume", "auto_resume_new_day", "app_launch", "app_quit", "state_recording", "state_off_hours", "state_locked",
                          "capture", "capture_unchanged"]
  for line in s.split(separator: "\n").reversed() {
    let p = line.split(separator: ",", maxSplits: 2).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
    guard p.count >= 2 else { continue }
    if on.contains(p[1]) { return true }
    if off.contains(p[1]) { return false }
  }
  return false
}

func isWorkApp(_ c: Cfg, _ a: NSRunningApplication?) -> Bool {
  guard let a = a else { return false }
  let b = (a.bundleIdentifier ?? "").lowercased(), n = (a.localizedName ?? "").lowercased()
  return c.workApps.contains { let w = $0.lowercased(); return !w.isEmpty && (w == b || w == n) }
}

// Any process using the default input device (no mic permission needed to ask this).
func micInUseSomewhere() -> Bool {
  var dev = AudioObjectID(0); var sz = UInt32(MemoryLayout<AudioObjectID>.size)
  var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
  guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &sz, &dev) == noErr, dev != 0 else { return false }
  var running = UInt32(0); sz = UInt32(MemoryLayout<UInt32>.size)
  a.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
  guard AudioObjectGetPropertyData(dev, &a, 0, nil, &sz, &running) == noErr else { return false }
  return running != 0
}
func processRunning(_ name: String) -> Bool {
  let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep"); p.arguments = ["-x", name]
  p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
  do { try p.run(); p.waitUntilExit(); return p.terminationStatus == 0 } catch { return false }
}
// Main app state from today's activity.csv: is Screen Audit's own mic on, and the latest
// window title it logged in the last 20s (only while recording).
func mainAppMicAndTitle() -> (micOn: Bool, title: String) {
  let url = baseDir.appendingPathComponent(dayFmt.string(from: Date())).appendingPathComponent("activity.csv")
  guard let h = try? FileHandle(forReadingFrom: url) else { return (false, "") }
  defer { try? h.close() }
  let size = h.seekToEndOfFile(); h.seek(toFileOffset: size > 65536 ? size - 65536 : 0)
  guard let s = String(data: h.readDataToEndOfFile(), encoding: .utf8) else { return (false, "") }
  var mic: Bool? = nil; var title: String? = nil
  for line in s.split(separator: "\n").reversed() {
    let p = line.components(separatedBy: "\",\"").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
    guard p.count >= 5 else { continue }
    if mic == nil { if p[1] == "mic_on" { mic = true } else if p[1] == "mic_off" || p[1] == "app_launch" { mic = false } }
    if title == nil, ["capture", "capture_unchanged", "app_switch"].contains(p[1]) {
      if let t = isoFmt.date(from: p[0]), Date().timeIntervalSince(t) <= 20 { title = p[4] } else { title = "" }
    }
    if mic != nil && title != nil { break }
  }
  return (mic ?? false, title ?? "")
}
func meetingContext() -> String {
  let front = NSWorkspace.shared.frontmostApplication
  let fb = front?.bundleIdentifier ?? ""
  let st = mainAppMicAndTitle(); let t = st.title.lowercased()
  let otherMic = micInUseSomewhere() && !st.micOn
  func running(_ b: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: b).isEmpty }
  var hits: [String] = []
  if processRunning("CptHost") || (fb == "us.zoom.xos" && otherMic) { hits.append("zoom_call") }
  if fb == "com.apple.FaceTime" || (running("com.apple.FaceTime") && otherMic) { hits.append("facetime") }
  let teams = ["com.microsoft.teams2", "com.microsoft.teams"]
  if teams.contains(fb) || (teams.contains(where: running) && otherMic) { hits.append("teams") }
  if t.contains("meet.google.com") || t.contains("google meet") || t.hasPrefix("meet - ") || t.contains(" meet - ") { hits.append("google_meet") }
  if t.contains("huddle") || (fb == "com.tinyspeck.slackmacgap" && otherMic) { hits.append("slack_huddle") }
  return hits.joined(separator: "+")
}

final class App: NSObject, NSApplicationDelegate {
  var activeSince: Date? = nil
  var snoozeUntil: Date? = nil
  var showing = false
  var lastPrompt: Date = .distantPast
  var meeting = ""; var meetingLogged: Date = .distantPast
  func applicationDidFinishLaunching(_ n: Notification) {
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.check() }
    Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.checkMeeting() }
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.autoResume("wake") }
    }
    DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.autoResume("unlock") }
    }
    if ProcessInfo.processInfo.systemUptime < 600 {
      // Just booted/logged in: give the main app time to launch, then make sure it's recording.
      for d in [20.0, 60.0, 120.0] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in self?.autoResume("login") } }
    }
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
      self?.workAppSwitch(n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
    }
  }
  func autoResume(_ why: String) {
    let c = loadCfg()
    guard mainAppPaused(), inSchedule(c, Date()), !screenLocked() || why == "wake" else { return }
    try? "resume".write(to: baseDir.appendingPathComponent(".cmd"), atomically: true, encoding: .utf8)
    snoozeUntil = nil
    logEvent("auto_resume_wake", title: "reason=" + why)
  }
  func workAppSwitch(_ a: NSRunningApplication?) {
    guard !showing else { return }
    let c = loadCfg()
    guard c.enabled, isWorkApp(c, a), mainAppPaused(), inSchedule(c, Date()), !screenLocked() else { return }
    guard Date().timeIntervalSince(lastPrompt) >= c.workGap else { return }
    prompt(c, reason: "work app: " + (a?.localizedName ?? ""))
  }
  func checkMeeting() {
    let m = meetingContext(); let now = Date()
    let front = NSWorkspace.shared.frontmostApplication
    if m != meeting {
      if m.isEmpty { logEvent("meeting_context_end", title: meeting) }
      else { logEvent("meeting_context", app: front?.localizedName ?? "", bundle: front?.bundleIdentifier ?? "", title: m) }
      meeting = m; meetingLogged = now
    } else if !m.isEmpty && now.timeIntervalSince(meetingLogged) >= 300 {
      logEvent("meeting_context", app: front?.localizedName ?? "", bundle: front?.bundleIdentifier ?? "", title: m + " (ongoing)")
      meetingLogged = now
    }
  }
  func check() {
    guard !showing else { return }
    let c = loadCfg(); let now = Date()
    let paused = mainAppPaused()
    if !paused { if snoozeUntil != nil { snoozeUntil = nil }; activeSince = nil; return } // reset when recording resumes
    guard c.enabled, inSchedule(c, now), !screenLocked() else { activeSince = nil; return }
    // continuous activity: input at least every 10s
    if idleSeconds() < 10 { if activeSince == nil { activeSince = now.addingTimeInterval(-idleSeconds()) } } else { activeSince = nil; return }
    if let s = snoozeUntil, now < s { return }
    guard let a = activeSince, now.timeIntervalSince(a) >= c.activeSec else { return }
    prompt(c, reason: "active \(Int(Date().timeIntervalSince(a)))s")
  }
  func prompt(_ c: Cfg, reason: String) {
    showing = true; lastPrompt = Date()
    logEvent("nudge_prompt", title: "paused, " + reason)
    let a = NSAlert()
    a.messageText = "Screen Audit is paused. Resume recording?"
    a.informativeText = "You've been working while Screen Audit is paused."
    a.alertStyle = .warning
    a.addButton(withTitle: "Resume")
    a.addButton(withTitle: "Keep paused")
    a.layout()
    a.window.level = .screenSaver
    a.window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    a.window.styleMask.remove(.closable)
    NSApp.activate(ignoringOtherApps: true)
    a.window.center(); a.window.makeKeyAndOrderFront(nil)
    // If the user resumes from the panel/menu while the dialog is up, close it.
    var closedBecauseResumed = false
    let t = Timer(timeInterval: 2, repeats: true) { _ in if !mainAppPaused() { closedBecauseResumed = true; NSApp.abortModal() } }
    RunLoop.main.add(t, forMode: .modalPanel)
    let r = a.runModal()
    t.invalidate()
    if closedBecauseResumed {
      logEvent("nudge_closed", title: "resumed elsewhere")
    } else if r == .alertFirstButtonReturn {
      try? "resume".write(to: baseDir.appendingPathComponent(".cmd"), atomically: true, encoding: .utf8)
      logEvent("nudge_resume")
    } else {
      snoozeUntil = Date().addingTimeInterval(c.snooze)
      logEvent("nudge_keep_paused", title: "ask again in \(Int(c.snooze / 60)) min")
    }
    activeSince = nil
    showing = false
  }
}

if CommandLine.arguments.contains("--status") {
  let c = loadCfg()
  let f = NSWorkspace.shared.frontmostApplication
  print("front=\(f?.bundleIdentifier ?? "") work_app=\(isWorkApp(c, f)) mic_in_use=\(micInUseSomewhere()) meeting=\(meetingContext())")
  print("paused=\(mainAppPaused()) in_schedule=\(inSchedule(c, Date())) locked=\(screenLocked()) idle=\(Int(idleSeconds()))s")
  exit(0)
}
let app = NSApplication.shared
let del = App(); app.delegate = del
app.setActivationPolicy(.accessory)
app.run()
