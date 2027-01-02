import Foundation

/// Every note and photo is written to the phone first, then sent in order. Nothing is removed until JAC App has it.
@MainActor
final class Outbox: ObservableObject {
    struct Item: Codable, Identifiable {
        var id: String, estimate: String, kind: String, text: String, at: Double
        /// true when nobody said "Note" right before it, so small talk may be in it
        var more: Bool?, problem: String?
    }
    static let site = "https://walk.jac-contracting.workers.dev"
    @Published private(set) var waiting: [Item] = []
    @Published var problem: String?
    /// What JAC App did with the last item.
    var onSent: ((Item, String, Bool) -> Void)?
    private var working = false, slow = 5
    private let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("outbox")

    init() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: list), let l = try? JSONDecoder().decode([Item].self, from: d) { waiting = l }
    }
    private var list: URL { dir.appendingPathComponent("list.json") }
    private func photo(_ id: String) -> URL { dir.appendingPathComponent(id + ".jpg") }
    private func save() { try? JSONEncoder().encode(waiting).write(to: list, options: .atomic) }

    func note(_ text: String, more: Bool, estimate: String) { add(Item(id: UUID().uuidString, estimate: estimate, kind: "note", text: text, at: Date().timeIntervalSince1970 * 1000, more: more)) }
    private struct Body: Encodable { var text: String, more: Bool }
    func photo(_ jpeg: Data, said: String, estimate: String) throws {
        let i = Item(id: UUID().uuidString, estimate: estimate, kind: "photo", text: said, at: Date().timeIntervalSince1970 * 1000)
        try jpeg.write(to: photo(i.id), options: .atomic)
        add(i)
    }
    private func add(_ i: Item) { waiting.append(i); save(); Task { await send() } }

    static func request(_ path: String, _ items: [String: String] = [:]) -> URLRequest {
        var c = URLComponents(string: site + path)!
        if !items.isEmpty { c.queryItems = items.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var r = URLRequest(url: c.url!, timeoutInterval: 60)
        r.setValue("Bearer " + Key.load(), forHTTPHeaderField: "Authorization")
        return r
    }

    func send() async {
        guard !working else { return }
        working = true
        defer { working = false }
        while let item = waiting.first(where: { $0.problem == nil }) {
            var r = Self.request(item.kind == "note" ? "/api/note" : "/api/photo", ["id": item.estimate, "n": item.id, "at": String(Int(item.at))])
            r.httpMethod = "POST"
            if item.kind == "note" { r.httpBody = try? JSONEncoder().encode(Body(text: item.text, more: item.more ?? true)) } else {
                guard let d = try? Data(contentsOf: photo(item.id)) else { remove(item); continue }
                r.httpBody = d
                r.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
                r.setValue(String(item.text.suffix(200)).addingPercentEncoding(withAllowedCharacters: .alphanumerics), forHTTPHeaderField: "X-Said")
            }
            do {
                let (data, resp) = try await URLSession.shared.data(for: r)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                if code == 200 {
                    problem = nil; slow = 5
                    remove(item)
                    let did = (o["did"] as? [String])?.joined(separator: ", ") ?? (o["service"] as? String) ?? ""
                    onSent?(item, did, o["none"] != nil)
                    continue
                }
                let why = o["error"] as? String ?? "Error \(code)"
                problem = why
                // these never fix themselves: keep the item on the phone and move on to the next
                if [404, 413, 415].contains(code), let i = waiting.firstIndex(where: { $0.id == item.id }) { waiting[i].problem = why; save(); continue }
                if code == 401 { return }
                slow = min(slow * 2, 120)
            } catch { problem = "No signal. It will send by itself." }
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

/// The private code that lets this phone add to estimates.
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
