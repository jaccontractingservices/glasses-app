import Photos
import UIKit

/// Backup for the button: when a press goes to Meta AI's own photos, the pictures taken during a
/// visit are brought into that estimate as soon as they reach the phone.
@MainActor
final class Roll: NSObject, PHPhotoLibraryChangeObserver {
    struct Visit: Codable { var id: UUID, estimate: String, from: Date, to: Date }
    var onPhoto: ((Data, Date, String) -> Bool)?
    /// When the app itself took a picture, so the same press is not added twice.
    var taken: [Date] = []
    private let store = UserDefaults.standard
    private var visits: [Visit] = [], used: [String] = [], working = false, again = false, watching = false

    override init() {
        super.init()
        if let d = store.data(forKey: "visits"), let v = try? JSONDecoder().decode([Visit].self, from: d) { visits = v }
        used = store.stringArray(forKey: "usedPhotos") ?? []
        taken = (store.array(forKey: "takenAt") as? [Double] ?? []).map { Date(timeIntervalSince1970: $0) }
    }
    static var allowed: Bool { PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized }
    static func ask() async -> Bool { await PHPhotoLibrary.requestAuthorization(for: .readWrite) == .authorized }

    func took(_ d: Date) { taken = Array((taken + [d]).suffix(300)); store.set(taken.map(\.timeIntervalSince1970), forKey: "takenAt") }
    func visited(_ estimate: String, from: Date, to: Date) {
        visits.append(Visit(id: UUID(), estimate: estimate, from: from, to: to)); save()
        Task { await look() }
    }
    private func save() {
        // Meta AI can bring pictures over much later, but not forever
        visits.removeAll { Date().timeIntervalSince($0.to) > 5 * 86400 }
        store.set(try? JSONEncoder().encode(visits), forKey: "visits")
        used = Array(used.suffix(800)); store.set(used, forKey: "usedPhotos")
    }
    nonisolated func photoLibraryDidChange(_ c: PHChange) { Task { @MainActor in await self.look() } }

    func look() async {
        guard Self.allowed else { return }
        if !watching { watching = true; PHPhotoLibrary.shared().register(self) }
        if working { again = true; return }
        working = true
        defer { working = false }
        repeat {
            again = false
            save()
            guard !visits.isEmpty, let album = Self.album() else { return }
            for v in visits {
                let o = PHFetchOptions()
                o.predicate = NSPredicate(format: "mediaType == %d AND creationDate >= %@ AND creationDate <= %@", PHAssetMediaType.image.rawValue, v.from as NSDate, v.to as NSDate)
                o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
                var list: [PHAsset] = []
                PHAsset.fetchAssets(in: album, options: o).enumerateObjects { a, _, _ in list.append(a) }
                for a in list where !used.contains(a.localIdentifier) {
                    let at = a.creationDate ?? v.from
                    if taken.contains(where: { abs($0.timeIntervalSince(at)) < 20 }) { used.append(a.localIdentifier); save(); continue }
                    guard let im = await Self.image(a), let d = Glasses.fit(im), onPhoto?(d, at, v.estimate) == true else { continue }
                    used.append(a.localIdentifier); save()
                }
            }
        } while again
    }
    /// A second copy of every picture, in the phone's own Photos.
    static func keep(_ jpeg: Data) async -> Bool {
        guard allowed else { return false }
        let name = "JAC Estimates"
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let add = PHAssetCreationRequest.forAsset()
                add.addResource(with: .photo, data: jpeg, options: nil)
                guard let made = add.placeholderForCreatedAsset else { return }
                var album: PHAssetCollection?
                PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { c, _, stop in
                    if c.localizedTitle == name { album = c; stop.pointee = true }
                }
                let to = album.flatMap { PHAssetCollectionChangeRequest(for: $0) } ?? PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name)
                to.addAssets([made] as NSArray)
            }
            return true
        } catch { return false }
    }
    /// Only Meta AI's album. Her own pictures are never touched.
    private static func album() -> PHAssetCollection? {
        var hit: PHAssetCollection?
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { c, _, stop in
            if let t = c.localizedTitle?.lowercased(), t == "meta ai" || t == "meta view" || t.contains("ray-ban") { hit = c; stop.pointee = true }
        }
        return hit
    }
    private static func image(_ a: PHAsset) async -> UIImage? {
        let o = PHImageRequestOptions()
        o.deliveryMode = .highQualityFormat; o.isNetworkAccessAllowed = true; o.resizeMode = .exact
        return await withCheckedContinuation { c in
            PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: 1600, height: 1600), contentMode: .aspectFit, options: o) { im, _ in c.resume(returning: im) }
        }
    }
}
