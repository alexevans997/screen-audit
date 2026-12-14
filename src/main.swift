import AppKit
import AVFoundation
import ScreenCaptureKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Screen Audit: low-impact work capture for daily SOP / time audits.
// Schedule (hours, days, date window) comes from ~/ScreenAudit/config.json, local time, only while the user is active.

let TZ = TimeZone.current // all times are in the Mac's local time zone
let baseDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("ScreenAudit")
let forceFlag = baseDir.appendingPathComponent(".force_on") // hidden test override: ignore schedule
let configURL = baseDir.appendingPathComponent("config.json")

// All tunables live in ~/ScreenAudit/config.json (re-read every 30s), so changes never need a rebuild.
struct Config {
    var intervalSec: Double = 5          // capture cadence
    var activeWithinSec: Double = 5      // only capture if HID input within this many seconds
    var startHM = 900                    // 9:00 AM local time
    var endHM = 1800                     // 6:00 PM local time
    var days: Set<Int> = [2, 3, 4, 5, 6] // 1=Sun ... 7=Sat (default Mon-Fri)
    var windowStart = "2000-01-01"       // inclusive, local date
    var windowEnd = "2099-12-31"         // inclusive, local date
    var maxWidth = 1280
    var jpegQuality: Double = 0.5
    var skipUnchanged = true             // don't save a new JPG if the screen looks identical
    var showPanel = true                 // floating bottom-right control panel
}
var config = Config()
var configMTime: Date? = nil

func hm(_ s: String) -> Int? { let p = s.split(separator: ":"); guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]) else { return nil }; return h * 100 + m }

func loadConfig() {
    let attrs = try? FileManager.default.attributesOfItem(atPath: configURL.path)
    let mt = attrs?[.modificationDate] as? Date
    if mt == configMTime { return }
    configMTime = mt
    var c = Config()
    if let d = try? Data(contentsOf: configURL), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
        if let v = j["interval_sec"] as? Double { c.intervalSec = max(1, v) }
        if let v = j["active_within_sec"] as? Double { c.activeWithinSec = max(1, v) }
        if let v = j["start"] as? String, let x = hm(v) { c.startHM = x }
        if let v = j["end"] as? String, let x = hm(v) { c.endHM = x }
        if let v = j["days"] as? [Int] { c.days = Set(v) }
        if let v = j["window_start"] as? String { c.windowStart = v }
        if let v = j["window_end"] as? String { c.windowEnd = v }
        if let v = j["max_width"] as? Int { c.maxWidth = v }
        if let v = j["jpeg_quality"] as? Double { c.jpegQuality = v }
        if let v = j["skip_unchanged"] as? Bool { c.skipUnchanged = v }
        if let v = j["show_panel"] as? Bool { c.showPanel = v }
    }
    config = c
}

func localCalendar() -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TZ; return c }
func fmt(_ f: String) -> DateFormatter { let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.timeZone = TZ; d.dateFormat = f; return d }
let dayFmt = fmt("yyyy-MM-dd")
let fileFmt = fmt("yyyy-MM-dd_HH-mm-ss")
let isoFmt = fmt("yyyy-MM-dd'T'HH:mm:ssXXX")

// Human-readable schedule for the menu, built from config.json.
func scheduleLabel() -> String {
    func t(_ x: Int) -> String { String(format: "%d:%02d", x / 100, x % 100) }
    let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    let d = config.days.sorted()
    let days = d == [1, 2, 3, 4, 5, 6, 7] ? "daily" : (d == [2, 3, 4, 5, 6] ? "Mon-Fri" : d.compactMap { (1...7).contains($0) ? names[$0 - 1] : nil }.joined(separator: ","))
    return "Schedule: \(days) \(t(config.startHM))-\(t(config.endHM)), only while active"
}

func dayDir(_ d: Date = Date()) -> URL { baseDir.appendingPathComponent(dayFmt.string(from: d)) }
func ensure(_ u: URL) { try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }

func inSchedule(_ d: Date = Date()) -> Bool {
    if FileManager.default.fileExists(atPath: forceFlag.path) { return true }
    let day = dayFmt.string(from: d)
    guard day >= config.windowStart && day <= config.windowEnd else { return false }
    let c = localCalendar()
    guard config.days.contains(c.component(.weekday, from: d)) else { return false }
    let m = c.component(.hour, from: d) * 100 + c.component(.minute, from: d)
    return m >= config.startHM && m < config.endHM
}

// Tiny 16x16 grayscale fingerprint to skip saving identical frames.
func fingerprint(_ img: CGImage) -> [UInt8]? {
    var px = [UInt8](repeating: 0, count: 256)
    guard let ctx = CGContext(data: &px, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
    ctx.interpolationQuality = .low
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: 16, height: 16))
    return px
}
func sameFrame(_ a: [UInt8]?, _ b: [UInt8]?) -> Bool {
    guard let a = a, let b = b, a.count == b.count else { return false }
    var diff = 0
    for i in 0..<a.count { diff += abs(Int(a[i]) - Int(b[i])) }
    return Double(diff) / Double(a.count) < 1.0
}

func idleSeconds() -> Double {
    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
}

func screenLocked() -> Bool {
    guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    if let l = d["CGSSessionScreenIsLocked"] as? Bool, l { return true }
    if let l = d["CGSSessionScreenIsLocked"] as? Int, l != 0 { return true }
    return false
}

func csvField(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"").replacingOccurrences(of: "\n", with: " ") + "\"" }

func logEvent(_ event: String, app: String = "", bundle: String = "", title: String = "", idle: Double = -1, files: String = "") {
    let now = Date()
    let dir = dayDir(now); ensure(dir)
    let url = dir.appendingPathComponent("activity.csv")
    if !FileManager.default.fileExists(atPath: url.path) {
        try? "timestamp,event,app,bundle_id,window_title,idle_seconds,files\n".write(to: url, atomically: true, encoding: .utf8)
    }
    let line = [isoFmt.string(from: now), event, app, bundle, title, idle >= 0 ? String(format: "%.0f", idle) : "", files].map(csvField).joined(separator: ",") + "\n"
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
}

func frontmost() -> (app: String, bundle: String, title: String) {
    guard let a = NSWorkspace.shared.frontmostApplication else { return ("", "", "") }
    let pid = a.processIdentifier
    var title = ""
    if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? Int32) == pid, (w[kCGWindowLayer as String] as? Int) == 0 else { continue }
            if let n = w[kCGWindowName as String] as? String, !n.isEmpty { title = n; break }
        }
    }
    if title.isEmpty && AXIsProcessTrusted() {
        let ax = AXUIElementCreateApplication(pid)
        var win: CFTypeRef?
        if AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &win) == .success, let w = win {
            var t: CFTypeRef?
            if AXUIElementCopyAttributeValue(w as! AXUIElement, kAXTitleAttribute as CFString, &t) == .success, let s = t as? String { title = s }
        }
    }
    return (a.localizedName ?? "", a.bundleIdentifier ?? "", title)
}

func writeJPEG(_ img: CGImage, to url: URL) -> Bool {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: config.jpegQuality] as CFDictionary)
    return CGImageDestinationFinalize(dest)
}


// Floating always-on-top control panel (bottom-right of main screen).
final class DragView: NSVisualEffectView {
    override var mouseDownCanMoveWindow: Bool { true }
}
final class ControlPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class AppDelegate: NSObject, NSApplicationDelegate, AVAudioRecorderDelegate {
    var statusItem: NSStatusItem!
    var timer: Timer?
    var paused = false
    var pausedDay = ""
    var recorder: AVAudioRecorder?
    var screensAsleep = false
    var wasIdle = false
    var lastState = ""
    var capturesToday = 0
    var countDay = ""
    var capturing = false
    var idleSince: Date? = nil
    var currentInterval: Double = 0
    var lastPrint: [Int: [UInt8]] = [:]
    var lastFile: [Int: String] = [:]
    var panel: ControlPanel?
    let dot = NSView()
    let panelLabel = NSTextField(labelWithString: "")
    let pauseBtn = NSButton()
    let micBtn = NSButton()
    let panelItem = NSMenuItem(title: "Hide floating panel", action: #selector(togglePanelVisible), keyEquivalent: "")
    var panelHiddenByUser = false
    let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let countLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let schedLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let pauseItem = NSMenuItem(title: "Pause capture", action: #selector(togglePause), keyEquivalent: "p")
    let micItem = NSMenuItem(title: "Mic on", action: #selector(toggleMic), keyEquivalent: "m")

    func applicationDidFinishLaunching(_ n: Notification) {
        ensure(baseDir)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        statusLine.isEnabled = false; countLine.isEnabled = false
        menu.addItem(statusLine); menu.addItem(countLine); menu.addItem(.separator())
        pauseItem.target = self; micItem.target = self
        menu.addItem(pauseItem); menu.addItem(micItem); menu.addItem(.separator())
        let open = NSMenuItem(title: "Open today's folder", action: #selector(openToday), keyEquivalent: "o"); open.target = self
        menu.addItem(open)
        panelItem.target = self
        menu.addItem(panelItem)
        schedLine.isEnabled = false
        menu.addItem(schedLine); menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Screen Audit", action: #selector(quit), keyEquivalent: "q"); quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.screensAsleep = true }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.screensAsleep = false }
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.screensAsleep = true }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.screensAsleep = false }
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.appSwitched() }

        loadConfig()
        logEvent("app_launch", files: "interval=\(config.intervalSec)s active_within=\(config.activeWithinSec)s hours=\(config.startHM)-\(config.endHM) window=\(config.windowStart)..\(config.windowEnd)")
        // Ask for Screen Recording up front so macOS shows its own prompt.
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        buildPanel()
        scheduleCaptureTimer()
        // 1s idle watcher: cheap HID idle read, logs idle_start / idle_end transitions.
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.idleWatch() }
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.refreshUI() }
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            loadConfig(); if self?.currentInterval != config.intervalSec { self?.scheduleCaptureTimer() }
            self?.applyPanelVisibility()
        }
        tick()
        // Wait so the prompt doesn't compete with the installer and the Screen Recording request.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.maybeShowReviewPrompt() }
    }

    // One-time thank-you prompt. Shown non-modally so the capture timers keep running while it is open.
    var reviewAlert: NSAlert?
    let reviewDoneKey = "reviewPromptDone"
    let reviewURL = URL(string: "https://g.page/r/CbU58cy9ZVioEAE/review")!

    func maybeShowReviewPrompt() {
        guard reviewAlert == nil, !UserDefaults.standard.bool(forKey: reviewDoneKey) else { return }
        let a = NSAlert()
        a.messageText = "Hey, Alex here 👋"
        a.informativeText = "I built Screen Audit to keep myself honest about how I spend my time, and I'm giving it away for free. If it helps you too, a quick Google review for my agency, Raging Agency, would honestly make my day. Every review counts :)"
        let review = a.addButton(withTitle: "Leave a review")
        let later = a.addButton(withTitle: "Maybe later")
        later.keyEquivalent = "\u{1b}"
        review.tag = 1
        for b in [review, later] { b.target = self; b.action = #selector(reviewPromptChoice(_:)) }
        a.window.styleMask.remove(.closable)
        a.layout() // runModal() normally does this; without it the text is clipped and hidden controls show
        NSApp.activate(ignoringOtherApps: true)
        a.window.center(); a.window.makeKeyAndOrderFront(nil)
        reviewAlert = a
        logEvent("review_prompt_shown")
    }

    @objc func reviewPromptChoice(_ sender: NSButton) {
        UserDefaults.standard.set(true, forKey: reviewDoneKey)
        reviewAlert?.window.orderOut(nil)
        reviewAlert = nil
        if sender.tag == 1 {
            NSWorkspace.shared.open(reviewURL)
            logEvent("review_prompt_review")
        } else {
            logEvent("review_prompt_later")
        }
    }

    func scheduleCaptureTimer() {
        timer?.invalidate()
        currentInterval = config.intervalSec
        timer = Timer.scheduledTimer(withTimeInterval: config.intervalSec, repeats: true) { [weak self] _ in self?.tick() }
        timer?.tolerance = min(1, config.intervalSec * 0.2)
    }

    func checkCmd() {
        let u = baseDir.appendingPathComponent(".cmd")
        guard let c = try? String(contentsOf: u, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: u)
        switch c.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "pause": if !paused { togglePause() }
        case "resume": if paused { togglePause() }
        case "show_panel": panelHiddenByUser = false; applyPanelVisibility()
        default: break
        }
    }

    func idleWatch() {
        checkCmd()
        let st = currentState()
        guard st == "recording" || st == "idle" else {
            if let s = idleSince { logEvent("idle_end", idle: Date().timeIntervalSince(s), files: "reason=" + st); idleSince = nil }
            return
        }
        let idle = idleSeconds()
        if idle >= config.activeWithinSec {
            if idleSince == nil {
                idleSince = Date().addingTimeInterval(-idle)
                let f = frontmost()
                logEvent("idle_start", app: f.app, bundle: f.bundle, title: f.title, idle: idle)
            }
        } else if let s = idleSince {
            let f = frontmost()
            logEvent("idle_end", app: f.app, bundle: f.bundle, title: f.title, idle: Date().timeIntervalSince(s))
            idleSince = nil
        }
    }

    func makeButton(_ b: NSButton, _ sym: String, _ tip: String, _ action: Selector) {
        b.bezelStyle = .regularSquare
        b.isBordered = false
        b.image = NSImage(systemSymbolName: sym, accessibilityDescription: tip)
        b.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        b.toolTip = tip
        b.target = self
        b.action = action
        b.translatesAutoresizingMaskIntoConstraints = false
    }

    func panelMenu() -> NSMenu {
        let m = NSMenu()
        let o = NSMenuItem(title: "Open today's folder", action: #selector(openToday), keyEquivalent: ""); o.target = self; m.addItem(o)
        let h = NSMenuItem(title: "Hide panel", action: #selector(hidePanel), keyEquivalent: ""); h.target = self; m.addItem(h)
        m.addItem(.separator())
        let q = NSMenuItem(title: "Quit Screen Audit", action: #selector(quit), keyEquivalent: ""); q.target = self; m.addItem(q)
        return m
    }

    @objc func showPanelMenu(_ sender: NSButton) {
        panelMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    func buildPanel() {
        let w: CGFloat = 200, h: CGFloat = 44
        let p = ControlPanel(contentRect: NSRect(x: 0, y: 0, width: w, height: h), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        let v = DragView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = 12
        v.layer?.masksToBounds = true
        v.menu = panelMenu() // right-click
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 6
        dot.translatesAutoresizingMaskIntoConstraints = false
        panelLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        panelLabel.lineBreakMode = .byTruncatingTail
        panelLabel.translatesAutoresizingMaskIntoConstraints = false
        makeButton(pauseBtn, "pause.fill", "Pause / resume capture", #selector(togglePause))
        makeButton(micBtn, "mic.slash", "Mic on / off", #selector(toggleMic))
        let more = NSButton()
        makeButton(more, "ellipsis.circle", "More", #selector(showPanelMenu(_:)))
        for x in [dot, panelLabel, pauseBtn, micBtn, more] as [NSView] { v.addSubview(x) }
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12),
            dot.centerYAnchor.constraint(equalTo: v.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 12), dot.heightAnchor.constraint(equalToConstant: 12),
            panelLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            panelLabel.centerYAnchor.constraint(equalTo: v.centerYAnchor),
            panelLabel.trailingAnchor.constraint(lessThanOrEqualTo: pauseBtn.leadingAnchor, constant: -6),
            more.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -8),
            micBtn.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -6),
            pauseBtn.trailingAnchor.constraint(equalTo: micBtn.leadingAnchor, constant: -6),
            more.centerYAnchor.constraint(equalTo: v.centerYAnchor),
            micBtn.centerYAnchor.constraint(equalTo: v.centerYAnchor),
            pauseBtn.centerYAnchor.constraint(equalTo: v.centerYAnchor),
            more.widthAnchor.constraint(equalToConstant: 26), micBtn.widthAnchor.constraint(equalToConstant: 26), pauseBtn.widthAnchor.constraint(equalToConstant: 26),
        ])
        p.contentView = v
        if let saved = UserDefaults.standard.string(forKey: "panelOrigin") {
            p.setFrameOrigin(NSPointFromString(saved))
        } else if let scr = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: scr.maxX - w - 16, y: scr.minY + 16))
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { _ in
            UserDefaults.standard.set(NSStringFromPoint(p.frame.origin), forKey: "panelOrigin")
        }
        panel = p
        applyPanelVisibility()
    }

    func applyPanelVisibility() {
        guard let p = panel else { return }
        let show = config.showPanel && !panelHiddenByUser
        if show && !p.isVisible { p.orderFrontRegardless() }
        if !show && p.isVisible { p.orderOut(nil) }
        panelItem.title = show ? "Hide floating panel" : "Show floating panel"
    }

    @objc func hidePanel() { panelHiddenByUser = true; logEvent("panel_hidden"); applyPanelVisibility() }
    @objc func togglePanelVisible() {
        panelHiddenByUser = (panel?.isVisible ?? false)
        logEvent(panelHiddenByUser ? "panel_hidden" : "panel_shown")
        applyPanelVisibility()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panelHiddenByUser = false; applyPanelVisibility(); return false
    }

    func updatePanel(_ st: String, micOn: Bool) {
        let color: NSColor
        var text: String
        switch st {
        case "recording": color = .systemRed; text = "Recording"
        case "idle": color = .systemRed; text = "Recording"
        case "paused": color = .systemYellow; text = "Paused"
        case "locked": color = .systemGray; text = "Locked"
        default: color = .systemGray; text = "Off hours"
        }
        if micOn { text += " + Mic" }
        dot.layer?.backgroundColor = color.cgColor
        panelLabel.stringValue = text
        panelLabel.textColor = micOn ? .systemRed : .labelColor
        pauseBtn.image = NSImage(systemSymbolName: paused ? "play.fill" : "pause.fill", accessibilityDescription: paused ? "Resume" : "Pause")
        micBtn.image = NSImage(systemSymbolName: micOn ? "mic.fill" : "mic.slash", accessibilityDescription: micOn ? "Mic off" : "Mic on")
        micBtn.contentTintColor = micOn ? .systemRed : nil
    }

    func currentState() -> String {
        if paused { return "paused" }
        if !inSchedule() { return "off_hours" }
        if screensAsleep || screenLocked() { return "locked" }
        if idleSeconds() >= config.activeWithinSec { return "idle" }
        return "recording"
    }

    func refreshUI() {
        let today = dayFmt.string(from: Date())
        if pausedDay != "" && pausedDay != today { paused = false; pausedDay = ""; logEvent("auto_resume_new_day") }
        if countDay != today { countDay = today; capturesToday = 0; lastPrint = [:]; lastFile = [:] }
        let st = currentState()
        let micOn = recorder?.isRecording == true
        let sym: String
        let label: String
        switch st {
        case "recording": sym = "record.circle.fill"; label = "Recording"
        case "paused": sym = "pause.circle"; label = "Paused"
        case "idle": sym = "record.circle"; label = "Recording (waiting for mouse/keyboard)"
        case "locked": sym = "lock.circle"; label = "Screen locked/asleep, not capturing"
        default: sym = "moon.circle"; label = "Outside schedule, not capturing"
        }
        if let b = statusItem.button {
            let img = NSImage(systemSymbolName: sym, accessibilityDescription: label)
            img?.isTemplate = true
            b.image = img
            if micOn {
                b.attributedTitle = NSAttributedString(string: " MIC", attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.boldSystemFont(ofSize: 11)])
            } else { b.title = "" }
            b.imagePosition = .imageLeading
            b.contentTintColor = st == "recording" ? .systemRed : nil
        }
        updatePanel(st, micOn: micOn)
        var s = "Status: " + label
        if !CGPreflightScreenCaptureAccess() { s += " (needs Screen Recording permission)" }
        statusLine.title = s
        countLine.title = "Screenshots today: \(capturesToday)"
        schedLine.title = scheduleLabel()
        pauseItem.title = paused ? "Resume capture" : "Pause capture"
        micItem.title = micOn ? "Mic off (recording now)" : "Mic on"
        micItem.state = micOn ? .on : .off
        let coarse = (st == "idle") ? "recording" : st
        if coarse != lastState {
            if lastState != "" { logEvent("state_" + coarse, idle: idleSeconds()) }
            lastState = coarse
        }
    }

    func appSwitched() {
        guard currentState() == "recording" else { return }
        let f = frontmost()
        logEvent("app_switch", app: f.app, bundle: f.bundle, title: f.title, idle: idleSeconds())
    }

    func tick() {
        refreshUI()
        guard currentState() == "recording", !capturing else { return }
        capturing = true
        let f = frontmost()
        let idle = idleSeconds()
        let now = Date()
        let dir = dayDir(now).appendingPathComponent("screens"); ensure(dir)
        let stamp = fileFmt.string(from: now)
        Task {
            var names: [String] = []
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                var unchanged: [String] = []
                for (i, d) in content.displays.enumerated() {
                    let filter = SCContentFilter(display: d, excludingWindows: [])
                    let cfg = SCStreamConfiguration()
                    let w = min(config.maxWidth, d.width)
                    cfg.width = w
                    cfg.height = max(1, Int(Double(d.height) * Double(w) / Double(max(1, d.width))))
                    cfg.showsCursor = true
                    let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
                    let fp = fingerprint(img)
                    let key = Int(d.displayID)
                    if config.skipUnchanged, let prev = self.lastFile[key], sameFrame(fp, self.lastPrint[key]) {
                        unchanged.append("=" + prev)
                        continue
                    }
                    let name = "\(stamp)_d\(i + 1).jpg"
                    if writeJPEG(img, to: dir.appendingPathComponent(name)) { names.append(name); self.lastPrint[key] = fp; self.lastFile[key] = name }
                }
                let saved = names
                let same = unchanged
                await MainActor.run {
                    if !saved.isEmpty { self.capturesToday += 1 }
                    logEvent(saved.isEmpty ? "capture_unchanged" : "capture", app: f.app, bundle: f.bundle, title: f.title, idle: idle, files: (saved + same).joined(separator: ";"))
                    self.capturing = false
                }
            } catch {
                await MainActor.run {
                    logEvent("capture_failed", app: f.app, bundle: f.bundle, title: f.title, idle: idle, files: "error: \(error.localizedDescription)")
                    self.capturing = false
                }
            }
        }
    }

    @objc func togglePause() {
        paused.toggle()
        pausedDay = paused ? dayFmt.string(from: Date()) : ""
        logEvent(paused ? "pause" : "resume")
        if paused, recorder?.isRecording == true { stopMic() }
        refreshUI()
    }

    @objc func toggleMic() {
        if recorder?.isRecording == true { stopMic(); return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: startMic()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { if ok { self.startMic() } else { self.micDenied() } } }
        default: micDenied()
        }
    }

    func micDenied() {
        logEvent("mic_denied")
        let a = NSAlert(); a.messageText = "Microphone access is off for Screen Audit"
        a.informativeText = "Turn it on in System Settings > Privacy & Security > Microphone."
        a.runModal()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    func startMic() {
        let now = Date()
        let dir = dayDir(now).appendingPathComponent("audio"); ensure(dir)
        let url = dir.appendingPathComponent(fileFmt.string(from: now) + ".m4a")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 22050, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000]
        do {
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.delegate = self
            if r.record() { recorder = r; logEvent("mic_on", files: "audio/" + url.lastPathComponent) }
            else { logEvent("mic_failed") }
        } catch { logEvent("mic_failed", files: error.localizedDescription) }
        refreshUI()
    }

    func stopMic() {
        if let r = recorder { r.stop(); logEvent("mic_off", files: "audio/" + r.url.lastPathComponent) }
        recorder = nil
        refreshUI()
    }

    @objc func openToday() { let d = dayDir(); ensure(d); NSWorkspace.shared.open(d) }

    @objc func quit() {
        stopMic()
        logEvent("app_quit")
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ n: Notification) { recorder?.stop() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
