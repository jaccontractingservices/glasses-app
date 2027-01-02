import Foundation

/// Every note and photo is written to the phone first, then sent in order. Nothing is removed until JAC App has it.
@MainActor
final class Outbox: ObservableObject {
    struct Item: Codable, Identifiable {
        var id: String, estimate: String, kind: String, text: String, at: Double
        var log: String?, problem: String?
    }
    @Published private(set) var waiting: [Item] = []
    @Published var problem: String?
    /// What JAC App did with the last item.
    var onSent: ((Item, String, Bool) -> Void)?
    var onStuck: (() -> Void)?
    private var working = false, slow = 5
    private let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("outbox")

    init() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: list), let l = try? JSONDecoder().decode([Item].self, from: d) { waiting = l }
    }
    private var list: URL { dir.appendingPathComponent("list.json") }
    private func photo(_ id: String) -> URL { dir.appendingPathComponent(id + ".jpg") }
    private func save() { try? JSONEncoder().encode(waiting).write(to: list, options: .atomic) }

    /// The whole conversation of one visit. It leaves the phone's storage as soon as the notes are written.
    func visit(_ text: String, log: String, estimate: String) { add(Item(id: UUID().uuidString, estimate: estimate, kind: "visit", text: text, at: Date().timeIntervalSince1970 * 1000, log: log)) }
    func photo(_ jpeg: Data, at: Date = Date(), estimate: String) throws {
        let i = Item(id: UUID().uuidString, estimate: estimate, kind: "photo", text: "", at: at.timeIntervalSince1970 * 1000)
        try jpeg.write(to: photo(i.id), options: .atomic)
        add(i)
    }
    private func add(_ i: Item) { waiting.append(i); save(); Task { await send() } }

    func send() async {
        guard !working else { return }
        working = true
        defer { working = false }
        while let item = waiting.first(where: { $0.problem == nil }) {
            var args: [String: Any] = ["id": item.estimate, "n": item.id, "at": item.at]
            if item.kind != "photo" { args["text"] = item.text; args["log"] = item.log ?? "" } else {
                guard let d = try? Data(contentsOf: photo(item.id)) else { remove(item); continue }
                args["b"] = d.base64EncodedString()
            }
            let o = await Page.shared.run(item.kind == "photo" ? "photo" : "visit", args)
            if o["ok"] != nil {
                problem = nil; slow = 5
                remove(item)
                onSent?(item, (o["did"] as? [String])?.joined(separator: ", ") ?? (o["service"] as? String) ?? "", o["none"] != nil)
                continue
            }
            let why = o["error"] as? String ?? "No signal. It will send by itself.", code = (o["status"] as? NSNumber)?.intValue ?? 0
            problem = why
            onStuck?()
            // these never fix themselves: keep the item on the phone and move on to the next
            if [400, 404, 413, 415].contains(code), let i = waiting.firstIndex(where: { $0.id == item.id }) { waiting[i].problem = why; save(); continue }
            slow = min(slow * 2, 120)
            try? await Task.sleep(for: .seconds(slow))
        }
    }
    private func remove(_ i: Item) {
        waiting.removeAll { $0.id == i.id }
        save()
        try? FileManager.default.removeItem(at: photo(i.id))
    }
    func retryAll() { for i in waiting.indices { waiting[i].problem = nil }; save(); Task { await send() } }
}

/// Her private JAC App link.
enum Key {
    private static let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "jacwalk", kSecAttrAccount as String: "key"]
    static func load() -> String {
        var q = q; q[kSecReturnData as String] = true
        var o: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &o) == errSecSuccess, let d = o as? Data else { return "" }
        return String(data: d, encoding: .utf8) ?? ""
    }
    @discardableResult static func save(_ s: String) -> Bool {
        SecItemDelete(q as CFDictionary)
        var q = q
        q[kSecValueData as String] = Data(s.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}
