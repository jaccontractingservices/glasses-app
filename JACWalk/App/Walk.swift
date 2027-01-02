import SwiftUI

struct Estimate: Codable, Identifiable, Hashable { var id, client, addr: String; var practice: Bool; var services: [String]; var photos: Int }

@MainActor
final class Walk: ObservableObject {
    struct Line: Identifiable { let id = UUID(); let text: String; let photo: Bool }
    @Published var estimates: [Estimate] = []
    @Published var error = ""
    @Published private(set) var current: Estimate?
    @Published private(set) var logic = NoteLogic()
    @Published private(set) var live = ""
    @Published private(set) var lines: [Line] = []
    @Published private(set) var problem = ""
    @Published private(set) var photosWaiting = 0
    let box = Outbox(), glasses = Glasses()
    private let ear = Listener()
    private var clock: Task<Void, Never>?
    private var lastKept = Date(), draftBegan: Date?, toned = false, lastText = "", pieces = 0
    private let store = UserDefaults.standard

    init() {
        box.onSent = { [weak self] i, did, chat in
            // nothing about the job in the last piece: stop listening, she is talking with the client
            if chat { self?.justChat(i.id); return }
            if i.kind == "note", did.isEmpty { self?.add("Notes saved", false); return }
            self?.add(i.kind == "photo" ? "Picture saved" + (did.isEmpty ? "" : " under \(did)") : did.isEmpty ? "Note saved" : "Filled in: \(did)", i.kind == "photo")
        }
        ear.onPartial = { [weak self] t in self?.partial(t) }
        ear.onHeard = { [weak self] t in self?.heard(t) }
        ear.onProblem = { [weak self] t in self?.problem = t }
        glasses.onButton = { [weak self] in self?.picture() }
        // a note that was not finished when the app closed
        if let d = store.string(forKey: "draft"), !d.isEmpty, let e = store.string(forKey: "draftFor") { box.note(d, more: true, estimate: e); store.removeObject(forKey: "draft") }
        Task { await box.send() }
    }
    private func add(_ t: String, _ p: Bool) { lines.insert(Line(text: t, photo: p), at: 0); if lines.count > 60 { lines.removeLast() } }

    func load() async {
        do {
            let (d, r) = try await URLSession.shared.data(for: Outbox.request("/api/estimates"))
            let c = (r as? HTTPURLResponse)?.statusCode ?? 0
            guard c == 200 else { error = c == 401 ? "The private code is not right. Paste it again." : "JAC App did not answer (\(c))."; return }
            estimates = try JSONDecoder().decode([String: [Estimate]].self, from: d)["l"] ?? []
            error = ""
        } catch { self.error = "No connection to JAC App." }
    }

    func begin(_ e: Estimate) async {
        guard await Listener.allowed() else { error = "Allow Microphone and Speech Recognition for JAC Walk in iPhone Settings."; return }
        if glasses.registered { _ = await glasses.askCamera() }
        do { try ear.start() } catch { self.error = error.localizedDescription; return }
        current = e; lines = []; logic = NoteLogic(); live = ""; lastKept = Date()
        // it listens the whole visit; JAC App sorts out what is about the job
        logic.set(on: true)
        Tone.listening()
        UIApplication.shared.isIdleTimerDisabled = true
        glasses.start()
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                // quiet long enough, or talking a long time: send what there is and keep listening
                let quiet = Date().timeIntervalSince(max(self.lastKept, self.ear.lastSpeech))
                if self.logic.mode != .waiting, quiet > self.logic.quiet { self.flush() }
                else if self.logic.mode != .waiting, let b = self.draftBegan, Date().timeIntervalSince(b) > (self.logic.mode == .on ? 60 : 25) { self.flush(piece: true) }
            }
        }
    }
    func end() {
        flush()
        clock?.cancel(); ear.stop(); glasses.stop()
        current = nil; photosWaiting = 0
        UIApplication.shared.isIdleTimerDisabled = false
        Task { await box.send(); await load() }
    }

    private func partial(_ t: String) {
        if logic.mode == .waiting {
            // the words on screen only show once a note has started
            guard NoteLogic.hasWake(t) else { live = ""; return }
            if !toned { toned = true; Tone.listening() }
        }
        live = t
    }
    private func heard(_ t: String) {
        live = ""
        let was = logic.mode, r = logic.hear(t)
        if r.started, !toned { Tone.listening() }
        if r.started { pieces = 0 }
        toned = false
        if was != .waiting || r.started { lastKept = Date() }
        keepDraft()
        if r.photo { picture() }
        if r.finished { flush() }
    }
    private func keepDraft() {
        if logic.draft.isEmpty { draftBegan = nil; store.removeObject(forKey: "draft") } else {
            if draftBegan == nil { draftBegan = Date() }
            store.set(logic.draft, forKey: "draft"); store.set(current?.id, forKey: "draftFor")
        }
    }
    private func flush(piece: Bool = false) {
        let more = logic.mode == .on || pieces > 0, t = piece ? logic.takePiece() : logic.take()
        pieces = piece ? pieces + 1 : 0
        if let e = current, !t.isEmpty { box.note(t, more: more, estimate: e.id); lastText = t; if !piece, !more { Tone.saved() } }
        keepDraft()
    }
    private func justChat(_ id: String) {
        guard logic.mode == .note, pieces > 0 else { return }
        logic.close(); _ = logic.takePiece(); pieces = 0; live = ""; keepDraft()
    }
    func toggleNotes() {
        if logic.mode == .on { flush(); logic.set(on: false); live = "" } else { logic.set(on: true); lastKept = Date(); Tone.listening() }
    }

    /// Presses are counted, so a second one while the camera is busy still gets its picture.
    func picture() {
        guard let e = current else { return }
        photosWaiting += 1
        guard photosWaiting == 1 else { return }
        Task {
            while photosWaiting > 0, current?.id == e.id {
                let said = logic.draft.isEmpty ? lastText : logic.draft
                if let d = await glasses.takePhoto() {
                    do { try box.photo(d, said: said, estimate: e.id); Tone.photo() } catch { problem = "Could not save the picture. Is the phone full?"; Tone.problem() }
                } else { add("That picture did not come through. Take it again.", true); Tone.problem() }
                photosWaiting = max(0, photosWaiting - 1)
            }
        }
    }
}
