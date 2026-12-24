import Foundation

/// アーティストの写真の URL を調べる。
///
/// Apple の公開検索 API はアーティストの写真を返さないので、Apple Music の Web のアーティストページ（ログイン不要）の
/// 画像を使う。写真が登録されていないアーティストでは、Apple が代表のジャケットを入れている
actor ArtistPhotos {
    static let shared = ArtistPhotos()

    /// 調べた結果（nil は「画像がない」）。通信できなかったときは入れず、次に表示したときに調べ直す
    private var found: [String: URL?] = [:]
    private var inflight: [String: Task<URL??, Never>] = [:]

    func url(for artist: CatalogArtist) async -> URL? {
        if let known = artist.artworkURL { return known }
        guard artist.service == .appleMusic else { return nil }
        let id = artist.serviceID
        if let cached = found[id] { return cached }
        let task = inflight[id] ?? Task { await Self.load(id) }
        inflight[id] = task
        let result = await task.value
        inflight[id] = nil
        guard let result else { return nil }
        found[id] = .some(result)
        return result
    }

    /// 外側の nil は「調べられなかった」、内側の nil は「画像がない」
    private static func load(_ id: String) async -> URL?? {
        let region = (Locale.current.region?.identifier ?? "JP").lowercased()
        guard let page = URL(string: "https://music.apple.com/\(region)/artist/\(id)"),
              let html = await LinkPreview.appleMusicPage(page) else { return nil }
        return .some(LinkPreview.squareArtwork(in: html))
    }
}
