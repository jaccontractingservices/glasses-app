import AVFoundation
import Speech

/// Listens the whole walkthrough. The microphone never stops between notes; only the
/// recognizer is swapped, and sound goes to the next one from the same instant.
@MainActor
final class Listener: NSObject {
    /// Finished stretches of speech, in order.
    var onHeard: ((String) -> Void)?
    var onPartial: ((String) -> Void)?
    var onProblem: ((String) -> Void)?

    private final class Part {
        let request = SFSpeechAudioBufferRecognitionRequest()
        var task: SFSpeechRecognitionTask?
        var text = "", closed = false, done = false
        let began = Date()
    }
    /// Shared with the audio thread.
    private final class Tap: @unchecked Sendable {
        private let lock = NSLock()
        private var request: SFSpeechAudioBufferRecognitionRequest?
        private var recent: [AVAudioPCMBuffer] = []
        func swap(_ r: SFSpeechAudioBufferRecognitionRequest?, replay: Bool) {
            lock.lock(); defer { lock.unlock() }
            if replay, let r { recent.forEach { r.append($0) } } else { recent.removeAll() }
            request = r
        }
        func append(_ b: AVAudioPCMBuffer) {
            lock.lock(); defer { lock.unlock() }
            request?.append(b)
            recent.append(b)
            while recent.reduce(0, { $0 + Double($1.frameLength) / $1.format.sampleRate }) > 12 { recent.removeFirst() }
        }
        func clear() { lock.lock(); recent.removeAll(); lock.unlock() }
    }

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var engine = AVAudioEngine()
    private let tap = Tap()
    private var parts: [Part] = []
    private var running = false
    private var pause: Task<Void, Never>?
    private var clock: Task<Void, Never>?
    private var failures = 0
    private(set) var lastSpeech = Date()
    static private(set) var lastRoute = Date()

    static func allowed() async -> Bool {
        let s = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        let m = await AVAudioApplication.requestRecordPermission()
        return s == .authorized && m
    }
    static var onGlasses: Bool { AVAudioSession.sharedInstance().currentRoute.inputs.contains { $0.portType == .bluetoothHFP } }

    func start() throws {
        guard !running else { return }
        try mic()
        running = true
        begin(replay: false)
        let c = NotificationCenter.default
        c.addObserver(self, selector: #selector(route), name: .AVAudioEngineConfigurationChange, object: nil)
        c.addObserver(self, selector: #selector(route), name: AVAudioSession.interruptionNotification, object: nil)
        c.addObserver(self, selector: #selector(route), name: AVAudioSession.routeChangeNotification, object: nil)
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.running else { return }
                if !self.engine.isRunning { self.restart() }
                // the recognizer stops by itself after about a minute, so swap it during quiet before that
                if let p = self.parts.last, !p.closed, p.text.isEmpty, Date().timeIntervalSince(p.began) > 40 { self.rotate() }
                if let p = self.parts.last, !p.closed, Date().timeIntervalSince(p.began) > 50 { self.rotate() }
            }
        }
    }
    func stop() {
        running = false
        NotificationCenter.default.removeObserver(self)
        pause?.cancel(); clock?.cancel()
        parts.forEach { $0.task?.cancel() }; parts = []
        tap.swap(nil, replay: false)
        engine.stop(); engine.inputNode.removeTap(onBus: 0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func mic() throws {
        let s = AVAudioSession.sharedInstance()
        if !(s.category == .playAndRecord && Self.onGlasses) {
            try s.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try s.setActive(true)
            if let g = s.availableInputs?.first(where: { $0.portType == .bluetoothHFP }) { try? s.setPreferredInput(g) }
        }
        engine.inputNode.removeTap(onBus: 0)
        engine.reset()
        let f = engine.inputNode.outputFormat(forBus: 0)
        guard f.channelCount > 0, f.sampleRate > 0 else { throw NSError(domain: "mic", code: 1, userInfo: [NSLocalizedDescriptionKey: "The microphone is not ready."]) }
        Self.install(engine.inputNode, f, tap)
        engine.prepare()
        try engine.start()
    }
    private nonisolated static func install(_ n: AVAudioInputNode, _ f: AVAudioFormat, _ tap: Tap) {
        n.installTap(onBus: 0, bufferSize: 2048, format: f) { b, _ in tap.append(b) }
    }
    @objc private nonisolated func route(_ n: Notification) {
        Task { @MainActor in
            Self.lastRoute = Date()
            guard self.running else { return }
            try? await Task.sleep(for: .milliseconds(400))
            if self.running, !self.engine.isRunning { self.restart() }
        }
    }
    private func restart() {
        // sound from before and after can have different formats, so never mix them in one recognizer
        tap.clear()
        do { try mic(); rotate(); onProblem?("") } catch { onProblem?("The microphone stopped. Trying again.") }
    }

    private func begin(replay: Bool) {
        guard let recognizer, recognizer.isAvailable else { onProblem?("Dictation is not available right now."); retry(); return }
        let p = Part()
        p.request.shouldReportPartialResults = true
        p.request.addsPunctuation = true
        p.request.contextualStrings = ["Note", "Notes on", "Notes off", "take a picture", "backsplash", "baseboards", "lanai", "shiplap", "limewash", "crown moulding", "Alabaster", "Cashmere", "Emerald", "LVP", "loft", "den"]
        if recognizer.supportsOnDeviceRecognition { p.request.requiresOnDeviceRecognition = true }
        parts.append(p)
        p.task = recognizer.recognitionTask(with: p.request) { [weak self] r, e in
            let text = r?.bestTranscription.formattedString, final = r?.isFinal ?? false, failed = e != nil
            Task { @MainActor in self?.got(p, text, final: final, failed: failed) }
        }
        tap.swap(p.request, replay: replay)
    }
    private func retry() {
        Task { try? await Task.sleep(for: .seconds(1)); if running, parts.last?.closed ?? true { begin(replay: true) } }
    }

    private func got(_ p: Part, _ text: String?, final: Bool, failed: Bool) {
        guard !p.done else { return }
        if let text, !text.isEmpty {
            // some results come back shorter when the recognizer clears itself; keep what was already heard
            if text.count + 12 < p.text.count, !p.text.lowercased().hasPrefix(String(text.lowercased().prefix(6))) { p.text += " " + text } else { p.text = text }
            failures = 0
            if !p.closed {
                lastSpeech = Date()
                onPartial?(p.text)
                pause?.cancel()
                pause = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(1300))
                    if !Task.isCancelled { self?.rotate() }
                }
            }
        }
        guard final || failed else { return }
        p.done = true
        let wasOpen = !p.closed
        p.closed = true
        if wasOpen, running {
            if p.text.isEmpty, failed { failures += 1 }
            if failures > 3 { retry() } else { begin(replay: p.text.isEmpty && failed) }
        }
        deliver()
    }

    /// Start the next recognizer, then let the old one finish its last words.
    private func rotate() {
        guard running else { return }
        pause?.cancel()
        guard let p = parts.last, !p.closed else { begin(replay: false); return }
        p.closed = true
        begin(replay: false)
        p.request.endAudio()
        Task { try? await Task.sleep(for: .seconds(2.5)); if !p.done { p.done = true; p.task?.cancel(); deliver() } }
    }
    private func deliver() {
        while let p = parts.first, p.done {
            parts.removeFirst()
            if !p.text.isEmpty { onHeard?(p.text) }
        }
    }
}

/// Short tones in the glasses.
@MainActor
enum Tone {
    private static var player: AVAudioPlayer?
    static func listening() { play([660, 990]) }
    static func saved() { play([1175, 1175]) }
    static func photo() { play([880, 1175, 1480]) }
    static func problem() { play([330, 220]) }
    private static func play(_ f: [Double]) {
        let rate = 16000, n = 1500
        var d = Data("RIFF".utf8)
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        u32(36 + f.count * n * 2); d.append(contentsOf: "WAVEfmt ".utf8); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: "data".utf8); u32(f.count * n * 2)
        for h in f { for i in 0..<n { let env = min(1, Double(min(i, n - i)) / 160); withUnsafeBytes(of: Int16(sin(2 * .pi * h * Double(i) / Double(rate)) * 8000 * env).littleEndian) { d.append(contentsOf: $0) } } }
        player = try? AVAudioPlayer(data: d)
        player?.volume = 0.5
        player?.play()
    }
}
