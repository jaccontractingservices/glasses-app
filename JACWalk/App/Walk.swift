import SwiftUI

struct Estimate: Hashable { var id, client: String }

@MainActor
final class Walk: ObservableObject {
    @Published var error = ""
    /// What came out of the last visit, until she taps OK.
    @Published var result = ""
    @Published private(set) var current: Estimate?
    @Published private(set) var logic = NoteLogic()
    @Published private(set) var live = ""
    @Published private(set) var problem = ""
    @Published private(set) var busy = ""
    @Published private(set) var photosWaiting = 0
    @Published private(set) var pictures = 0
    let box = Outbox(), glasses = Glasses(), roll = Roll()
    private let ear = Listener()
    private var began = Date(), lastPress = Date.distantPast
    private let store = UserDefaults.standard
    /// The last thing heard, so she can see it is working.
    var heardLast: String { live.isEmpty ? String(logic.draft.suffix(140)) : String(live.suffix(140)) }

    init() {
        box.onSent = { [weak self] i, did, none in
            guard let self else { return }
            if i.kind == "photo" { self.pictures += 1; return }
            self.result = none ? "Nothing about the job was heard, so no notes were added." : did.isEmpty ? "Notes organized. See Walkthrough notes." : "Notes organized. Filled in: \(did)."
        }
        ear.onPartial = { [weak self] t in self?.live = t }
        ear.onHeard = { [weak self] t in self?.heard(t) }
        ear.onProblem = { [weak self] t in self?.problem = t }
        glasses.onButton = { [weak self] in self?.picture() }
        roll.onPhoto = { [weak self] d, at, e in (try? self?.box.photo(d, at: at, estimate: e)) != nil }
        // a visit that was not finished when the app closed
        if let d = store.string(forKey: "draft"), !d.isEmpty, let e = store.string(forKey: "draftFor") { box.visit(d, log: "app closed during the visit", estimate: e); store.removeObject(forKey: "draft") }
        if let e = store.string(forKey: "openFor") { let f = Date(timeIntervalSince1970: store.double(forKey: "openFrom")); roll.visited(e, from: f, to: min(Date(), f.addingTimeInterval(4 * 3600))); store.removeObject(forKey: "openFor") }
    }

    func begin(_ e: Estimate) async {
        guard current == nil, busy.isEmpty else { return }
        error = ""; result = ""; problem = ""
        busy = "Getting ready to listen…"
        defer { busy = "" }
        guard await Listener.allowed() else { error = "Allow Microphone and Speech Recognition for JAC App in iPhone Settings."; return }
        let roll = await Roll.ask()
        glasses.clearLog()
        if glasses.registered { let ok = await glasses.askCamera(); glasses.say("camera permission \(ok)") } else { glasses.say("glasses not registered") }
        logic = NoteLogic(); live = ""; pictures = 0
        // it listens the whole visit; the conversation is organized at the end
        logic.set(on: true)
        do { try await ear.start() } catch { self.error = error.localizedDescription; return }
        current = e; began = Date()
        // in a pocket the screen goes dark by itself but the app keeps working, so pictures go up right away
        UIApplication.shared.isIdleTimerDisabled = true
        UIDevice.current.isProximityMonitoringEnabled = true
        store.set(e.id, forKey: "openFor"); store.set(began.timeIntervalSince1970, forKey: "openFrom")
        glasses.say("mic \(Listener.input), \(ear.about)")
        if Listener.useGlasses, !roll { problem = "To add pictures: iPhone Settings > Apps > JAC App > Photos > Full Access." }
        glasses.say("photos \(roll ? "allowed" : "not allowed")")
        Tone.listening()
        glasses.start()
    }
    func end() {
        guard let e = current, busy.isEmpty else { return }
        busy = "Finishing the last words…"
        Task {
            UIApplication.shared.isIdleTimerDisabled = false
            UIDevice.current.isProximityMonitoringEnabled = false
            await ear.stop()
            for _ in 0..<200 where photosWaiting > 0 { try? await Task.sleep(for: .milliseconds(100)) }
            if !live.isEmpty { heard(live) }
            glasses.say("mic at the end \(ear.about)")
            glasses.stop()
            let talk = logic.draft
            box.visit(talk, log: glasses.log.joined(separator: " | "), estimate: e.id)
            roll.visited(e.id, from: began.addingTimeInterval(-5), to: Date())
            ["draft", "draftFor", "openFor"].forEach(store.removeObject)
            logic = NoteLogic(); live = ""; photosWaiting = 0; current = nil; busy = ""
            Tone.saved()
        }
    }

    private func heard(_ t: String) {
        live = ""
        let r = logic.hear(t)
        // saved on the phone as she talks, so a closed app loses nothing
        store.set(logic.draft, forKey: "draft"); store.set(current?.id, forKey: "draftFor")
        if r.photo { picture() }
    }
    func toggleNotes() {
        if logic.mode == .on { logic.set(on: false); live = "" } else { logic.set(on: true); Tone.listening() }
    }
    func switchMic() { Listener.usePhone.toggle(); objectWillChange.send() }
    var micName: String { Listener.clipOn != nil ? "clip-on microphone" : Listener.usePhone ? "iPhone" : "glasses" }

    /// Presses are counted, so a second one while the camera is busy still gets its picture.
    func picture() {
        guard let e = current, Date().timeIntervalSince(lastPress) > 1.2 else { return }
        lastPress = Date()
        // not connected as a camera: a press still makes a normal Meta AI picture, and that one is added later
        guard glasses.ready else { problem = "Press the button on the glasses. That picture is added when Meta AI brings it to your phone."; Tone.problem(); glasses.say("picture asked, glasses not ready"); return }
        photosWaiting += 1
        Tone.hold()
        guard photosWaiting == 1 else { return }
        Task {
            await ear.lend()
            glasses.say("mic for the picture \(Listener.input)")
            while photosWaiting > 0, current?.id == e.id {
                var d = await glasses.takePhoto()
                if d == nil, glasses.ready { try? await Task.sleep(for: .seconds(1)); d = await glasses.takePhoto() }
                if let d {
                    do { try box.photo(d, estimate: e.id); roll.took(Date()); problem = ""; Tone.photo() } catch { problem = "Could not save the picture. Is the phone full?"; Tone.problem() }
                } else { problem = "That picture did not come through. Take it again."; Tone.problem() }
                photosWaiting = max(0, photosWaiting - 1)
            }
            ear.takeBack()
            try? await Task.sleep(for: .seconds(2))
            glasses.say("mic after the picture \(Listener.input)")
        }
    }
}
