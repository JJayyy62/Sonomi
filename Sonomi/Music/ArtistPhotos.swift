import Foundation

/// アーティストの写真の URL を調べる。
///
/// Apple Music API で調べた URL と背景色を端末（Library/Caches/ArtistPhotos.json）に保存し、開き直しても調べ直さない。
/// - 見つかった写真は 30 日、「画像がない」は 1 日で調べ直す。調べ直せなければ、期限の切れた写真を使う
/// - 新しいものから 1000 人分まで残す
actor ArtistPhotos {
    static let shared = ArtistPhotos()

    struct Photo: Equatable, Sendable {
        var url: URL
        /// Apple Music が決めた背景色（`1a2b3c`）
        var color: String?
    }

    private let file: URL
    private let load: @Sendable (String) async -> Photo??

    init(file: URL = URL.cachesDirectory.appendingPathComponent("ArtistPhotos.json"),
         load: @escaping @Sendable (String) async -> Photo?? = ArtistPhotos.load) {
        self.file = file
        self.load = load
    }

    /// 調べた結果（`url` が nil なら「画像がない」）。通信できなかったときは入れず、次に表示したときに調べ直す
    private struct Entry: Codable {
        var url: URL?
        /// 背景色。色がない写真は空文字、nil は以前の版で保存した結果（まだ調べていない）
        var color: String?
        var savedAt: Date

        var photo: Photo? { url.map { Photo(url: $0, color: color?.nilIfEmpty) } }

        func isFresh(at now: Date) -> Bool {
            (url == nil || color != nil) && now.timeIntervalSince(savedAt) < (url == nil ? 1 : 30) * 24 * 60 * 60
        }
    }
    private static let maxEntries = 1000
    private lazy var found: [String: Entry] = (try? Data(contentsOf: file))
        .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    private var inflight: [String: Task<Photo??, Never>] = [:]

    func url(for artist: CatalogArtist, now: Date = Date()) async -> URL? { await photo(for: artist, now: now)?.url }

    func photo(for artist: CatalogArtist, now: Date = Date()) async -> Photo? {
        if let known = artist.artworkURL { return Photo(url: known, color: artist.artworkColor) }
        guard artist.service == .appleMusic else { return nil }
        let id = artist.serviceID
        if let cached = found[id], cached.isFresh(at: now) { return cached.photo }
        let task = inflight[id] ?? Task { [load] in await load(id) }
        inflight[id] = task
        let result = await task.value
        // 同じ写真を待っていたほかの呼び出しが、もう保存していれば何もしない
        guard inflight.removeValue(forKey: id) != nil else { return result ?? found[id]?.photo }
        guard let result else { return found[id]?.photo }
        found[id] = Entry(url: result?.url, color: result?.color ?? "", savedAt: now)
        save()
        return result
    }

    private func save() {
        if found.count > Self.maxEntries, let oldest = found.min(by: { $0.value.savedAt < $1.value.savedAt }) {
            found[oldest.key] = nil
        }
        guard let data = try? JSONEncoder().encode(found) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    func removeAll() {
        found = [:]
        try? FileManager.default.removeItem(at: file)
    }

    /// 外側の nil は「調べられなかった」、内側の nil は「画像がない」
    @Sendable private static func load(_ id: String) async -> Photo?? {
        do { return .some(try await AppleMusicCatalog.shared.artistPhoto(id)) }
        catch AppleMusicAPI.Failure.notFound { return .some(nil) }
        catch { return nil }
    }
}
