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

        var recording: RecordingDescription {
            RecordingDescription(title: title, artist: artist, album: album, length: duration.map(TrackLength.reported))
        }
    }

    /// 曲を探す（歌詞はまだ取らない。どれが再生中の録音かは `ISRCResolver` が確かめる）。通信エラーで 1 つも探せなければ nil。
    ///
    /// 表記ごとに「曲名 アーティスト」とアルバム名で探し、確かめられる曲が無ければ曲名だけでも探す
    /// （lrc.red はアーティスト名が英語表記〈例: Kenshi Yonezu〉で、曲名もローマ字のことがある）
    static func search(_ playing: PlayingRecording) async -> [Hit]? {
        let artists = Set(playing.names.map { LyricsQuery.primaryArtist($0.artist) })
        var queries = playing.names.map(searchQuery)
        for album in playing.albums where !album.isEmpty { queries += artists.map { "\(album) \($0)" } }
        guard var hits = await search(all: queries) else { return nil }
        if !hits.contains(where: { RecordingMatch.evidence($0.recording, playing) != nil }) {
            hits += await search(all: playing.names.map { LyricsQuery.clean($0.title) }) ?? []
        }
        return hits
    }

    private static func search(all queries: [String]) async -> [Hit]? {
        await withTaskGroup(of: [Hit]?.self) { group in
            for query in Set(queries) { group.addTask { try? await search(query) } }
            var all: [Hit]?
            for await hits in group { if let hits { all = (all ?? []) + hits } }
            return all
        }
    }

    /// ISRC の歌詞。時刻付きの歌詞が取れた最初の ISRC のものを使う。
    /// 時刻の無い歌詞（`lrc:timing="None"`。例：Peterparker69「Hey phone」）しか無ければ、それを時刻なしの歌詞として返す
    /// 使った ISRC も返す
    static func lyrics(isrcs: [String]) async -> (state: LyricsStore.State, isrc: String?) {
        var sawFailure = false
        var plain: (text: [String], isrc: String)?
        for isrc in isrcs {
            do {
                guard let data = try await request("/s/\(isrc).ttml", query: [:]),
                      let xml = String(data: data, encoding: .utf8) else { continue }
                let lines = TTMLParser.parse(xml)
                if lines.contains(where: { !$0.isInterlude }) { return (.synced(lines), isrc) }
                if plain == nil {
                    let text = untimedLines(xml)
                    if !text.isEmpty { plain = (text, isrc) }
                }
            } catch is CancellationError {
                return (.idle, nil)
            } catch {
                sawFailure = true
            }
        }
        if let plain { return (.plain(plain.text), plain.isrc) }
        return (sawFailure ? .failed : .notFound, nil)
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

    /// 表記ひとつの「曲名 アーティスト」の検索語
    private static func searchQuery(_ name: TrackNameVariant) -> String {
        "\(LyricsQuery.clean(name.title)) \(LyricsQuery.primaryArtist(name.artist))"
    }

    /// 最初にする「曲名 アーティスト」の検索を、結果を待たずに始める（`ISRCResolver.prewarm`）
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
