import Foundation

/// 曲の名前の表記ひとつ（再生元が渡す名前、または Apple のカタログで分かった別の表記）
struct TrackNameVariant: Sendable, Hashable {
    var title: String
    var artist: String
}

/// 再生中の曲の ISRC（録音ごとの番号）を探す。lrc.red の歌詞は ISRC で引き、LiriQo にも ISRC を渡して
/// Apple Music の同じ録音の歌詞を取らせるので、ここで取りこぼすとその曲の歌詞が出ない。
///
/// 取りこぼさないために、次のすべてで探して合わせる（2026-12-07 に 46 曲で確かめた）
/// - 曲名の表記：再生元の名前（Sonos は英語表記・ローマ字、AirPlay は日本語表記）と、カタログで分かった別の表記。
///   lrc.red は英語表記・ローマ字で登録されていて、日本語表記では 46 曲中 22 曲しか見つからなかった。
///   Deezer はその逆で、どちらか一方の表記だけでは 21〜32 曲、両方なら 43 曲
/// - 探す先：Deezer（日本語表記の曲が多い）と lrc.red の検索。合わせると lrc.red に歌詞がある 44 曲すべて
///
/// 別のアーティストのカバー（「白日」の Kobasolo、「死ぬのがいいわ」の Kiame など）は、曲名も長さも
/// ほぼ同じなので、アーティスト名が合うものだけを使う。lrc.red にはアーティスト名が誤って登録された曲
/// （サカナクション「Identity」が「鱼韵」）もあるので、アーティスト名が合わない lrc.red の曲は、
/// Deezer で見つかった ISRC と同じときだけ使う
enum ISRCResolver {
    struct Result: Sendable {
        /// 見込みの高い順
        var isrcs: [String]
        /// どちらの探し先も通信エラーで、探せなかった
        var failed: Bool
    }

    /// `names` は先頭が再生元の名前。`duration` が 0 なら長さでは絞らない
    static func resolve(names: [TrackNameVariant], duration: Double) async -> Result {
        let names = names.filter { !$0.title.isEmpty }
        guard !names.isEmpty else { return Result(isrcs: [], failed: false) }
        async let deezer = DeezerClient.isrcs(names: names, duration: duration)
        async let red = LrcRedClient.candidates(names: names, duration: duration)
        let (dz, lr) = await (deezer, red)

        var ordered: [String] = []
        func add(_ isrc: String) { if !ordered.contains(isrc) { ordered.append(isrc) } }
        let fromDeezer = dz ?? []
        // 1. 両方で見つかった ISRC（lrc.red のアーティスト名が誤っていても使う）
        for hit in lr.artistMatched + lr.titleOnly where fromDeezer.contains(hit.isrc) { add(hit.isrc) }
        // 2. Deezer で見つかった ISRC（アーティスト名も確かめてある）
        fromDeezer.forEach(add)
        // 3. lrc.red で、アーティスト名まで合った曲
        for hit in lr.artistMatched { add(hit.isrc) }
        return Result(isrcs: ordered, failed: dz == nil && lr.failed)
    }

    // MARK: 照合

    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    /// 候補の曲名が、どれかの表記の曲名と同じか（「(feat. …)」などは除いて比べる）
    static func titleMatches(_ candidate: String, _ names: [TrackNameVariant]) -> Bool {
        let c = normalized(LyricsQuery.clean(candidate))
        return !c.isEmpty && names.contains { normalized(LyricsQuery.clean($0.title)) == c }
    }

    /// 候補のアーティスト名が、どれかの表記のアーティスト名と同じ人か。
    /// 連名（「Peterparker69, Jeter & …」）は最初の名前どうしが含まれていればよい
    static func artistMatches(_ candidate: String, _ names: [TrackNameVariant]) -> Bool {
        let c = normalized(candidate)
        let cFirst = normalized(LyricsQuery.primaryArtist(candidate))
        guard !c.isEmpty else { return false }
        return names.contains { name in
            let first = normalized(LyricsQuery.primaryArtist(name.artist))
            let whole = normalized(name.artist)
            return (!first.isEmpty && c.contains(first)) || (!cFirst.isEmpty && whole.contains(cFirst))
        }
    }
}

/// Deezer の公開API（キー不要）。曲名で探し、その曲の ISRC を引く
/// - `GET https://api.deezer.com/search?q=…` → `{"data": [{id, title, duration, artist: {name}}]}`
/// - `GET https://api.deezer.com/track/{id}` → `{isrc, …}`
enum DeezerClient {
    private struct SearchResponse: Decodable {
        struct Track: Decodable {
            let id: Int
            let title: String
            let duration: Double?
            let artist: Artist
        }
        struct Artist: Decodable { let name: String }
        let data: [Track]?
    }
    private struct TrackResponse: Decodable { let isrc: String? }

    /// 見つかった曲の ISRC（長さが近い順）。通信エラーでどの表記でも探せなかったときは nil
    static func isrcs(names: [TrackNameVariant], duration: Double) async -> [String]? {
        // 表記ごとに「曲名 アーティスト」で探す。見つからなければ曲名だけで探す
        // （「Lemon 米津玄師」はカラオケ版で上位が埋まり、本人の曲が出てこない）
        let withArtist = names.map { "\(LyricsQuery.clean($0.title)) \(LyricsQuery.primaryArtist($0.artist))" }
        guard var matches = await matches(queries: withArtist, names: names, duration: duration) else { return nil }
        if matches.isEmpty {
            var titles: [String] = []
            for name in names where !titles.contains(LyricsQuery.clean(name.title)) { titles.append(LyricsQuery.clean(name.title)) }
            matches = await self.matches(queries: titles, names: names, duration: duration) ?? []
        }
        let isrcs = await withTaskGroup(of: (Int, String?).self) { group in
            for (index, track) in matches.enumerated() {
                group.addTask { (index, await isrc(of: track.id)) }
            }
            var found: [(Int, String)] = []
            for await (index, isrc) in group { if let isrc { found.append((index, isrc)) } }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
        var unique: [String] = []
        for isrc in isrcs where !unique.contains(isrc) { unique.append(isrc) }
        return unique
    }

    /// 検索結果のうち、曲名・アーティスト名・長さ（±3 秒）が合う曲（長さが近い順に 3 曲まで）。
    /// 通信エラーでどれも探せなかったときは nil
    private static func matches(queries: [String], names: [TrackNameVariant],
                                duration: Double) async -> [SearchResponse.Track]? {
        let primaryTitle = names[0].title
        let results = await withTaskGroup(of: [SearchResponse.Track]?.self) { group in
            for query in queries { group.addTask { await search(query) } }
            var all: [[SearchResponse.Track]?] = []
            for await result in group { all.append(result) }
            return all
        }
        guard results.contains(where: { $0 != nil }) else { return nil }
        var seen = Set<Int>()
        let matches = results.compactMap { $0 }.joined().filter { track in
            guard seen.insert(track.id).inserted,
                  ISRCResolver.titleMatches(track.title, names),
                  ISRCResolver.artistMatches(track.artist.name, names),
                  !LyricsQuery.isDifferentVersion(track.title, of: primaryTitle) else { return false }
            guard duration > 0, let d = track.duration else { return true }
            return abs(d - duration) <= 3
        }
        return Array(matches.sorted { abs(($0.duration ?? duration) - duration) < abs(($1.duration ?? duration) - duration) }
            .prefix(3))
    }

    private static func search(_ query: String) async -> [SearchResponse.Track]? {
        guard var components = URLComponents(string: "https://api.deezer.com/search") else { return nil }
        components.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "25")]
        guard let url = components.url, let data = await get(url) else { return nil }
        return (try? JSONDecoder().decode(SearchResponse.self, from: data))?.data ?? []
    }

    private static func isrc(of id: Int) async -> String? {
        guard let url = URL(string: "https://api.deezer.com/track/\(id)"), let data = await get(url) else { return nil }
        return (try? JSONDecoder().decode(TrackResponse.self, from: data))?.isrc.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func get(_ url: URL) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Sonomi/1.0 (Sonos music player for iOS; +\(LrcRedClient.contactURL))",
                         forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
