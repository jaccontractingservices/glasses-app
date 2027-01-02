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
    private let deep = Color(red: 0.059, green: 0.239, blue: 0.275)

    var body: some View {
        if ready { app } else { setup }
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
            } else if !box.waiting.isEmpty {
                HStack { Text("\(box.waiting.count) still saving to your estimate").font(.subheadline); Spacer(); Button("Try now") { box.retryAll() } }.padding(12)
            }
            PageView().ignoresSafeArea(edges: .bottom)
        }
        .background(deep.ignoresSafeArea())
        .onAppear {
            page.onStart = { e in if glasses.registered { Task { await walk.begin(e) } } else { asking = e } }
            page.onReady = { Task { await box.send() } }
            page.open()
        }
        .alert("Connect your glasses first", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } })) {
            Button("Connect glasses") { glasses.connect() }
            Button("Start without glasses") { if let e = asking { Task { await walk.begin(e) } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This opens Meta AI once so you can allow JAC App. Then tap Start walkthrough again.") }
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
        let n: Int = walk.photosWaiting
        if n == 1 { return "Taking 1 picture. Hold still." }
        if n > 1 { return "Taking \(n) pictures. Hold still." }
        if !walk.problem.isEmpty { return walk.problem }
        if let l = walk.lines.first { return l.text }
        return glasses.ready ? "Glasses ready" : glasses.status
    }
    private var gear: String {
        if !glasses.ready { return glasses.status }
        return glasses.buttonReady ? "Glasses and button ready" : "Glasses ready, button not reported yet"
    }
    private var unsent: String {
        let why: String = box.problem ?? "Sending…"
        return "\(box.waiting.count) saved on this phone. \(why)"
    }
    private var heard: String {
        let parts: [String] = [walk.logic.draft, walk.live]
        return parts.filter { !$0.isEmpty }.joined(separator: ". ")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(on ? "Listening" : "Paused", systemImage: on ? "mic.fill" : "mic.slash").font(.headline)
                Text(estimate.client).lineLimit(1).opacity(0.8)
                Spacer()
                Button { details.toggle() } label: { Image(systemName: details ? "chevron.up" : "chevron.down").frame(width: 44, height: 32) }.accessibilityLabel("Details")
            }
            Text(status).font(.subheadline).lineLimit(2)
            if details {
                Text(gear).font(.caption)
                if !glasses.lastPress.isEmpty { Text(glasses.lastPress).font(.caption).lineLimit(2) }
                if !box.waiting.isEmpty { Text(unsent).font(.caption) }
                if !heard.isEmpty { Text(heard).font(.caption).lineLimit(5) }
            }
            HStack {
                Button { walk.toggleNotes() } label: { Text(on ? "Pause" : "Listen").frame(maxWidth: .infinity, minHeight: 36) }.buttonStyle(.bordered)
                Button { walk.picture() } label: { Text("Picture").frame(maxWidth: .infinity, minHeight: 36) }.buttonStyle(.bordered).disabled(!glasses.ready)
                Button { walk.end() } label: { Text("Finish").frame(maxWidth: .infinity, minHeight: 36) }.buttonStyle(.borderedProminent)
            }
        }.padding(12).foregroundStyle(.white).tint(.orange)
    }
}
