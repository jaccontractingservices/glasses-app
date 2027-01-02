import MWDATCore
import SwiftUI

@main
struct JACWalkApp: App {
    @StateObject private var walk: Walk
    init() {
        try? Wearables.configure()
        _walk = StateObject(wrappedValue: Walk())
    }
    var body: some Scene {
        WindowGroup {
            Home(walk: walk, glasses: walk.glasses, box: walk.box, page: .shared).tint(.teal)
                .onOpenURL { u in
                    if URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "metaWearablesAction" }) == true { Task { _ = try? await Wearables.shared.handleUrl(u) } }
                }
        }
    }
}

struct Home: View {
    @ObservedObject var walk: Walk
    @ObservedObject var glasses: Glasses
    @ObservedObject var box: Outbox
    @ObservedObject var page: Page
    @State private var ready = Page.link(Key.load()) != nil
    @State private var link = ""
    @State private var asking: Estimate?
    @State private var mics = false
    @Environment(\.scenePhase) private var phase
    private let deep = Color(red: 0.059, green: 0.239, blue: 0.275)

    var body: some View {
        if ready { app } else { setup }
    }
    private var saving: String {
        if box.waiting.contains(where: { $0.kind != "photo" }) { return box.problem ?? "Organizing your notes…" }
        return "\(box.waiting.count) still saving to your estimate"
    }
    private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("JAC App").font(.largeTitle.bold())
            Text("Paste your private JAC App link. You only do this once.")
            SecureField("https://app.jac-contracting…", text: $link).textFieldStyle(.roundedBorder)
            Button { if let u = Page.link(link), Key.save(u.absoluteString) { link = ""; ready = true } else { walk.error = "That is not your JAC App link. It has /p/ in it." } } label: { Text("Open JAC App").frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.borderedProminent)
            if !walk.error.isEmpty { Text(walk.error).foregroundStyle(.red) }
            Spacer()
        }.padding(24)
    }
    private var app: some View {
        VStack(spacing: 0) {
            if let e = walk.current { WalkBar(walk: walk, glasses: glasses, box: box, estimate: e) }
            else if !walk.error.isEmpty || !page.problem.isEmpty {
                HStack { Text(walk.error.isEmpty ? page.problem : walk.error).font(.subheadline); Spacer(); Button("OK") { walk.error = ""; if !page.problem.isEmpty { page.reload() } } }.padding(12).background(Color.orange.opacity(0.25))
            } else if !walk.busy.isEmpty {
                HStack { ProgressView().tint(.white); Text(walk.busy).font(.subheadline); Spacer() }.padding(12).foregroundStyle(.white)
            } else if !walk.result.isEmpty {
                HStack { Text(walk.result).font(.subheadline).lineLimit(4); Spacer(); Button("OK") { walk.result = "" } }.padding(12).background(Color.green.opacity(0.35)).foregroundStyle(.white)
            } else if !box.waiting.isEmpty {
                HStack { Text(saving).font(.subheadline); Spacer(); Button("Try now") { box.retryAll() } }.padding(12).foregroundStyle(.white)
            }
            PageView().ignoresSafeArea(edges: .bottom)
        }
        .background(deep.ignoresSafeArea())
        .onAppear {
            page.onStart = { e in if glasses.registered { Task { await walk.begin(e) } } else { asking = e } }
            page.onMic = { mics = true }
            page.onReady = { Task { await box.send() } }
            page.open()
        }
        .onChange(of: phase) { _, p in if p == .active { Task { await walk.roll.look(); await box.send() } } }
        .confirmationDialog("Listen with", isPresented: $mics, titleVisibility: .visible) {
            Button("iPhone or clip-on microphone") { Listener.usePhone = true }
            Button("Glasses") { Listener.usePhone = false }
        }
        .alert("Connect your glasses first", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } })) {
            Button("Connect glasses") { glasses.connect() }
            Button("Start without glasses") { if let e = asking { Task { await walk.begin(e) } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This opens Meta AI once so you can allow JAC App. Then tap Start walkthrough again.") }
    }
}

/// What nobody has talked about yet.
struct Questions: View {
    let list: [String]
    let again: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Ask before you go").font(.subheadline.bold())
                Spacer()
                Button("Say again", action: again).font(.subheadline)
            }
            ForEach(list, id: \.self) { q in Text("• " + q).font(.subheadline) }
        }.padding(10).background(Color.white.opacity(0.12)).clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

/// Sits above the estimate during a walkthrough, so she can watch it fill in.
struct WalkBar: View {
    @ObservedObject var walk: Walk
    @ObservedObject var glasses: Glasses
    @ObservedObject var box: Outbox
    let estimate: Estimate
    @State private var details = false
    private var on: Bool { walk.logic.mode != .waiting }
    private var status: String {
        if !walk.busy.isEmpty { return walk.busy }
        let n: Int = walk.photosWaiting
        if n == 1 { return "Taking 1 picture. Hold still." }
        if n > 1 { return "Taking \(n) pictures. Hold still." }
        if !walk.problem.isEmpty { return walk.problem }
        let h: String = walk.heardLast
        return h.isEmpty ? "Just talk. The notes are written when you tap Finish." : "…" + h
    }
    private var gear: String {
        if !glasses.ready { return glasses.status }
        return glasses.buttonReady ? "Glasses and button ready" : "Glasses ready, button not reported yet"
    }
    private var counts: String { walk.pictures == 1 ? "1 picture saved" : "\(walk.pictures) pictures saved" }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(on ? "Listening" : "Paused", systemImage: on ? "mic.fill" : "mic.slash").font(.headline)
                Text(estimate.client).lineLimit(1).opacity(0.8)
                Spacer()
                Button { details.toggle() } label: { Image(systemName: details ? "chevron.up" : "chevron.down").frame(width: 44, height: 32) }.accessibilityLabel("Details")
            }
            Text(status).font(.subheadline).lineLimit(2)
            if !walk.questions.isEmpty { Questions(list: walk.questions) { walk.repeatQuestions() } }
            if details {
                Text(gear).font(.caption)
                if walk.pictures > 0 { Text(counts).font(.caption) }
                if !glasses.lastPress.isEmpty { Text(glasses.lastPress).font(.caption).lineLimit(2) }
                Text("Listening with the \(walk.micName)").font(.caption)
            }
            HStack {
                Button { walk.toggleNotes() } label: { Text(on ? "Pause" : "Listen").frame(maxWidth: .infinity, minHeight: 36) }.buttonStyle(.bordered)
                Button { walk.picture() } label: { Text("Picture").frame(maxWidth: .infinity, minHeight: 36) }.buttonStyle(.bordered).disabled(!glasses.ready)
                Button { walk.finish() } label: { Text("Finish").frame(maxWidth: .infinity, minHeight: 36) }.buttonStyle(.borderedProminent).disabled(!walk.busy.isEmpty)
            }
        }.padding(12).foregroundStyle(.white).tint(.orange)
    }
}
