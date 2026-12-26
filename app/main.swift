// Utter: hold a key, speak, release. Your words are transcribed on-device (Parakeet or Whisper
// on MLX), cleaned up by Claude, and pasted wherever your cursor is.

import AppKit
import AVFoundation
import ApplicationServices
import ServiceManagement

// MARK: - Settings and logging

enum Hotkey: String, CaseIterable {
    case rightCommand, rightOption, fn

    var keyCode: UInt16 {
        switch self {
        case .rightCommand: return 54
        case .rightOption: return 61
        case .fn: return 63
        }
    }

    // Device-dependent flag bits, so the left-hand key never counts as the hotkey.
    var mask: UInt {
        switch self {
        case .rightCommand: return 0x10
        case .rightOption: return 0x40
        case .fn: return NSEvent.ModifierFlags.function.rawValue
        }
    }

    var label: String {
        switch self {
        case .rightCommand: return "Right ⌘"
        case .rightOption: return "Right ⌥"
        case .fn: return "Fn"
        }
    }
}

enum Settings {
    static let defaults = UserDefaults.standard

    static var hotkey: Hotkey {
        get { Hotkey(rawValue: defaults.string(forKey: "hotkey") ?? "") ?? .rightCommand }
        set { defaults.set(newValue.rawValue, forKey: "hotkey") }
    }
    static var cleanup: Bool {
        get { defaults.object(forKey: "cleanup") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "cleanup") }
    }
    static var language: String {
        get { defaults.string(forKey: "language") ?? "" }
        set { defaults.set(newValue, forKey: "language") }
    }
    // AI prompting mode rewrites dictation into an optimised LLM prompt instead of just tidying it.
    static var promptMode: Bool {
        get { defaults.bool(forKey: "promptMode") }
        set { defaults.set(newValue, forKey: "promptMode") }
    }
    static var promptModel: String {
        get { defaults.string(forKey: "promptModel") ?? "haiku" }
        set { defaults.set(newValue, forKey: "promptModel") }
    }
    static var keepMicWarm: Bool {
        get { defaults.object(forKey: "keepMicWarm") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "keepMicWarm") }
    }

    static var modeFields: [String: Any] {
        ["cleanup": cleanup, "mode": promptMode ? "prompt" : "normal", "prompt_model": promptModel]
    }
}

let home = FileManager.default.homeDirectoryForCurrentUser
let configDir = home.appendingPathComponent(".utter")
let dictionaryURL = configDir.appendingPathComponent("dictionary.txt")
let logURL = home.appendingPathComponent("Library/Logs/Utter.log")

let logHandle: FileHandle = {
    let fd = open(logURL.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
    return fd >= 0 ? FileHandle(fileDescriptor: fd, closeOnDealloc: true) : FileHandle.standardError
}()

func log(_ message: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    try? logHandle.write(contentsOf: Data("\(stamp) [app] \(message)\n".utf8))
}

// MARK: - Transcription worker (Python + MLX)

final class Worker {
    struct Result {
        let raw: String
        let text: String
        let error: String?
        var mode: String? = nil
        var nothing: String? = nil  // "silent" or "no words" when there was nothing to paste
    }

    var onStateChange: (() -> Void)?
    private(set) var ready = false
    private(set) var failure: String?
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var pending: [(Result) -> Void] = []
    private var restarts = 0

    func start() {
        guard let python = Bundle.main.object(forInfoDictionaryKey: "UtterPython") as? String,
              let script = Bundle.main.path(forResource: "worker", ofType: "py") else {
            fail("Worker files missing from the app bundle")
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-u", script]
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        process.environment = env
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = logHandle
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            DispatchQueue.main.async { self?.consume(data) }
        }
        process.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { self?.exited(proc.terminationStatus) }
        }
        do {
            try process.run()
            self.process = process
            input = stdin.fileHandleForWriting
            failure = nil
            log("worker started (pid \(process.processIdentifier))")
        } catch {
            fail("Could not start worker: \(error.localizedDescription)")
        }
        onStateChange?()
    }

    func stop() {
        restarts = .max
        process?.terminate()
    }

    func send(_ message: [String: Any]) {
        guard let input = input,
              let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        try? input.write(contentsOf: data + Data("\n".utf8))
    }

    func transcribe(path: String, app: String?, completion: @escaping (Result) -> Void) {
        guard ready else {
            completion(Result(raw: "", text: "", error: "Model still loading"))
            return
        }
        pending.append(completion)
        var message = Settings.modeFields
        message["cmd"] = "transcribe"
        message["path"] = path
        if let app = app { message["app"] = app }
        if !Settings.language.isEmpty { message["language"] = Settings.language }
        send(message)
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            handle(line)
        }
    }

    private func handle(_ line: Data) {
        guard let json = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        if let isReady = json["ready"] as? Bool {
            ready = isReady
            failure = isReady ? nil : (json["error"] as? String ?? "Worker failed to start")
            if isReady { restarts = 0 }
            log(isReady ? "worker ready" : "worker failed: \(failure ?? "")")
            onStateChange?()
        } else if json["ok"] != nil, !pending.isEmpty {
            let completion = pending.removeFirst()
            completion(Result(raw: json["raw"] as? String ?? "", text: json["text"] as? String ?? "",
                              error: json["error"] as? String, mode: json["mode"] as? String,
                              nothing: json["nothing"] as? String))
        }
    }

    private func exited(_ status: Int32) {
        log("worker exited with status \(status)")
        ready = false
        process = nil
        input = nil
        buffer.removeAll()
        let waiting = pending
        pending.removeAll()
        waiting.forEach { $0(Result(raw: "", text: "", error: "Worker stopped")) }
        if restarts < 5 {
            restarts += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.start() }
        } else if restarts != .max {
            fail("Worker keeps crashing, see the log")
        }
        onStateChange?()
    }

    private func fail(_ message: String) {
        failure = message
        log(message)
        onStateChange?()
    }
}

// MARK: - Microphone capture, resampled to 16 kHz mono float32

final class Recorder {
    var onLevel: ((Float) -> Void)?
    var onSound: (() -> Void)?  // the first real audio of a recording has arrived
    var keepWarm: TimeInterval = 60
    private(set) var isRecording = false
    private(set) var hasSound = false
    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    private var coolDown: DispatchWorkItem?
    private var startedCold = false
    private let lock = NSLock()
    private var samples: [Float] = []
    private var preroll: [Float] = []
    private let prerollLimit = 16000 * 3 / 10
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

    // USB and Bluetooth microphones can take most of a second to deliver real audio after they switch
    // on, so after a dictation the microphone stays on for `keepWarm` seconds. Meanwhile the last 0.3 s
    // is kept in memory only, so the next dictation also catches the moment just before the press.
    func start() -> Bool {
        if isRecording { return true }
        coolDown?.cancel()
        startedCold = engine == nil
        if engine == nil, !startEngine() { return false }
        lock.lock()
        samples = preroll
        preroll.removeAll(keepingCapacity: true)
        hasSound = samples.contains { abs($0) > 0.0001 }
        isRecording = true
        lock.unlock()
        return true
    }

    /// Ends the recording. With keepWarm false (a cancelled press), a microphone this press switched on
    /// goes straight back off, so Right ⌘ shortcuts don't leave it running.
    func stop(keepWarm warm: Bool = true) -> [Float] {
        lock.lock()
        isRecording = false
        let captured = samples
        samples.removeAll()
        lock.unlock()
        if !warm && startedCold {
            stopEngine()
        } else {
            scheduleCoolDown()
        }
        return captured
    }

    func releaseMicrophone() {
        if !isRecording { stopEngine() }
    }

    private func scheduleCoolDown() {
        coolDown?.cancel()
        guard keepWarm > 0 else {
            stopEngine()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.isRecording else { return }
            self.stopEngine()
        }
        coolDown = work
        DispatchQueue.main.asyncAfter(deadline: .now() + keepWarm, execute: work)
    }

    private func startEngine() -> Bool {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let converter = AVAudioConverter(from: format, to: target) else {
            log("no usable input device (format \(format))")
            return false
        }
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.append(buffer, converter: converter, rate: format.sampleRate)
        }
        let began = Date()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            log("audio engine failed: \(error.localizedDescription)")
            return false
        }
        let ms = Int(Date().timeIntervalSince(began) * 1000)
        if ms > 150 { log("microphone took \(ms) ms to start") }
        // Plugging a headset in or out stops the engine: start a fresh one on the new input.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in self?.inputChanged() }
        self.engine = engine
        return true
    }

    private func stopEngine() {
        coolDown?.cancel()
        if let observer = configObserver { NotificationCenter.default.removeObserver(observer) }
        configObserver = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        lock.lock(); preroll.removeAll(); lock.unlock()
    }

    private func inputChanged() {
        log("microphone input changed")
        let recording = isRecording
        stopEngine()
        if recording { _ = startEngine() }
    }

    private func append(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter, rate: Double) {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / rate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard let channel = out.floatChannelData?[0], out.frameLength > 0 else { return }
        let chunk = UnsafeBufferPointer(start: channel, count: Int(out.frameLength))
        var sum: Float = 0
        var peak: Float = 0
        for value in chunk {
            sum += value * value
            peak = max(peak, abs(value))
        }
        lock.lock()
        guard isRecording else {
            preroll.append(contentsOf: chunk)
            if preroll.count > prerollLimit { preroll.removeFirst(preroll.count - prerollLimit) }
            lock.unlock()
            return
        }
        samples.append(contentsOf: chunk)
        let firstSound = !hasSound && peak > 0.0001
        if firstSound { hasSound = true }
        lock.unlock()
        let db = 20 * log10(max(sqrt(sum / Float(chunk.count)), 1e-6))
        let level = min(1, max(0, (db + 55) / 40))
        DispatchQueue.main.async {
            self.onLevel?(level)
            if firstSound { self.onSound?() }
        }
    }
}

// MARK: - Floating pill overlay

final class OverlayView: NSView {
    enum Mode: Equatable {
        case recording, locked, working, message(String)
    }

    var mode: Mode = .recording { didSet { needsDisplay = true } }
    var promptMode = false { didSet { needsDisplay = true } }
    var waiting = false { didSet { needsDisplay = true } }  // dim bars until the microphone delivers sound
    var onClick: (() -> Void)?
    private let promptTint = NSColor(calibratedRed: 0.74, green: 0.66, blue: 1, alpha: 1)
    private var levels = [CGFloat](repeating: 0, count: 16)
    private var latest: CGFloat = 0
    private var phase: CGFloat = 0
    private var timer: Timer?

    func push(_ level: Float) {
        latest = max(latest, CGFloat(level))
    }

    // Clicking the pill cancels; the first click counts even though Utter never becomes active.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    func startAnimating() {
        guard timer == nil else { return }
        levels = levels.map { _ in 0 }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stopAnimating() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        levels.removeFirst()
        levels.append(latest)
        latest *= 0.55
        phase += 1.0 / 30
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let pill = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        NSColor(calibratedWhite: 0.07, alpha: 0.94).setFill()
        pill.fill()
        NSColor(calibratedWhite: 1, alpha: 0.12).setStroke()
        pill.lineWidth = 1
        pill.stroke()

        switch mode {
        case .recording, .locked:
            let barWidth: CGFloat = 3, gap: CGFloat = 2.5
            let total = CGFloat(levels.count) * barWidth + CGFloat(levels.count - 1) * gap
            var x = rect.midX - total / 2 + (mode == .locked ? 8 : 0) - (promptMode ? 8 : 0)
            let maxHeight = rect.height - 14
            if promptMode {
                drawBadge(in: rect)
            }
            (promptMode ? promptTint : NSColor.white).withAlphaComponent(waiting ? 0.3 : 0.95).setFill()
            for level in levels {
                let height = max(3, level * maxHeight)
                let bar = NSRect(x: x, y: rect.midY - height / 2, width: barWidth, height: height)
                NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
                x += barWidth + gap
            }
            if mode == .locked {
                let pulse = 0.6 + 0.4 * abs(sin(phase * 3))
                NSColor.systemRed.withAlphaComponent(pulse).setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.minX + 12, y: rect.midY - 4, width: 8, height: 8)).fill()
            }
        case .working:
            for i in 0..<3 {
                let alpha = 0.3 + 0.7 * max(0, sin(phase * 6 - CGFloat(i) * 0.9))
                (promptMode ? promptTint : NSColor.white).withAlphaComponent(alpha).setFill()
                let x = rect.midX - 16 + CGFloat(i) * 13
                NSBezierPath(ovalIn: NSRect(x: x, y: rect.midY - 3.5, width: 7, height: 7)).fill()
            }
        case .message(let text):
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.9),
            ]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
        }
    }

    // A small "AI" tag at the right edge so prompt mode is obvious while talking.
    private func drawBadge(in rect: NSRect) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .bold),
            .foregroundColor: NSColor(calibratedWhite: 0.07, alpha: 1),
        ]
        let size = "AI".size(withAttributes: attributes)
        let tag = NSRect(x: rect.maxX - size.width - 20, y: rect.midY - 8, width: size.width + 9, height: 16)
        promptTint.setFill()
        NSBezierPath(roundedRect: tag, xRadius: 5, yRadius: 5).fill()
        "AI".draw(at: NSPoint(x: tag.midX - size.width / 2, y: tag.midY - size.height / 2), withAttributes: attributes)
    }
}

final class Overlay {
    private let panel: NSPanel
    private let view = OverlayView(frame: NSRect(x: 0, y: 0, width: 132, height: 36))
    private var hideWork: DispatchWorkItem?

    var onClick: (() -> Void)? {
        get { view.onClick }
        set { view.onClick = newValue }
    }

    init() {
        panel = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = view
    }

    func setWaiting(_ waiting: Bool) {
        view.waiting = waiting
    }

    func show(_ mode: OverlayView.Mode, waiting: Bool = false) {
        hideWork?.cancel()
        view.promptMode = Settings.promptMode
        view.waiting = waiting
        var width: CGFloat = Settings.promptMode ? 150 : 132
        if case .message(let text) = mode {
            width = max(132, text.size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width + 36)
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        panel.setFrame(NSRect(x: visible.midX - width / 2, y: visible.minY + 28, width: width, height: 36), display: false)
        view.frame = NSRect(x: 0, y: 0, width: width, height: 36)
        view.mode = mode
        view.startAnimating()
        panel.orderFrontRegardless()
    }

    func flash(_ text: String, seconds: Double = 1.8) {
        show(.message(text))
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        panel.orderOut(nil)
        view.stopAnimating()
    }

    func push(_ level: Float) {
        view.push(level)
    }
}

// MARK: - Hotkey: hold to talk, double-tap to lock hands-free

protocol HotkeyDelegate: AnyObject {
    func hotkeyBegan()
    func hotkeyCancelled()
    func hotkeyLocked()
    func hotkeyFinished()
}

final class HotkeyMonitor {
    weak var delegate: HotkeyDelegate?
    private var monitors: [Any] = []
    private var isDown = false
    // Keyboard timestamps, not handling time: starting the microphone briefly blocks the main thread,
    // and measuring when the release is handled made quick taps look like holds.
    private var pressedAt: TimeInterval = 0
    private var lastTapAt: TimeInterval = -.greatestFiniteMagnitude
    private var interrupted = false
    private var handsFree = false
    private var ignoreRelease = false
    private let tapThreshold: TimeInterval = 0.28
    private let doubleTapWindow: TimeInterval = 0.45

    var isInstalled: Bool { !monitors.isEmpty }

    func install() {
        guard monitors.isEmpty else { return }
        let flags: (NSEvent) -> Void = { [weak self] in self?.flagsChanged($0) }
        let interrupt: (NSEvent) -> Void = { [weak self] _ in self?.otherInput() }
        let mouse: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flags),
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: interrupt),
            NSEvent.addGlobalMonitorForEvents(matching: mouse, handler: interrupt),
            NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { flags($0); return $0 },
        ].compactMap { $0 }
        log("hotkey monitors installed (\(Settings.hotkey.label))")
    }

    func reset() {
        isDown = false
        handsFree = false
        ignoreRelease = false
    }

    private func flagsChanged(_ event: NSEvent) {
        let key = Settings.hotkey
        guard event.keyCode == key.keyCode else {
            if isDown { otherInput() }
            return
        }
        let down = event.modifierFlags.rawValue & key.mask != 0
        if down && !isDown {
            isDown = true
            pressed(at: event.timestamp)
        } else if !down && isDown {
            isDown = false
            released(at: event.timestamp)
        }
    }

    private func otherInput() {
        guard isDown, !interrupted else { return }
        interrupted = true
        if !handsFree { delegate?.hotkeyCancelled() }
    }

    private func pressed(at time: TimeInterval) {
        interrupted = false
        if handsFree {
            handsFree = false
            ignoreRelease = true
            delegate?.hotkeyFinished()
            return
        }
        pressedAt = time
        delegate?.hotkeyBegan()
    }

    private func released(at time: TimeInterval) {
        if ignoreRelease {
            ignoreRelease = false
            return
        }
        if interrupted { return }
        if time - pressedAt >= tapThreshold {
            delegate?.hotkeyFinished()
        } else if time - lastTapAt < doubleTapWindow {
            lastTapAt = -.greatestFiniteMagnitude
            handsFree = true
            delegate?.hotkeyLocked()
        } else {
            lastTapAt = time
            delegate?.hotkeyCancelled()
        }
    }
}

// MARK: - Pasting into the focused app

enum Paster {
    static func paste(_ text: String) {
        let board = NSPasteboard.general
        let saved: [[NSPasteboard.PasteboardType: Data]] = board.pasteboardItems?.map { item in
            var copy: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { copy[type] = data }
            }
            return copy
        } ?? []

        board.clearContents()
        board.setString(text, forType: .string)
        // Tells clipboard managers not to record this temporary item.
        board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let ours = board.changeCount

        let source = CGEventSource(stateID: .combinedSessionState)
        let vKey: CGKeyCode = 9
        let down = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard board.changeCount == ours, !saved.isEmpty else { return }
            board.clearContents()
            board.writeObjects(saved.map { types in
                let item = NSPasteboardItem()
                for (type, data) in types { item.setData(data, forType: type) }
                return item
            })
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, HotkeyDelegate {
    private let worker = Worker()
    private let recorder = Recorder()
    private let overlay = Overlay()
    private let hotkey = HotkeyMonitor()
    private var statusItem: NSStatusItem!
    private var lastTranscript = ""
    private var targetApp: String?
    private var armWork: DispatchWorkItem?
    private var armed = false
    private var prewarmed = false
    private var handsFree = false
    private var recordingStarted = Date.distantPast
    private var lastVoiceAt = Date.distantPast
    private var watchdog: Timer?
    private var dictation = 0
    private var accessibilityTimer: Timer?
    private let maxRecording: TimeInterval = 300
    private let handsFreeSilenceLimit: TimeInterval = 30

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        seedDictionary()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setIcon(recording: false)
        recorder.onLevel = { [weak self] level in
            self?.overlay.push(level)
            if level > 0.35 { self?.lastVoiceAt = Date() }
        }
        overlay.onClick = { [weak self] in self?.dismissFromPill() }
        recorder.onSound = { [weak self] in self?.overlay.setWaiting(false) }
        recorder.keepWarm = Settings.keepMicWarm ? 60 : 0
        worker.onStateChange = { [weak self] in self?.rebuildMenu() }
        hotkey.delegate = self
        rebuildMenu()
        worker.start()
        AVCaptureDevice.requestAccess(for: .audio) { granted in log("microphone access: \(granted)") }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.accessibilityChanged() }
        }
        ensureAccessibility(prompt: !CommandLine.arguments.contains("--after-permission-change"))
    }

    func applicationWillTerminate(_ notification: Notification) {
        worker.stop()
    }

    // MARK: Hotkey events

    func hotkeyBegan() {
        guard worker.ready else {
            overlay.flash(worker.failure == nil ? "Loading speech model…" : "Utter isn't ready, see the menu")
            return
        }
        targetApp = NSWorkspace.shared.frontmostApplication?.localizedName
        guard recorder.start() else {
            overlay.flash("Microphone unavailable")
            return
        }
        log("recording from \(AVCaptureDevice.default(for: .audio)?.localizedName ?? "unknown input")")
        armed = false
        recordingStarted = Date()
        lastVoiceAt = Date()
        startWatchdog()
        // Only show the pill and wake Claude once it's clearly a hold, not a ⌘-shortcut.
        let work = DispatchWorkItem { [weak self] in self?.arm() }
        armWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    private func arm() {
        guard recorder.isRecording, !armed else { return }
        armed = true
        overlay.show(.recording, waiting: !recorder.hasSound)
        setIcon(recording: true)
        worker.send(Settings.modeFields.merging(["cmd": "prewarm"]) { $1 })
        prewarmed = true
        rebuildMenu()
    }

    func hotkeyCancelled() {
        armWork?.cancel()
        stopWatchdog()
        _ = recorder.stop(keepWarm: false)
        armed = false
        handsFree = false
        overlay.hide()
        setIcon(recording: false)
        if prewarmed {
            worker.send(["cmd": "cancel"])
            prewarmed = false
        }
        rebuildMenu()
    }

    func hotkeyLocked() {
        // Cancel the pending arm so it can't redraw the pill as plain recording and hide the lock.
        armWork?.cancel()
        // The second tap may not have got the microphone: never lock onto an empty recording.
        guard recorder.isRecording else {
            hotkey.reset()
            overlay.hide()
            return
        }
        arm()
        handsFree = true
        overlay.show(.locked, waiting: !recorder.hasSound)
        log("hands-free on")
    }

    func hotkeyFinished() {
        armWork?.cancel()
        // The pill must never outlive the recording behind it.
        guard recorder.isRecording else {
            hotkeyCancelled()
            return
        }
        stopWatchdog()
        armed = false
        handsFree = false
        let samples = recorder.stop()
        log(String(format: "recorded %.1f s", Double(samples.count) / 16000))
        setIcon(recording: false)
        prewarmed = false
        rebuildMenu()
        guard samples.count > 16000 / 4 else {
            hotkeyCancelled()
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("utter-\(UUID().uuidString).f32")
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        do {
            try data.write(to: url)
        } catch {
            overlay.flash("Couldn't save audio")
            return
        }
        overlay.show(.working)
        dictation += 1
        let id = dictation
        let started = Date()
        worker.transcribe(path: url.path, app: targetApp) { [weak self] result in
            // A click on the pill while it worked means: drop this one.
            guard let self = self, id == self.dictation else { return }
            if let error = result.error {
                self.overlay.flash(error)
                return
            }
            self.overlay.hide()
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                self.lastTranscript = text
                Paster.paste(text + " ")
                log(String(format: "pasted %d chars in %.2fs", text.count, Date().timeIntervalSince(started)))
            } else if let nothing = result.nothing {
                // Never fail silently: say why nothing was pasted.
                self.overlay.flash(nothing == "silent" ? "No sound from the microphone" : "Didn't catch any words")
            }
            if let mode = result.mode {
                self.setPromptMode(mode == "prompt")
            }
            self.rebuildMenu()
        }
    }

    // MARK: Safety nets

    // Stops a forgotten recording: hands-free gives up after 30 s without speech, and nothing records past 5 minutes.
    private func startWatchdog() {
        watchdog?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.checkRecording() }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }

    private func checkRecording() {
        guard recorder.isRecording else {
            stopWatchdog()
            return
        }
        let now = Date()
        if now.timeIntervalSince(recordingStarted) > maxRecording {
            log("recording reached 5 minutes, finishing it")
            hotkey.reset()
            hotkeyFinished()
        } else if handsFree && now.timeIntervalSince(lastVoiceAt) > handsFreeSilenceLimit {
            log("hands-free stopped after 30 s without speech")
            hotkey.reset()
            hotkeyCancelled()
            overlay.flash("Hands-free stopped: no speech")
        }
    }

    private func dismissFromPill() {
        if recorder.isRecording {
            log("dictation cancelled from the pill")
            hotkey.reset()
            hotkeyCancelled()
        } else {
            dictation += 1  // drop a transcription that's still on its way
            overlay.hide()
        }
    }

    // MARK: Permissions

    private func ensureAccessibility(prompt: Bool) {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        if AXIsProcessTrustedWithOptions(options) {
            hotkey.install()
            rebuildMenu()
            return
        }
        guard accessibilityTimer == nil else { return }
        accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
            guard AXIsProcessTrusted() else { return }
            timer.invalidate()
            self?.accessibilityTimer = nil
            self?.hotkey.install()
            self?.rebuildMenu()
        }
    }

    // macOS often keeps telling a running app it isn't trusted even after you switch it on, so when
    // the Accessibility list changes and the permission still doesn't show, start again fresh.
    private func accessibilityChanged() {
        guard !hotkey.isInstalled else { return }
        if AXIsProcessTrusted() {
            hotkey.install()
            rebuildMenu()
        } else {
            relaunch()
        }
    }

    private func relaunch() {
        log("Accessibility list changed, restarting to pick up the permission")
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c",
            "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open -g \"$0\" --args --after-permission-change",
            Bundle.main.bundlePath,
        ]
        try? helper.run()
        NSApp.terminate(nil)
    }

    // MARK: Menu

    private func setPromptMode(_ on: Bool) {
        Settings.promptMode = on
        overlay.flash(on ? "AI prompting mode on" : "AI prompting mode off")
        setIcon(recording: false)
        rebuildMenu()
        log("prompt mode \(on ? "on" : "off")")
    }

    private func setIcon(recording: Bool) {
        let name = recording ? "waveform.circle.fill" : (Settings.promptMode ? "sparkles" : "waveform")
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Utter")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        let status: String
        if let failure = worker.failure {
            status = "⚠︎ \(failure)"
        } else if !worker.ready {
            status = "Loading speech model…"
        } else if !hotkey.isInstalled {
            status = "Needs Accessibility permission"
        } else {
            status = "Ready: hold \(Settings.hotkey.label) to talk"
        }
        if recorder.isRecording {
            menu.addItem(item("Cancel dictation", #selector(cancelDictation)))
            menu.addItem(.separator())
        }
        menu.addItem(disabled(status))
        menu.addItem(disabled("Double-tap \(Settings.hotkey.label) for hands-free, tap again to stop"))
        menu.addItem(disabled("Click the pill to cancel"))
        menu.addItem(.separator())

        let prompt = item("AI prompting mode", #selector(togglePromptMode))
        prompt.state = Settings.promptMode ? .on : .off
        menu.addItem(prompt)
        menu.addItem(disabled("Say “activate AI prompting mode” or “exit AI prompting mode”"))
        let modelMenu = NSMenu()
        for (model, name) in [("haiku", "Haiku: fast"), ("sonnet", "Sonnet: most polished")] {
            let entry = item(name, #selector(choosePromptModel(_:)))
            entry.representedObject = model
            entry.state = model == Settings.promptModel ? .on : .off
            modelMenu.addItem(entry)
        }
        let modelItem = NSMenuItem(title: "Prompt rewriting model", action: nil, keyEquivalent: "")
        modelItem.submenu = modelMenu
        menu.addItem(modelItem)
        menu.addItem(.separator())

        let cleanup = item("Clean up with Claude", #selector(toggleCleanup))
        cleanup.state = Settings.cleanup ? .on : .off
        menu.addItem(cleanup)
        let warmMic = item("Keep the mic ready for a minute", #selector(toggleKeepMicWarm))
        warmMic.state = Settings.keepMicWarm ? .on : .off
        menu.addItem(warmMic)

        let hotkeyMenu = NSMenu()
        for key in Hotkey.allCases {
            let entry = item(key.label, #selector(chooseHotkey(_:)))
            entry.representedObject = key.rawValue
            entry.state = key == Settings.hotkey ? .on : .off
            hotkeyMenu.addItem(entry)
        }
        let hotkeyItem = NSMenuItem(title: "Hotkey", action: nil, keyEquivalent: "")
        hotkeyItem.submenu = hotkeyMenu
        menu.addItem(hotkeyItem)

        let languageMenu = NSMenu()
        for (code, name) in [("", "Auto-detect"), ("en", "English"), ("de", "Deutsch"), ("nl", "Nederlands"), ("pl", "Polski")] {
            let entry = item(name, #selector(chooseLanguage(_:)))
            entry.representedObject = code
            entry.state = code == Settings.language ? .on : .off
            languageMenu.addItem(entry)
        }
        let languageItem = NSMenuItem(title: "Language", action: nil, keyEquivalent: "")
        languageItem.submenu = languageMenu
        menu.addItem(languageItem)
        menu.addItem(.separator())

        let copy = item("Copy last transcript", #selector(copyLast))
        copy.isEnabled = !lastTranscript.isEmpty
        menu.addItem(copy)
        menu.addItem(item("Edit vocabulary…", #selector(editVocabulary)))
        menu.addItem(item("Open log", #selector(openLog)))
        let login = item("Launch at login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        if !hotkey.isInstalled {
            menu.addItem(item("Grant Accessibility…", #selector(openAccessibility)))
        }
        menu.addItem(.separator())
        menu.addItem(item("Quit Utter", #selector(quit)))
        statusItem.menu = menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.target = self
        return entry
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.isEnabled = false
        return entry
    }

    @objc private func toggleCleanup() {
        Settings.cleanup.toggle()
        rebuildMenu()
    }

    @objc private func cancelDictation() {
        dismissFromPill()
    }

    @objc private func toggleKeepMicWarm() {
        Settings.keepMicWarm.toggle()
        recorder.keepWarm = Settings.keepMicWarm ? 60 : 0
        if !Settings.keepMicWarm { recorder.releaseMicrophone() }
        rebuildMenu()
    }

    @objc private func togglePromptMode() {
        setPromptMode(!Settings.promptMode)
    }

    @objc private func choosePromptModel(_ sender: NSMenuItem) {
        Settings.promptModel = sender.representedObject as? String ?? "sonnet"
        rebuildMenu()
    }

    @objc private func chooseHotkey(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let key = Hotkey(rawValue: raw) else { return }
        Settings.hotkey = key
        hotkey.reset()
        rebuildMenu()
    }

    @objc private func chooseLanguage(_ sender: NSMenuItem) {
        Settings.language = sender.representedObject as? String ?? ""
        rebuildMenu()
    }

    @objc private func copyLast() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastTranscript, forType: .string)
    }

    @objc private func editVocabulary() {
        seedDictionary()
        NSWorkspace.shared.open(dictionaryURL)
    }

    @objc private func openLog() {
        NSWorkspace.shared.open(logURL)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            log("launch at login failed: \(error.localizedDescription)")
            overlay.flash("Couldn't change launch at login")
        }
        rebuildMenu()
    }

    @objc private func openAccessibility() {
        ensureAccessibility(prompt: true)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func seedDictionary() {
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        guard !FileManager.default.fileExists(atPath: dictionaryURL.path) else { return }
        let seed = """
        # One word or phrase per line. Utter uses these to spell names and jargon correctly.
        Claude
        Claude Code
        Anthropic
        """
        try? seed.write(to: dictionaryURL, atomically: true, encoding: .utf8)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
