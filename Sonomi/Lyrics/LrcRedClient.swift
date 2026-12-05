import Foundation

/// lrc.red（https://lrc.red/api）の無料API。実験的に歌詞の第一の取得元として使う。
///
/// - `GET /search.json?q=曲名 アーティスト` → `{"hits": [{isrc, title, artist, album, duration, byModel?}], "next": …}`
/// - `GET /s/{isrc}.ttml` → 行・単語・音節単位の時刻付き TTML（歌い手・バックコーラス付き）
///
/// 利用規約で次の2点が求められている:
/// 1. User-Agent にアプリ名・リンク・連絡先メールを入れる（`userAgent`）
/// 2. 歌詞を表示する場所で lrc.red をクレジットしてリンクする（歌詞の下の「歌詞提供」）
enum LrcRedClient {
    /// lrc.red の利用規約で必須の、アプリのページと連絡先
    static let contactURL = "https://github.com/JJayyy62/Sonomi"
    /// 公開リポジトリから収集されてスパムが届かないよう、ソースでは分けて書いて実行時につなぐ
    static let contactEmail = ["jayyywork0602", "gmail.com"].joined(separator: "@")
    static let userAgent = "Sonomi/1.0 (Sonos music player for iOS; +\(contactURL); \(contactEmail))"

    private static let base = "https://lrc.red"

    private struct SearchResponse: Decodable {
        let hits: [Hit]
    }

    struct Hit: Decodable, Sendable {
        let isrc: String
        let title: String
        let artist: String
        let album: String?
        let duration: Double?
        /// 人ではなくモデルが時刻を付けた歌詞
        let byModel: Bool?
    }

    enum Search: Sendable {
        case found(Hit)
        case notFound
        case failed
        case cancelled
    }

    /// 曲を探す（歌詞はまだ取らない）。見つけた曲の ISRC は LiriQo にも渡して、同じ録音の歌詞を取らせる
    static func search(title: String, artist: String, duration: Double) async -> Search {
        do {
            guard let hit = try await findTrack(title: title, artist: artist, duration: duration) else { return .notFound }
            return .found(hit)
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed
        }
    }

    /// 見つけた曲の歌詞
    static func lyrics(of hit: Hit) async -> LyricsStore.State {
        do {
            guard let data = try await request("/s/\(hit.isrc).ttml", query: [:]),
                  let xml = String(data: data, encoding: .utf8) else { return .notFound }
            let lines = TTMLParser.parse(xml)
            return lines.contains { !$0.isInterlude } ? .synced(lines) : .notFound
        } catch is CancellationError {
            return .idle
        } catch {
            return .failed
        }
    }

    /// 「曲名 アーティスト」で探し、見つからなければ曲名だけで探して長さで絞る。
    /// lrc.red はアーティスト名が英語表記（例: Kenshi Yonezu）なので、日本語表記だと前者では当たらないことがある
    private static func findTrack(title: String, artist: String, duration: Double) async throws -> Hit? {
        let cleanTitle = LyricsQuery.clean(title)
        let mainArtist = LyricsQuery.primaryArtist(artist)
        var queries = ["\(cleanTitle) \(mainArtist)", cleanTitle]
        if cleanTitle != title { queries.append(title) }
        for query in queries {
            let hits = try await search(query)
            if let best = pickBest(hits, title: title, artist: mainArtist, duration: duration) { return best }
        }
        return nil
    }

    private static func search(_ query: String) async throws -> [Hit] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty,
              let data = try await request("/search.json", query: ["q": query]) else { return [] }
        return (try? JSONDecoder().decode(SearchResponse.self, from: data))?.hits ?? []
    }

    /// `title` は再生中の曲名そのまま（括弧書きも含む。版の違いを見分けるのに使う）
    static func pickBest(_ hits: [Hit], title: String, artist: String, duration: Double) -> Hit? {
        let wantTitle = normalize(LyricsQuery.clean(title))
        let wantFullTitle = normalize(title)
        let wantArtist = normalize(artist)
        func score(_ hit: Hit) -> Double? {
            // 英語版・リミックスなど、再生中の曲とは別の版は選ばない
            // （括弧書きを取ると曲名が同じになり、長さも近いことが多いので、ここで外さないと取り違える）
            guard !LyricsQuery.isDifferentVersion(hit.title, of: title) else { return nil }
            let hitTitle = normalize(LyricsQuery.clean(hit.title))
            let titleMatches = hitTitle == wantTitle
            let artistMatches = !wantArtist.isEmpty && normalize(hit.artist).contains(wantArtist)
            var s = 0.0
            if duration > 0, let d = hit.duration {
                let diff = abs(d - duration)
                // 長さが大きく違うものは別の録音とみなす
                guard diff <= 4 else { return nil }
                s -= diff * 5
                // 長さだけ合っていても、曲名もアーティストも違えば別の曲
                guard titleMatches || artistMatches else { return nil }
            } else {
                guard titleMatches else { return nil }
            }
            if titleMatches { s += 50 }
            // 括弧書きまで同じなら、同じ版である見込みが高い
            if normalize(hit.title) == wantFullTitle { s += 20 }
            if artistMatches { s += 30 }
            if hit.byModel == true { s -= 10 }
            return s
        }
        return hits.compactMap { hit in score(hit).map { (hit, $0) } }.max { $0.1 < $1.1 }?.0
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func request(_ path: String, query: [String: String]) async throws -> Data? {
        guard var components = URLComponents(string: base + path) else { return nil }
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}
