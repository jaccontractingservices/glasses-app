import AVFoundation
import AudioToolbox
import Speech

/// Listens the whole walkthrough. iOS 26 has a recognizer made for long conversations; older
/// phones swap the short one, and sound goes to the next one from the same instant.
@MainActor
final class Listener: NSObject {
    /// Finished stretches of speech, in order.
    var onHeard: ((String) -> Void)?
    var onPartial: ((String) -> Void)?
    var onProblem: ((String) -> Void)?

    private final class Part {
        let request = SFSpeechAudioBufferRecognitionRequest()
        var task: SFSpeechRecognitionTask?
        /// what the recognizer already let go of, and what it is still working on
        var kept = "", now = "", closed = false, done = false
        var text: String { [kept, now].filter { !$0.isEmpty }.joined(separator: " ") }
        let began = Date()
    }
    /// Shared with the audio thread.
    private final class Tap: @unchecked Sendable {
        private let lock = NSLock()
        private var request: SFSpeechAudioBufferRecognitionRequest?
        private var recent: [AVAudioPCMBuffer] = []
        private var long: ((AVAudioPCMBuffer) -> Void)?
        func send(_ f: ((AVAudioPCMBuffer) -> Void)?) { lock.lock(); long = f; lock.unlock() }
        func swap(_ r: SFSpeechAudioBufferRecognitionRequest?, replay: Bool) {
            lock.lock(); defer { lock.unlock() }
            if replay, let r { recent.forEach { r.append($0) } } else { recent.removeAll() }
            request = r
        }
        func append(_ b: AVAudioPCMBuffer) {
            lock.lock(); defer { lock.unlock() }
            if let long { long(b); return }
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
    private var ear: Any?
    private var lent = false
    /// Three ways to listen. A small clip-on microphone plugged into the phone wins when it is there.
    /// The glasses' microphone and their camera cannot run together, so for a picture the iPhone
    /// listens for a few seconds and then the glasses take over again.
    static var usePhone: Bool { get { UserDefaults.standard.bool(forKey: "phoneMic") } set { UserDefaults.standard.set(newValue, forKey: "phoneMic") } }
    static var clipOn: AVAudioSessionPortDescription? { AVAudioSession.sharedInstance().availableInputs?.first { $0.portType == .usbAudio || $0.portType == .headsetMic } }
    static var useGlasses: Bool { !usePhone && clipOn == nil }
    /// For the short technical log. Never what was said.
    private(set) var about = ""
    static var input: String { AVAudioSession.sharedInstance().currentRoute.inputs.map { $0.portType.rawValue }.joined(separator: "+") }
    private(set) var lastSpeech = Date()
    static private(set) var lastRoute = Date()

    static func allowed() async -> Bool {
        let s = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        let m = await AVAudioApplication.requestRecordPermission()
        return s == .authorized && m
    }
    static var onGlasses: Bool { AVAudioSession.sharedInstance().currentRoute.inputs.contains { $0.portType == .bluetoothHFP } }

    func start() async throws {
        guard !running else { return }
        about = "short recognizer"
        if #available(iOS 26.0, *) {
            do {
                let e = try await LongEar.make()
                e.onText = { [weak self] t, final in
                    guard let self else { return }
                    self.lastSpeech = Date()
                    if final { self.onHeard?(t) } else { self.onPartial?(t) }
                }
                e.onEnd = { [weak self] why in self?.longEnded(why) }
                try await e.start()
                tap.send { e.feed($0) }
                ear = e; about = "long recognizer"
            } catch { ear = nil; about = "short recognizer, because \(error.localizedDescription)" }
        }
        do { try mic() } catch { tap.send(nil); if #available(iOS 26.0, *) { await (ear as? LongEar)?.finish() }; ear = nil; throw error }
        running = true
        if ear == nil { begin(replay: false) }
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
                guard self.ear == nil else { continue }
                if let p = self.parts.last, !p.closed, p.text.isEmpty, Date().timeIntervalSince(p.began) > 40 { self.rotate() }
                if let p = self.parts.last, !p.closed, Date().timeIntervalSince(p.began) > 50 { self.rotate() }
            }
        }
    }
    /// The long recognizer could not go on: the short one takes over, so nothing stops.
    private func longEnded(_ why: String) {
        guard running, ear != nil else { return }
        ear = nil; tap.send(nil); about += ", then short: \(why)"
        begin(replay: false)
    }
    /// Waits for the last words before it lets go.
    func stop() async {
        guard running else { return }
        engine.stop(); engine.inputNode.removeTap(onBus: 0)
        if #available(iOS 26.0, *), let e = ear as? LongEar { await e.finish() } else if let p = parts.last, !p.closed {
            p.closed = true; p.request.endAudio()
            for _ in 0..<25 where !p.done { try? await Task.sleep(for: .milliseconds(100)) }
            if !p.done { p.done = true; deliver() }
        }
        tap.send(nil); ear = nil
        running = false
        NotificationCenter.default.removeObserver(self)
        pause?.cancel(); clock?.cancel()
        parts.forEach { $0.task?.cancel() }; parts = []
        tap.swap(nil, replay: false)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func mic() throws {
        let s = AVAudioSession.sharedInstance()
        // the list of microphones is only complete once recording is allowed
        if s.category != .playAndRecord { try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker]) }
        if Self.useGlasses, !lent {
            if !(s.category == .playAndRecord && Self.onGlasses) {
                try s.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
                try s.setActive(true)
                if let g = s.availableInputs?.first(where: { $0.portType == .bluetoothHFP }) { try? s.setPreferredInput(g) }
            }
        } else {
            // no glasses sound at all: hands-free blocks their camera, and playing music-style makes pictures slow
            try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try? s.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try s.setActive(true)
            if let m = Self.clipOn ?? s.availableInputs?.first(where: { $0.portType == .builtInMic }) { try? s.setPreferredInput(m) }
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
    /// Lets go of the glasses' microphone so their camera can run. The iPhone keeps listening.
    func lend() async {
        guard running, Self.useGlasses, !lent else { return }
        lent = true
        engine.stop()
        restart()
        for _ in 0..<30 where Self.onGlasses { try? await Task.sleep(for: .milliseconds(100)) }
        // Meta: the sound has to be settled before the camera starts
        try? await Task.sleep(for: .milliseconds(700))
    }
    func takeBack() {
        guard lent else { return }
        lent = false
        guard running else { return }
        engine.stop()
        restart()
    }
    private func restart() {
        // sound from before and after can have different formats, so never mix them in one recognizer
        tap.clear()
        do { try mic(); if ear == nil { rotate() }; onProblem?("") } catch { onProblem?("The microphone stopped. Trying again.") }
    }

    private func begin(replay: Bool) {
        guard let recognizer, recognizer.isAvailable else { onProblem?("Dictation is not available right now."); retry(); return }
        let p = Part()
        p.request.shouldReportPartialResults = true
        p.request.addsPunctuation = true
        p.request.contextualStrings = Array((Self.words + Self.models).prefix(100))
        if recognizer.supportsOnDeviceRecognition { p.request.requiresOnDeviceRecognition = true }
        parts.append(p)
        p.task = recognizer.recognitionTask(with: p.request) { [weak self] r, e in
            let text = r?.bestTranscription.formattedString, final = r?.isFinal ?? false, failed = e != nil
            Task { @MainActor in self?.got(p, text, final: final, failed: failed) }
        }
        tap.swap(p.request, replay: replay)
    }
    /// Every builder model in Babcock Ranch, from JAC App, so their names are heard right.
    static var models: [String] = []
    nonisolated static let words = ["take a picture", "backsplash", "baseboards", "trim or doors", "closets", "no closets", "lanai", "shiplap", "limewash", "crown moulding", "Agreeable Gray", "Accessible Beige", "Alabaster", "Sea Salt", "Cashmere", "Emerald", "vinyl plank", "LVP", "square feet", "loft", "den", "Babcock Ranch"]
    private func retry() {
        Task { try? await Task.sleep(for: .seconds(1)); if running, parts.last?.closed ?? true { begin(replay: true) } }
    }

    private func got(_ p: Part, _ text: String?, final: Bool, failed: Bool) {
        guard !p.done else { return }
        if let text, !text.isEmpty {
            // some results come back shorter when the recognizer clears itself; keep what was already heard
            if text.count + 12 < p.now.count, !p.now.lowercased().hasPrefix(String(text.lowercased().prefix(6))) { p.kept = p.text }
            p.now = text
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

/// iOS 26: made for long conversations with more than one person, all on the phone.
@available(iOS 26.0, *)
@MainActor
final class LongEar {
    var onText: ((String, Bool) -> Void)?
    var onEnd: ((String) -> Void)?
    private let transcriber: SpeechTranscriber, analyzer: SpeechAnalyzer
    private let feeder: Feeder
    private let input: AsyncStream<AnalyzerInput>
    private var reading: Task<Void, Never>?
    private var ending = false

    /// Runs on the audio thread only.
    private final class Feeder: @unchecked Sendable {
        let format: AVAudioFormat, out: AsyncStream<AnalyzerInput>.Continuation
        private var converter: AVAudioConverter?
        init(_ f: AVAudioFormat, _ o: AsyncStream<AnalyzerInput>.Continuation) { format = f; out = o }
        func feed(_ b: AVAudioPCMBuffer) {
            if converter?.inputFormat != b.format { converter = AVAudioConverter(from: b.format, to: format); converter?.primeMethod = .none }
            guard let converter, b.frameLength > 0 else { return }
            let room = AVAudioFrameCount((Double(b.frameLength) * format.sampleRate / b.format.sampleRate).rounded(.up)) + 32
            guard let o = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
            var used = false, e: NSError?
            let s = converter.convert(to: o, error: &e) { _, st in
                if used { st.pointee = .noDataNow; return nil }
                used = true; st.pointee = .haveData; return b
            }
            if s != .error, o.frameLength > 0 { out.yield(AnalyzerInput(buffer: o)) }
        }
    }
    struct Unready: LocalizedError { let errorDescription: String? }

    static func make() async throws -> LongEar {
        guard SpeechTranscriber.isAvailable, let l = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else { throw Unready(errorDescription: "not on this iPhone") }
        let t = SpeechTranscriber(locale: l, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        // Apple's language file, once, the first time
        if let r = try await AssetInventory.assetInstallationRequest(supporting: [t]) { try await r.downloadAndInstall() }
        guard let f = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { throw Unready(errorDescription: "no audio format") }
        return LongEar(t, f)
    }
    private init(_ t: SpeechTranscriber, _ f: AVAudioFormat) {
        transcriber = t
        analyzer = SpeechAnalyzer(modules: [t])
        let (s, c) = AsyncStream<AnalyzerInput>.makeStream()
        input = s
        feeder = Feeder(f, c)
    }
    func start() async throws {
        let c = AnalysisContext()
        c.contextualStrings[.general] = Listener.words + Listener.models
        try? await analyzer.setContext(c)
        reading = Task { [weak self, transcriber] in
            var why = "ended"
            do {
                for try await r in transcriber.results {
                    let t = String(r.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { self?.onText?(t, r.isFinal) }
                }
            } catch { why = error.localizedDescription }
            if let self, !self.ending { self.onEnd?(why) }
        }
        try await analyzer.start(inputSequence: input)
    }
    nonisolated func feed(_ b: AVAudioPCMBuffer) { feeder.feed(b) }
    func finish() async {
        ending = true
        feeder.out.finish()
        let a = analyzer, r = reading
        // the last words, but never more than a few seconds
        let done = Task { try? await a.finalizeAndFinishThroughEndOfInput(); await r?.value }
        let late = Task { try? await Task.sleep(for: .seconds(8)); if !Task.isCancelled { await a.cancelAndFinishNow() } }
        await done.value
        late.cancel()
    }
}

/// Speaks to her, in the glasses while they are the microphone.
@MainActor
final class Voice {
    private let talker = AVSpeechSynthesizer()
    init() { talker.usesApplicationAudioSession = true }
    var speaking: Bool { talker.isSpeaking }
    func stop() { talker.stopSpeaking(at: .immediate) }
    func say(_ t: String) {
        Task {
            // right after a picture the glasses need a moment before they can play sound again
            if Listener.useGlasses { for _ in 0..<60 where !Listener.onGlasses { try? await Task.sleep(for: .milliseconds(100)) }; try? await Task.sleep(for: .milliseconds(300)) }
            let u = AVSpeechUtterance(string: t)
            u.voice = AVSpeechSynthesisVoice(language: "en-US")
            u.rate = 0.5
            talker.speak(u)
        }
    }
}

/// Short tones in the glasses.
@MainActor
enum Tone {
    private static var player: AVAudioPlayer?
    static func listening() { play([660, 990]) }
    static func saved() { play([1175, 1175]) }
    static func hold() { play([990]) }
    static func photo() { buzz(1); play([880, 1175, 1480]) }
    static func problem() { buzz(3); play([330, 220]) }
    /// The phone is in a pocket: one buzz is a saved picture, three is try again.
    private static func buzz(_ n: Int) { Task { for _ in 0..<n { AudioServicesPlaySystemSound(kSystemSoundID_Vibrate); try? await Task.sleep(for: .milliseconds(600)) } } }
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
