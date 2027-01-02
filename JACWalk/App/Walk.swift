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
    private let ear = Listener(), voice = Voice()
    /// Still to ask before she leaves.
    @Published private(set) var questions: [String] = []
    @Published private(set) var checked = false
    private var lastCheck = Date.distantPast, told: Set<String> = []
    private var began = Date(), lastPress = Date.distantPast
    private let store = UserDefaults.standard
    /// The last thing heard, so she can see it is working.
    var heardLast: String { live.isEmpty ? String(logic.draft.suffix(140)) : String(live.suffix(140)) }

    init() {
        box.onSent = { [weak self] i, did, none in
            guard let self else { return }
            if i.kind == "photo" {
                // only now is it really in the estimate
                if self.current?.id == i.estimate { self.pictures += 1; self.problem = ""; self.voice.say("Picture saved.") }
                return
            }
            var out: String = "Notes organized. See Walkthrough notes."
            if none { out = "Nothing about the job was heard, so no notes were added." }
            else if !did.isEmpty { out = "Notes organized. Filled in: " + did + "." }
            if self.pictures == 1 { out += " 1 picture saved." }
            if self.pictures > 1 { out += " \(self.pictures) pictures saved." }
            self.result = out
        }
        box.onStuck = { [weak self] in self?.stuck() }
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
        logic = NoteLogic(); live = ""; pictures = 0; questions = []; checked = false; lastCheck = .distantPast; told = []
        // it listens the whole visit; the conversation is organized at the end
        logic.set(on: true)
        // the camera connects before the glasses' microphone starts, because the microphone can get in its way
        var camera = false
        if glasses.registered { busy = "Connecting to your glasses…"; camera = await glasses.wait(12); glasses.look(); glasses.say("camera ready \(camera)") }
        busy = "Getting ready to listen…"
        do { try await ear.start() } catch { self.error = error.localizedDescription; return }
        current = e; began = Date()
        // in a pocket the screen goes dark by itself but the app keeps working, so pictures go up right away
        UIApplication.shared.isIdleTimerDisabled = true
        UIDevice.current.isProximityMonitoringEnabled = true
        store.set(e.id, forKey: "openFor"); store.set(began.timeIntervalSince1970, forKey: "openFrom")
        glasses.say("mic \(Listener.input), \(ear.about)")
        if Listener.useGlasses, !roll { problem = "To add pictures: iPhone Settings > Apps > JAC App > Photos > Full Access." }
        glasses.say("photos \(roll ? "allowed" : "not allowed")")
        // said out loud, so she never walks a whole visit without knowing
        voice.say(camera ? "Listening. Camera ready." : "Listening. But your glasses camera is not connected, so pictures will not save right away.")
        if !camera { problem = "Glasses camera not connected. Check Developer Mode in the Meta AI app." }
        Task { try? await Task.sleep(for: .seconds(8)); glasses.say("8 seconds later: camera ready \(glasses.ready)") }
    }
    /// Before she leaves: asks about what nobody talked about yet, and keeps listening to the answers.
    func check() {
        guard let e = current, busy.isEmpty else { return }
        lastCheck = Date()
        busy = "Checking what is missing…"
        Task {
            let talk = [logic.draft, live].filter { !$0.isEmpty }.joined(separator: ". ")
            let o = await Page.shared.run("ask", ["id": e.id, "text": talk])
            busy = ""; lastCheck = Date()
            guard current?.id == e.id else { return }
            checked = true
            let left = box.waiting.filter { $0.kind == "photo" && $0.estimate == e.id }.count
            var count: String
            if pictures == 0 { count = "No pictures are saved in this estimate. " }
            else if pictures == 1 { count = "1 picture is saved in this estimate. " }
            else { count = "\(pictures) pictures are saved in this estimate. " }
            if left == 1 { count += "1 more is on your phone, waiting for signal. " }
            if left > 1 { count += "\(left) more are on your phone, waiting for signal. " }
            count += "If you took more, take them again now. "
            guard let q = o["q"] as? [String] else { voice.say(count + "I could not check for missing questions. Tap Finish when you are done."); return }
            questions = q
            if q.isEmpty { voice.say(count + "You have everything else. Tap Finish when you are done.") } else {
                let list: String = q.joined(separator: " ... ")
                voice.say(count + "Before you go. " + list)
            }
        }
    }
    /// The first tap asks what is missing, the second one ends the visit.
    func finish() { if checked || logic.draft.count < 15 { end() } else { check() } }
    func repeatQuestions() { voice.stop(); voice.say(questions.joined(separator: " ... ")) }
    func end() {
        guard let e = current, busy.isEmpty else { return }
        voice.stop()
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
            logic = NoteLogic(); live = ""; photosWaiting = 0; questions = []; checked = false; current = nil; busy = ""
            Tone.saved()
        }
    }

    private func heard(_ said: String) {
        live = ""
        // its own voice is not part of the visit
        let t = said.replacingOccurrences(of: #"(?i)\b(listening[.,]? camera ready|picture saved|that picture did not save|take it again)\b[.,]?"#, with: "", options: .regularExpression)
        let r = logic.hear(t)
        // saved on the phone as she talks, so a closed app loses nothing
        store.set(logic.draft, forKey: "draft"); store.set(current?.id, forKey: "draftFor")
        if r.photo { picture() }
        if NoteLogic.saysDone(t), Date().timeIntervalSince(lastCheck) > 90 { check() }
    }
    func toggleNotes() {
        if logic.mode == .on { logic.set(on: false); live = "" } else { logic.set(on: true); Tone.listening() }
    }
    /// A picture that cannot go up yet is said once, so she never wonders.
    func stuck() {
        guard current != nil, let i = box.waiting.first(where: { $0.kind == "photo" }), box.problem != nil, !told.contains(i.id) else { return }
        told.insert(i.id)
        voice.say("No signal. That picture is safe on your phone and will upload later.")
    }
    func switchMic() { Listener.usePhone.toggle(); objectWillChange.send() }
    var micName: String { Listener.clipOn != nil ? "clip-on microphone" : Listener.usePhone ? "iPhone" : "glasses" }

    /// Presses are counted, so a second one while the camera is busy still gets its picture.
    func picture() {
        guard let e = current, Date().timeIntervalSince(lastPress) > 1.2 else { return }
        lastPress = Date()
        // not connected as a camera: a press still makes a normal Meta AI picture, and that one is added later
        photosWaiting += 1
        Tone.hold()
        guard photosWaiting == 1 else { return }
        Task {
            await ear.lend()
            glasses.say("mic for the picture \(Listener.input)")
            // with the microphone out of the way the camera gets one more chance to connect
            if !glasses.ready { let ok = await glasses.wait(12); glasses.look(); glasses.say("camera for the picture \(ok)") }
            while photosWaiting > 0, current?.id == e.id {
                var d = await glasses.takePhoto()
                if d == nil, glasses.ready { try? await Task.sleep(for: .seconds(1)); d = await glasses.takePhoto() }
                if let d {
                    do { try box.photo(d, estimate: e.id); roll.took(Date()); problem = ""; Tone.photo(); let copy = await Roll.keep(d); glasses.say("copy in Photos \(copy)") } catch { problem = "Could not save the picture. Is the phone full?"; Tone.problem() }
                } else { problem = "That picture did not save. Take it again."; Tone.problem(); voice.say("That picture did not save. Take it again.") }
                photosWaiting = max(0, photosWaiting - 1)
            }
            ear.takeBack()
            try? await Task.sleep(for: .seconds(2))
            glasses.say("mic after the picture \(Listener.input)")
        }
    }
}
