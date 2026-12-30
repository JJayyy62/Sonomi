import Foundation

/// アーティストの写真の URL を調べる。
///
/// Apple の公開検索 API はアーティストの写真を返さないので、Apple Music の Web のアーティストページ（ログイン不要）の
/// 画像を使う。写真が登録されていないアーティストでは、Apple が代表のジャケットを入れている。
///
/// ページは 1 人分で約 840KB あるので、調べた URL を端末（Library/Caches/ArtistPhotos.json）に保存し、開き直しても読み直さない。
/// - 見つかった写真は 30 日、「画像がない」は 1 日で調べ直す。調べ直せなければ、期限の切れた写真を使う
/// - 新しいものから 1000 人分まで残す
actor ArtistPhotos {
    static let shared = ArtistPhotos()

    private let file: URL
    private let load: @Sendable (String) async -> URL??

    init(file: URL = URL.cachesDirectory.appendingPathComponent("ArtistPhotos.json"),
         load: @escaping @Sendable (String) async -> URL?? = ArtistPhotos.load) {
        self.file = file
        self.load = load
    }

    /// 調べた結果（`url` が nil なら「画像がない」）。通信できなかったときは入れず、次に表示したときに調べ直す
    private struct Entry: Codable {
        var url: URL?
        var savedAt: Date

        func isFresh(at now: Date) -> Bool {
            now.timeIntervalSince(savedAt) < (url == nil ? 1 : 30) * 24 * 60 * 60
        }
    }
    private static let maxEntries = 1000
    private lazy var found: [String: Entry] = (try? Data(contentsOf: file))
        .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    private var inflight: [String: Task<URL??, Never>] = [:]

    func url(for artist: CatalogArtist, now: Date = Date()) async -> URL? {
        if let known = artist.artworkURL { return known }
        guard artist.service == .appleMusic else { return nil }
        let id = artist.serviceID
        if let cached = found[id], cached.isFresh(at: now) { return cached.url }
        let task = inflight[id] ?? Task { [load] in await load(id) }
        inflight[id] = task
        let result = await task.value
        // 同じ写真を待っていたほかの呼び出しが、もう保存していれば何もしない
        guard inflight.removeValue(forKey: id) != nil else { return result ?? found[id]?.url }
        guard let result else { return found[id]?.url }
        found[id] = Entry(url: result, savedAt: now)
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
    @Sendable private static func load(_ id: String) async -> URL?? {
        let region = (Locale.current.region?.identifier ?? "JP").lowercased()
        guard let page = URL(string: "https://music.apple.com/\(region)/artist/\(id)"),
              let html = await HTTP.page(page) else { return nil }
        return .some(AppleMusicPage.squareArtwork(in: html))
    }
}
