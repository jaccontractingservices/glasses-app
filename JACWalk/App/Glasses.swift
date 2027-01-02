import MWDATCamera
import MWDATCore
import MWDATInputs
import UIKit

@MainActor
final class Glasses: ObservableObject {
    @Published private(set) var status = "Glasses not connected"
    @Published private(set) var ready = false
    @Published private(set) var registered = false
    @Published private(set) var buttonReady = false
    @Published private(set) var taking = false
    /// What the glasses reported, for testing the button.
    @Published private(set) var lastPress = ""
    var onButton: (() -> Void)?
    /// Times and states only, so a picture that did not arrive can be explained later.
    private(set) var log: [String] = []
    func say(_ t: String) { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; log.append(f.string(from: Date()) + " " + String(t.prefix(90))); if log.count > 40 { log.remove(at: 8) } }
    func clearLog() { log = [] }

    private var selector: AutoDeviceSelector?
    private var session: DeviceSession?
    private var inputs: Inputs?
    private var tasks: [Task<Void, Never>] = []
    private var inputTask: Task<Void, Never>?
    private let sessionTokens = ListenerTokenBag()
    private var tries = 0

    init() {
        registered = Wearables.shared.registrationState == .registered
        Task { [weak self] in
            for await s in Wearables.shared.registrationStateStream() {
                guard let self else { return }
                let was = self.registered
                self.registered = s == .registered
                if self.registered, !was, self.selector != nil { self.stop(); self.start() }
            }
        }
    }
    func connect() { Task { do { try await Wearables.shared.startRegistration() } catch { status = "Meta AI: \(error.localizedDescription)" } } }

    /// Ask for the camera before the walkthrough, because it opens Meta AI the first time.
    func askCamera() async -> Bool {
        do {
            if try await Wearables.shared.checkPermissionStatus(.camera) == .granted { return true }
            return try await Wearables.shared.requestPermission(.camera) == .granted
        } catch { status = "Camera permission: \(error.localizedDescription)"; return false }
    }

    /// What the phone knows about the glasses right now, for the log.
    func look() {
        let ids = Wearables.shared.devices
        if ids.isEmpty { say("no glasses in Meta's list"); return }
        for id in ids {
            guard let d = Wearables.shared.deviceForIdentifier(id) else { say("glasses without details"); continue }
            let kind: String = String(describing: d.deviceType())
            let link: String = String(describing: d.linkState)
            let fit: String = String(describing: d.compatibility())
            let worn: String = String(describing: d.donState)
            say(kind + " link " + link)
            say(fit + " worn " + worn)
        }
    }
    /// Waits until the camera can be used.
    func wait(_ seconds: Double) async -> Bool {
        if selector == nil { start() }
        for _ in 0..<Int(seconds * 10) where !ready { try? await Task.sleep(for: .milliseconds(100)) }
        return ready
    }
    func start() {
        guard registered, selector == nil else { return }
        status = "Looking for your glasses…"
        let s = AutoDeviceSelector(wearables: Wearables.shared)
        selector = s
        tries = 0
        tasks.append(Task { [weak self] in
            for await d in s.activeDeviceStream() {
                guard let self else { return }
                self.say(d == nil ? "no active glasses" : "glasses active")
                if d == nil { self.status = "Put the glasses on"; continue }
                if self.session == nil { await self.open(s) }
            }
        })
    }
    func stop() {
        tasks.forEach { $0.cancel() }; tasks = []
        inputTask?.cancel(); inputTask = nil; inputs = nil
        sessionTokens.clear()
        session?.stop(); session = nil; selector = nil
        ready = false; buttonReady = false; status = "Glasses not connected"
    }

    private func open(_ s: AutoDeviceSelector) async {
        guard session == nil, selector === s else { return }
        do {
            let n = try Wearables.shared.createSession(deviceSelector: s)
            session = n
            n.statePublisher.listen { [weak self] (st: DeviceSessionState) in Task { @MainActor in self?.changed(st, n) } }.store(in: sessionTokens)
            n.errorPublisher.listen { [weak self] (e: DeviceSessionError) in
                Task { @MainActor in
                    self?.status = e.localizedDescription; self?.say("session error \(e)")
                    if e == .datAppOnTheGlassesUpdateRequired { try? await Wearables.shared.openDATGlassesAppUpdate() }
                }
            }.store(in: sessionTokens)
            try n.start()
        } catch { status = error.localizedDescription; say("session failed \(error)"); session = nil; sessionTokens.clear(); again(s) }
    }
    private func again(_ s: AutoDeviceSelector) {
        tries += 1
        let wait = min(30, 3 * tries)
        Task { try? await Task.sleep(for: .seconds(wait)); if session == nil, selector === s { await open(s) } }
    }
    private func changed(_ st: DeviceSessionState, _ n: DeviceSession) {
        guard n === session else { return }
        say("session \(st)")
        switch st {
        case .started: ready = true; tries = 0; status = "Glasses ready"; listen(n)
        case .paused:
            status = "Glasses paused. Tap the side to resume."
            // Meta: the button goes quiet after a pause unless it is asked for again
            if inputs != nil { inputTask?.cancel(); inputTask = nil; inputs = nil; buttonReady = false; try? n.removeInputs() }
        case .stopped:
            ready = false; buttonReady = false; inputTask?.cancel(); inputTask = nil; inputs = nil; session = nil; sessionTokens.clear()
            status = "Reconnecting to the glasses…"
            if let s = selector { again(s) }
        default: break
        }
    }
    private func listen(_ n: DeviceSession) {
        guard inputs == nil else { return }
        do {
            // all three are asked for because Meta's own sample saw the button go quiet when it was alone
            guard let i = try n.addInputs(configuration: InputsConfiguration(sources: [.captouch, .captureButton, .actionButton], consumeBack: true)) else { lastPress = "These glasses do not share their button"; say("button not offered"); return }
            inputs = i
            i.statePublisher.listen { [weak self] st in Task { @MainActor in self?.say("button \(st)"); self?.buttonReady = "\(st)".lowercased() == "active" } }.store(in: sessionTokens)
            i.errorPublisher.listen { [weak self] e in Task { @MainActor in self?.say("button error \(e)"); self?.buttonReady = false; self?.lastPress = "Button: \(e)" } }.store(in: sessionTokens)
            inputTask = Task { [weak self] in
                for await e in i.events {
                    guard let self else { return }
                    self.lastPress = "\(e)"; self.say("pressed \(e)")
                    if case .capture(let p, _, _) = e, p != .hold { self.onButton?() }
                }
            }
        } catch { lastPress = "Button: \(error)"; say("button failed \(error)") }
    }

    /// Camera on, one picture, camera off. While the camera is on a press pauses the glasses, so it is off the rest of the time.
    func takePhoto() async -> Data? {
        guard let session, session.state == .started, !taking else { return nil }
        taking = true
        defer { taking = false }
        let tokens = ListenerTokenBag(), box = Box()
        do {
            guard let camera = try session.addCamera(config: StreamConfiguration(videoCodec: .hvc1, resolution: .medium, frameRate: 15)) else { return nil }
            defer { tokens.clear(); camera.stop() }
            let stream = camera.stream
            stream.videoFramePublisher.listen { f in
                let im = f.makeUIImage()
                Task { @MainActor in box.frames += 1; if let im { box.last = im } }
            }.store(in: tokens)
            stream.photoDataPublisher.listen { p in let d = p.data; Task { @MainActor in box.photo = d } }.store(in: tokens)
            stream.errorPublisher.listen { e in Task { @MainActor in box.error = "\(e)" } }.store(in: tokens)
            stream.start()
            let began = Date()
            for _ in 0..<120 where box.frames < 4 && box.error == nil { try? await Task.sleep(for: .milliseconds(100)) }
            say("camera \(box.frames) frames in \(Int(Date().timeIntervalSince(began) * 10))/10s \(box.error ?? "")")
            guard box.error == nil else { status = "The camera did not start."; return nil }
            if stream.capturePhoto(format: .jpeg) {
                for _ in 0..<110 where box.photo == nil && box.error == nil { try? await Task.sleep(for: .milliseconds(100)) }
            }
            say("photo \(box.photo?.count ?? 0) bytes \(box.error ?? "")")
            if let d = box.photo, let im = UIImage(data: d) { return Self.fit(im) }
            return box.last.flatMap(Self.fit)
        } catch { status = "Camera: \(error.localizedDescription)"; say("camera failed \(error)"); return nil }
    }
    @MainActor private final class Box { var frames = 0; var last: UIImage?; var photo: Data?; var error: String? }
    static func fit(_ im: UIImage) -> Data? {
        let w = im.size.width * im.scale, h = im.size.height * im.scale, k = min(1, 1600 / max(w, h)), f = UIGraphicsImageRendererFormat()
        f.scale = 1
        let s = CGSize(width: w * k, height: h * k)
        return UIGraphicsImageRenderer(size: s, format: f).image { _ in im.draw(in: CGRect(origin: .zero, size: s)) }.jpegData(compressionQuality: 0.82)
    }
}
