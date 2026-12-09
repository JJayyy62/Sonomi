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

    /// 曲名で探した結果のうち、再生中の曲と同じ曲名・近い長さ（±4 秒）で、別の版の印が無いもの
    struct Candidates: Sendable {
        /// アーティスト名まで合ったもの（見込みの高い順）
        var artistMatched: [Hit]
        /// アーティスト名は合わないもの（カバーか、lrc.red のアーティスト名の誤り）
        var titleOnly: [Hit]
        /// どの表記でも通信エラーで探せなかった
        var failed: Bool
    }

    /// すべての表記で曲を探す（歌詞はまだ取らない。選ぶのは `ISRCResolver`）。
    /// 表記ごとに「曲名 アーティスト」で探し、見つからなければ曲名だけで探す
    /// （lrc.red はアーティスト名が英語表記〈例: Kenshi Yonezu〉なので、日本語表記だと前者では当たらない）
    static func candidates(names: [TrackNameVariant], duration: Double) async -> Candidates {
        let primaryTitle = names[0].title
        func usable(_ hit: Hit) -> Bool {
            guard ISRCResolver.titleMatches(hit.title, names),
                  !LyricsQuery.isDifferentVersion(hit.title, of: primaryTitle) else { return false }
            guard duration > 0, let d = hit.duration else { return true }
            return abs(d - duration) <= 4
        }
        let perName = await withTaskGroup(of: [Hit]?.self) { group in
            for name in names {
                group.addTask {
                    var found: [Hit] = []
                    for query in [searchQuery(name), LyricsQuery.clean(name.title)] {
                        guard let hits = try? await search(query) else { return found.isEmpty ? nil : found }
                        found += hits.filter(usable)
                        // アーティスト名まで合う曲があれば十分。カバーしか無ければ曲名だけでも探す
                        // （lrc.red のアーティスト名が誤っている曲は、曲名だけで探さないと出てこない）
                        if found.contains(where: { ISRCResolver.artistMatches($0.artist, names) }) { break }
                    }
                    return found
                }
            }
            var all: [[Hit]?] = []
            for await result in group { all.append(result) }
            return all
        }
        var seen = Set<String>()
        let hits = perName.compactMap { $0 }.joined().filter { seen.insert($0.isrc).inserted }
        func score(_ hit: Hit) -> Double {
            var s = 0.0
            if duration > 0, let d = hit.duration { s -= abs(d - duration) * 5 }
            if hit.byModel == true { s -= 10 }
            return s
        }
        let matched = hits.filter { ISRCResolver.artistMatches($0.artist, names) }.sorted { score($0) > score($1) }
        let others = hits.filter { !ISRCResolver.artistMatches($0.artist, names) }.sorted { score($0) > score($1) }
        return Candidates(artistMatched: matched, titleOnly: others, failed: !perName.contains { $0 != nil })
    }

    /// ISRC の歌詞。時刻付きの歌詞が取れた最初の ISRC のものを使う。
    /// 時刻の無い歌詞（`lrc:timing="None"`。例：Peterparker69「Hey phone」）しか無ければ、それを時刻なしの歌詞として返す
    static func lyrics(isrcs: [String]) async -> LyricsStore.State {
        var sawFailure = false
        var plain: [String]?
        for isrc in isrcs {
            do {
                guard let data = try await request("/s/\(isrc).ttml", query: [:]),
                      let xml = String(data: data, encoding: .utf8) else { continue }
                let lines = TTMLParser.parse(xml)
                if lines.contains(where: { !$0.isInterlude }) { return .synced(lines) }
                if plain == nil {
                    let text = untimedLines(xml)
                    if !text.isEmpty { plain = text }
                }
            } catch is CancellationError {
                return .idle
            } catch {
                sawFailure = true
            }
        }
        if let plain { return .plain(plain) }
        return sawFailure ? .failed : .notFound
    }

    /// 時刻の無い TTML の各行（`<p>` の中の文字）
    static func untimedLines(_ xml: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"<p\b[^>]*>(.*?)</p>"#, options: [.dotMatchesLineSeparators])
        else { return [] }
        let ns = xml as NSString
        return regex.matches(in: xml, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            var text = ns.substring(with: match.range(at: 1))
                .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"),
                                        ("&amp;", "&")] {
                text = text.replacingOccurrences(of: entity, with: character)
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
    }

    /// 表記ひとつの「曲名 アーティスト」の検索語（`candidates` が最初に探す語）
    private static func searchQuery(_ name: TrackNameVariant) -> String {
        "\(LyricsQuery.clean(name.title)) \(LyricsQuery.primaryArtist(name.artist))"
    }

    /// `candidates` が最初にする「曲名 アーティスト」の検索を、結果を待たずに始める（`ISRCResolver.prewarm`）
    static func prewarmSearch(_ name: TrackNameVariant) {
        guard let request = urlRequest("/search.json", query: ["q": searchQuery(name)]) else { return }
        ResponseMemo.start(request)
    }

    /// 検索は `ResponseMemo` を通す（先に始めておいた同じ検索の結果を使えるように）
    private static func search(_ query: String) async throws -> [Hit] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty,
              let data = try await request("/search.json", query: ["q": query], memoized: true) else { return [] }
        return (try? JSONDecoder().decode(SearchResponse.self, from: data))?.hits ?? []
    }

    private static func urlRequest(_ path: String, query: [String: String]) -> URLRequest? {
        guard var components = URLComponents(string: base + path) else { return nil }
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func request(_ path: String, query: [String: String], memoized: Bool = false) async throws -> Data? {
        guard let request = urlRequest(path, query: query) else { return nil }
        let (data, response) = memoized ? try await ResponseMemo.data(for: request)
                                        : try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}
