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
            Home(walk: walk, glasses: walk.glasses, box: walk.box).tint(.teal)
                .onOpenURL { u in
                    let q = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []
                    if q.contains(where: { $0.name == "metaWearablesAction" }) { Task { _ = try? await Wearables.shared.handleUrl(u) } }
                    else if u.host == "start", let id = q.first(where: { $0.name == "id" })?.value {
                        Task { await walk.load(); if walk.current == nil, let e = walk.estimates.first(where: { $0.id == id }) { await walk.begin(e) } }
                    }
                }
        }
    }
}

struct Home: View {
    @ObservedObject var walk: Walk
    @ObservedObject var glasses: Glasses
    @ObservedObject var box: Outbox
    @State private var hasKey = !Key.load().isEmpty
    @State private var code = ""
    var body: some View {
        NavigationStack {
            if let e = walk.current { WalkView(walk: walk, glasses: glasses, box: box, estimate: e) } else { list }
        }
    }
    private var list: some View {
        List {
            if !hasKey {
                Section("Private code") {
                    SecureField("Paste your code", text: $code)
                    Button("Save") { let c = code.trimmingCharacters(in: .whitespacesAndNewlines); if c.count >= 32, Key.save(c) { hasKey = true; code = ""; Task { await walk.load() } } else { walk.error = "That code is too short or could not be saved." } }
                }
            }
            if !glasses.registered {
                Section { Button("Connect my glasses") { glasses.connect() } } footer: { Text("This opens Meta AI once so you can allow JAC Walk.") }
            }
            if !walk.error.isEmpty { Section { Text(walk.error).foregroundStyle(.red) } }
            if !box.waiting.isEmpty {
                Section { Text("\(box.waiting.count) waiting to send"); Button("Send now") { box.retryAll() } } footer: { Text(box.waiting.compactMap(\.problem).first ?? box.problem ?? "") }
            }
            Section("Which estimate are you walking?") {
                ForEach(walk.estimates) { e in
                    Button { Task { await walk.begin(e) } } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(e.client).font(.headline)
                            Text([e.practice ? "Practice" : "", e.addr].filter { !$0.isEmpty }.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary)
                        }.padding(.vertical, 6)
                    }.foregroundStyle(.primary)
                }
                if walk.estimates.isEmpty { Text("Open estimates from JAC App show up here. Pull down to refresh.").foregroundStyle(.secondary) }
            }
            if hasKey { Section { Button("Change the private code", role: .destructive) { hasKey = false } } }
        }
        .navigationTitle("JAC Walk")
        .refreshable { await walk.load() }
        .task { if hasKey { await walk.load() } }
    }
}

struct WalkView: View {
    @ObservedObject var walk: Walk
    @ObservedObject var glasses: Glasses
    @ObservedObject var box: Outbox
    let estimate: Estimate
    private var state: String { switch walk.logic.mode { case .waiting: "Paused. Tap Listen or say “Notes on”"; case .note: "Listening to your note"; case .on: "Listening" } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(estimate.client).font(.title.bold())
            VStack(alignment: .leading, spacing: 8) {
                Label(state, systemImage: walk.logic.mode == .waiting ? "mic" : "mic.fill").font(.title3.bold()).foregroundStyle(walk.logic.mode == .waiting ? Color.primary : Color.orange)
                let t = [walk.logic.draft, walk.live].filter { !$0.isEmpty }.joined(separator: ". ")
                if !t.isEmpty { Text(t).lineLimit(6) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
            Label(glasses.ready ? (glasses.buttonReady ? "Glasses and button ready" : "Glasses ready") : glasses.status, systemImage: "eyeglasses").font(.subheadline)
            if !glasses.lastPress.isEmpty { Text(glasses.lastPress).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            if walk.photosWaiting > 0 { Label("Taking \(walk.photosWaiting) picture\(walk.photosWaiting == 1 ? "" : "s"). Hold still.", systemImage: "camera") }
            if !box.waiting.isEmpty { Label("\(box.waiting.count) saved on this phone, sending", systemImage: "arrow.up.circle").font(.subheadline) }
            if !walk.problem.isEmpty || box.problem != nil { Text(walk.problem.isEmpty ? box.problem ?? "" : walk.problem).foregroundStyle(.red).font(.subheadline) }
            List(walk.lines) { l in Label(l.text, systemImage: l.photo ? "photo" : "text.bubble") }.listStyle(.plain)
            HStack {
                Button { walk.toggleNotes() } label: { Text(walk.logic.mode == .on ? "Pause" : "Listen").frame(maxWidth: .infinity, minHeight: 40) }.buttonStyle(.bordered)
                Button { walk.picture() } label: { Text("Picture").frame(maxWidth: .infinity, minHeight: 40) }.buttonStyle(.bordered).disabled(!glasses.ready)
            }
            Button { walk.end() } label: { Text("Finish walkthrough").frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.borderedProminent)
        }.padding()
    }
}
