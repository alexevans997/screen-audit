import AppKit
import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

// Screen Audit Camera: companion helper for Screen Audit.
// Every webcam_interval_sec (default 600s) takes a short burst of small webcam photos (see startCycle), ONLY while the
// main Screen Audit app is in the Recording state. Proof of Recording = main app running,
// a capture/capture_unchanged event in today's activity.csv within the last 15s, no
// pause/state change after it, user input within active_within_sec, and inside the
// schedule/window from config.json. The camera is never opened at any other time.
// Separate bundle so the main app never needs a rebuild (keeps Screen Recording permission).

let TZ = TimeZone.current // all times are in the Mac's local time zone
let baseDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("ScreenAudit")
let configURL = baseDir.appendingPathComponent("config.json")
func fmt(_ f: String) -> DateFormatter { let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.timeZone = TZ; d.dateFormat = f; return d }
let dayFmt = fmt("yyyy-MM-dd")
let hmsFmt = fmt("HHmmss")
let isoFmt = fmt("yyyy-MM-dd'T'HH:mm:ssXXX")

struct Cfg { var enabled = false; var interval: Double = 600; var activeWithin: Double = 30; var startHM = 900; var endHM = 1800
  var days: Set<Int> = [2,3,4,5,6]; var wStart = "2000-01-01"; var wEnd = "2099-12-31"; var width = 640; var quality = 0.5
  var shots = 2; var gap: Double = 25; var retakes = 1; var allowExternal = false }
func hm(_ s: String) -> Int? { let p = s.split(separator: ":"); guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]) else { return nil }; return h * 100 + m }
func loadCfg() -> Cfg {
  var c = Cfg()
  if let d = try? Data(contentsOf: configURL), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
    if let v = j["webcam_enabled"] as? Bool { c.enabled = v }
    if let v = j["webcam_interval_sec"] as? Double { c.interval = max(60, v) }
    if let v = j["webcam_shots_per_cycle"] as? Int { c.shots = max(1, min(5, v)) }
    if let v = j["webcam_shot_gap_sec"] as? Double { c.gap = max(10, v) }
    if let v = j["webcam_face_retakes"] as? Int { c.retakes = max(0, min(5, v)) }
    if let v = j["webcam_max_width"] as? Int { c.width = v }
    if let v = j["webcam_jpeg_quality"] as? Double { c.quality = v }
    if let v = j["webcam_allow_external"] as? Bool { c.allowExternal = v }
    if let v = j["active_within_sec"] as? Double { c.activeWithin = max(1, v) }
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
func csvField(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"").replacingOccurrences(of: "\n", with: " ") + "\"" }
func logEvent(_ event: String, title: String = "", files: String = "") {
  let now = Date(); let dir = baseDir.appendingPathComponent(dayFmt.string(from: now))
  try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let url = dir.appendingPathComponent("activity.csv")
  if !FileManager.default.fileExists(atPath: url.path) { try? "timestamp,event,app,bundle_id,window_title,idle_seconds,files\n".write(to: url, atomically: true, encoding: .utf8) }
  let line = [isoFmt.string(from: now), event, "", "", title, String(format: "%.0f", idleSeconds()), files].map(csvField).joined(separator: ",") + "\n"
  let fd = open(url.path, O_WRONLY | O_APPEND); if fd >= 0 { line.withCString { _ = write(fd, $0, strlen($0)) }; close(fd) }
}

// Is the main app recording right now? Reads the tail of today's activity.csv.
func mainAppRecording(_ c: Cfg) -> Bool {
  let now = Date()
  guard inSchedule(c, now), idleSeconds() < c.activeWithin else { return false }
  guard !NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.screenaudit").isEmpty else { return false }
  let url = baseDir.appendingPathComponent(dayFmt.string(from: now)).appendingPathComponent("activity.csv")
  guard let h = try? FileHandle(forReadingFrom: url) else { return false }
  defer { try? h.close() }
  let size = h.seekToEndOfFile(); h.seek(toFileOffset: size > 16384 ? size - 16384 : 0)
  guard let s = String(data: h.readDataToEndOfFile(), encoding: .utf8) else { return false }
  let stop: Set<String> = ["pause", "state_paused", "state_off_hours", "state_locked", "app_quit", "idle_start", "capture_failed"]
  for line in s.split(separator: "\n").reversed() {
    let parts = line.split(separator: ",", maxSplits: 2).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
    guard parts.count >= 2 else { continue }
    let ev = parts[1]
    if stop.contains(ev) { return false }
    if ev == "capture" || ev == "capture_unchanged" {
      guard let t = isoFmt.date(from: parts[0]) else { return false }
      return now.timeIntervalSince(t) <= 15
    }
  }
  return false
}

// Pick the camera. Prefers the Mac's built-in camera so a nearby iPhone is never woken up
// through Continuity Camera (AVCaptureDevice.default(for: .video) can pick the iPhone,
// especially with the lid closed). With no built-in camera available, the shot is skipped
// unless webcam_allow_external is true, in which case a wired/USB webcam is used.
// Continuity Camera (iPhone) devices are never used.
func pickCamera(allowExternal: Bool) -> AVCaptureDevice? {
  let builtIn = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified).devices
  if let d = builtIn.first(where: { $0.isConnected }) { return d }
  guard allowExternal else { return nil }
  let ext = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified).devices
  return ext.first(where: { $0.isConnected && $0.deviceType != .continuityCamera })
}

final class Cam: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
  var session: AVCaptureSession?; var busy = false; var start = Date(); var done: ((CGImage?) -> Void)?
  let q = DispatchQueue(label: "cam"); let ci = CIContext()
  func snap(_ dev: AVCaptureDevice, _ cb: @escaping (CGImage?) -> Void) {
    guard !busy, let inp = try? AVCaptureDeviceInput(device: dev) else { cb(nil); return }
    busy = true; done = cb
    let s = AVCaptureSession(); s.sessionPreset = .vga640x480
    if s.canAddInput(inp) { s.addInput(inp) }
    let out = AVCaptureVideoDataOutput(); out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    out.setSampleBufferDelegate(self, queue: q)
    if s.canAddOutput(out) { s.addOutput(out) }
    session = s; start = Date()
    q.async { s.startRunning() }
    q.asyncAfter(deadline: .now() + 8) { [weak self] in self?.finish(nil) } // safety stop
  }
  func captureOutput(_ o: AVCaptureOutput, didOutput sb: CMSampleBuffer, from c: AVCaptureConnection) {
    guard busy, Date().timeIntervalSince(start) > 1.5, let pb = CMSampleBufferGetImageBuffer(sb) else { return } // let exposure settle
    finish(ci.createCGImage(CIImage(cvPixelBuffer: pb), from: CIImage(cvPixelBuffer: pb).extent))
  }
  func finish(_ img: CGImage?) {
    guard busy else { return }
    busy = false; session?.stopRunning(); session = nil
    let cb = done; done = nil
    DispatchQueue.main.async { cb?(img) }
  }
}

func save(_ img: CGImage, width: Int, quality: Double, to url: URL) -> Bool {
  let w = min(width, img.width), h = max(1, img.height * w / max(1, img.width))
  guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else { return false }
  ctx.interpolationQuality = .high; ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
  guard let small = ctx.makeImage(), let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
  CGImageDestinationAddImage(d, small, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
  return CGImageDestinationFinalize(d)
}

func hasFace(_ img: CGImage) -> Bool {
  let r = VNDetectFaceRectanglesRequest()
  try? VNImageRequestHandler(cgImage: img, options: [:]).perform([r])
  return !(r.results ?? []).isEmpty
}

final class App: NSObject, NSApplicationDelegate {
  let cam = Cam(); var last: Date = .distantPast; var deniedDay = ""
  func applicationDidFinishLaunching(_ n: Notification) {
    // Resume cadence from the newest photo today so restarts don't take extra photos.
    let wdir = baseDir.appendingPathComponent(dayFmt.string(from: Date())).appendingPathComponent("webcam")
    if let fs = try? FileManager.default.contentsOfDirectory(at: wdir, includingPropertiesForKeys: [.contentModificationDateKey]) {
      for f in fs { if let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, m > last { last = m } }
    }
    if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined { last = .distantPast }
    Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.check() }
    check()
  }
  // A cycle = webcam_shots_per_cycle photos, webcam_shot_gap_sec apart. A photo with no face
  // is retaken up to webcam_face_retakes times (same gap). Every shot re-checks the Recording gate.
  var inCycle = false
  func check() {
    let c = loadCfg()
    guard c.enabled, !inCycle, !cam.busy, Date().timeIntervalSince(last) >= c.interval, mainAppRecording(c) else { return }
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized: startCycle(c)
    case .notDetermined:
      last = Date() // don't re-ask in a loop
      logEvent("webcam_permission_prompt")
      NSApp.activate(ignoringOtherApps: true)
      AVCaptureDevice.requestAccess(for: .video) { ok in DispatchQueue.main.async {
        logEvent(ok ? "webcam_permission_granted" : "webcam_denied")
        if ok { self.inCycle = false; self.startCycle(c) } } }
    default:
      let d = dayFmt.string(from: Date()); if deniedDay != d { deniedDay = d; logEvent("webcam_denied") }
    }
  }
  func startCycle(_ c: Cfg) {
    last = Date(); inCycle = true
    shot(c, photo: 1, attempt: 0)
  }
  func endCycle() { inCycle = false }
  func later(_ c: Cfg, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + c.gap) { f() } }
  func shot(_ c: Cfg, photo: Int, attempt: Int) {
    let cfg = loadCfg()
    guard cfg.enabled, mainAppRecording(cfg), AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
      logEvent("webcam_skipped", title: "photo \(photo)/\(c.shots) not recording"); endCycle(); return
    }
    guard let dev = pickCamera(allowExternal: cfg.allowExternal) else {
      logEvent("webcam_skipped", title: "photo \(photo)/\(c.shots) no built-in camera available (lid closed?)"); endCycle(); return
    }
    cam.snap(dev) { img in
      let now = Date()
      let dir = baseDir.appendingPathComponent(dayFmt.string(from: now)).appendingPathComponent("webcam")
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let name = hmsFmt.string(from: now) + ".jpg"
      var face = false
      if let img = img, save(img, width: c.width, quality: c.quality, to: dir.appendingPathComponent(name)) {
        face = hasFace(img)
        let note = "face=\(face ? "yes" : "no") photo=\(photo)/\(c.shots)" + (attempt > 0 ? " retake=\(attempt)" : "")
        logEvent("webcam", title: note, files: "webcam/" + name)
      } else { logEvent("webcam_failed", title: "photo \(photo)/\(c.shots)") }
      if !face && attempt < c.retakes { self.later(c) { self.shot(c, photo: photo, attempt: attempt + 1) } }
      else if photo < c.shots { self.later(c) { self.shot(c, photo: photo + 1, attempt: 0) } }
      else { self.endCycle() }
    }
  }
}

let app = NSApplication.shared
let del = App(); app.delegate = del
app.setActivationPolicy(.accessory)
app.run()
