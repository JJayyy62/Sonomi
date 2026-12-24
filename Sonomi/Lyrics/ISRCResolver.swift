import Foundation
import Synchronization

/// 1 回の歌詞探しの間、同じ URL への問い合わせを 1 回にまとめる（`LyricsService.lookupForSaving` が用意する）。
/// 別の表記を調べている間に、再生元の名前での曲探し（`ISRCResolver.prewarm`）を先に始めておき、
/// あとで `ISRCResolver.resolve` が同じ問い合わせをしたときは、その結果（または進行中の問い合わせ）を使う
final class ResponseMemo: Sendable {
    @TaskLocal static var current: ResponseMemo?

    private let tasks = Mutex<[URL: Task<(Data, URLResponse), Error>]>([:])

    /// いまの歌詞探しの中なら、同じ URL の問い合わせを使い回す
    static func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard let memo = current, let url = request.url else { return try await URLSession.shared.data(for: request) }
        return try await memo.task(for: request, url: url).value
    }

    /// 結果を待たずに問い合わせだけ始める
    static func start(_ request: URLRequest) {
        guard let memo = current, let url = request.url else { return }
        _ = memo.task(for: request, url: url)
    }

    private func task(for request: URLRequest, url: URL) -> Task<(Data, URLResponse), Error> {
        tasks.withLock { tasks in
            if let running = tasks[url] { return running }
            let task = Task { try await URLSession.shared.data(for: request) }
            tasks[url] = task
            return task
        }
    }

    /// 歌詞探しが取り消されたら、まだ終わっていない問い合わせも止める
    func cancelAll() {
        tasks.withLock { $0.values.forEach { $0.cancel() } }
    }
}

/// 曲の名前の表記ひとつ（再生元が渡す名前、または Apple のカタログで分かった別の表記）
struct TrackNameVariant: Sendable, Hashable {
    var title: String
    var artist: String
}

/// 再生中の曲の ISRC（録音ごとの番号）を探す。lrc.red の歌詞は ISRC で引き、LiriQo にも ISRC を渡して
/// Apple Music の同じ録音の歌詞を取らせるので、ここで別の版を選ぶと、時刻のずれた歌詞になる。
///
/// 探し方（取りこぼさないために、すべてで探して合わせる。2026-12-07 に 46 曲で確かめた）
/// - 曲名の表記：再生元の名前（Sonos は英語表記・ローマ字、AirPlay は日本語表記）と、カタログで分かった別の表記
/// - 探す先：Deezer（日本語表記の曲が多い）と lrc.red の検索。版を見分けられるよう、アルバム名でも探す
///
/// 選び方：ISRC ごとに分かっている説明（曲名・アルバム・長さ）を集め、再生中の録音と同じと確かめられたものだけを使う
/// （`RecordingMatch`）。lrc.red の曲名はローマ字のことがあるので（「Rock'n' Roll Wa Nariyamanai」）、
/// アーティストと長さが合えば、Deezer でその ISRC を引いて曲名を確かめる
enum ISRCResolver {
    struct Candidate: Sendable, Equatable {
        let isrc: String
        let evidence: RecordingMatch.Evidence
        /// lrc.red に登録された長さも、再生中の録音と合うか。
        /// 同じ ISRC でも、収録したアルバムによって長さが違うことがある（「夜に駆ける」はシングルが 261 秒、「THE BOOK」が 258 秒）
        let lengthMatches: Bool
    }

    struct Result: Sendable {
        /// 再生中の録音と確かめられたもの（見込みの高い順）
        var candidates: [Candidate]
        /// どちらの探し先も通信エラーで、探せなかった
        var failed: Bool

        var isrcs: [String] { candidates.map(\.isrc) }
    }

    /// 別の表記が分かるのを待つ間に、再生元の名前での曲探し（Deezer と lrc.red の「曲名 アーティスト」）を始めておく。
    /// どちらも `resolve` が必ず最初にする問い合わせなので、余分な問い合わせは増えない（`ResponseMemo`）
    static func prewarm(_ name: TrackNameVariant) {
        guard !name.title.isEmpty else { return }
        DeezerClient.prewarmSearch(name)
        LrcRedClient.prewarmSearch(name)
    }

    static func resolve(_ playing: PlayingRecording) async -> Result {
        // 長さが分からなければ、どの版かを確かめようがない
        guard playing.length != nil, playing.names.contains(where: { !$0.title.isEmpty }) else {
            return Result(candidates: [], failed: false)
        }
        async let deezerSearch = DeezerClient.search(playing)
        async let redSearch = LrcRedClient.search(playing)
        let (deezer, red) = await (deezerSearch, redSearch)

        var descriptions: [String: [RecordingDescription]] = [:]
        for (isrc, description) in deezer ?? [] { descriptions[isrc, default: []].append(description) }
        let hits = Dictionary((red ?? []).map { ($0.isrc, $0) }, uniquingKeysWith: { a, _ in a })
        for hit in hits.values { descriptions[hit.isrc, default: []].append(hit.recording) }

        // まだ確かめられていない lrc.red の曲のうち、アーティストと長さが合うものを、Deezer で確かめる
        let unsure = hits.values.filter { hit in
            confirmed(descriptions[hit.isrc] ?? [], playing) == nil && couldMatch(hit.recording, playing)
        }.sorted { gap($0, playing) < gap($1, playing) }.prefix(5)
        await withTaskGroup(of: (LrcRedClient.Hit, RecordingDescription?).self) { group in
            for hit in unsure { group.addTask { (hit, await DeezerClient.recording(isrc: hit.isrc)) } }
            for await (hit, found) in group {
                guard var found else { continue }
                descriptions[hit.isrc, default: []].append(found)
                // Deezer が返すのは、その録音が入ったアルバムのうちの 1 つだけ。lrc.red のアルバムと長さでも比べる
                found.album = hit.album
                found.length = hit.duration.map(TrackLength.reported)
                descriptions[hit.isrc, default: []].append(found)
            }
        }

        var candidates = descriptions.compactMap { isrc, known -> (Candidate, Double)? in
            guard let evidence = confirmed(known, playing) else { return nil }
            let hit = hits[isrc]
            let distance = hit.map { gap($0, playing) } ?? .infinity
            var score = Double(evidence.rawValue + 1) * 100 - min(distance, 50)
            if hit?.byModel == true { score -= 60 }
            return (Candidate(isrc: isrc, evidence: evidence, lengthMatches: distance <= RecordingMatch.tightTolerance), score)
        }
        // 版の表記まで合うものがあれば、アルバムは同じでも表記の違うものは、別の版とみなす
        if candidates.contains(where: { $0.0.evidence == .exact }) { candidates.removeAll { $0.0.evidence == .album } }
        return Result(candidates: candidates.sorted { ($0.1, $1.0.isrc) > ($1.1, $0.0.isrc) }.map(\.0),
                      failed: deezer == nil && red == nil)
    }

    /// 同じ ISRC についての説明をまとめて見て、再生中の録音と確かめられたか
    static func confirmed(_ known: [RecordingDescription], _ playing: PlayingRecording) -> RecordingMatch.Evidence? {
        let evidence = known.compactMap { RecordingMatch.evidence($0, playing) }
        guard let best = evidence.max() else { return nil }
        let isSameLength = evidence.contains(.sameLength)
        // 別の説明が「違う版」だと言っているなら使わない（印を付けずに登録した取得元がある）
        let sameTitle = known.filter { description in
            playing.names.contains { RecordingMatch.baseTitle($0.title) == RecordingMatch.baseTitle(description.title) }
        }
        let conflicts = sameTitle.contains { description in
            let labels = RecordingMatch.labels(of: description.title)
            return RecordingMatch.hardMarkers(of: description.title) != playing.hardMarkers
                || (best < .album && !playing.names.contains {
                    RecordingMatch.labels(of: $0.title) == labels
                        || (isSameLength && RecordingMatch.differsOnlyByRemaster($0.title, description.title))
                })
        }
        return conflicts ? nil : best
    }

    /// 曲名の表記が違うだけで、同じ録音かもしれないか
    private static func couldMatch(_ candidate: RecordingDescription, _ playing: PlayingRecording) -> Bool {
        guard let length = candidate.length, let wanted = playing.length else { return false }
        return wanted.gap(to: length) <= RecordingMatch.albumTolerance
            && RecordingMatch.isSameArtist(candidate.artist, playing.names)
    }

    private static func gap(_ hit: LrcRedClient.Hit, _ playing: PlayingRecording) -> Double {
        guard let length = hit.recording.length, let wanted = playing.length else { return .infinity }
        return wanted.gap(to: length)
    }

    /// ISRC から、再生中の録音かを確かめる（LiriQo が別の ISRC の歌詞を返したとき）
    static func confirm(isrc: String, _ playing: PlayingRecording) async -> Bool {
        guard let found = await DeezerClient.recording(isrc: isrc) else { return false }
        return confirmed([found], playing) != nil
    }
}

/// Deezer の公開API（キー不要）
/// - `GET https://api.deezer.com/search?q=…` → `{"data": [{title, isrc, duration, artist: {name}, album: {title}}]}`
/// - `GET https://api.deezer.com/track/isrc:{ISRC}` → 同じ形の 1 曲（その録音が入ったアルバムのうちの 1 つ）
enum DeezerClient {
    private struct SearchResponse: Decodable { let data: [Track]? }
    private struct Track: Decodable {
        struct Artist: Decodable { let name: String }
        struct Album: Decodable { let title: String? }
        let title: String?
        let isrc: String?
        /// 秒未満は切り捨て
        let duration: Double?
        let artist: Artist?
        let album: Album?

        var recording: RecordingDescription? {
            guard let title, let artist else { return nil }
            return RecordingDescription(title: title, artist: artist.name, album: album?.title,
                                        length: duration.flatMap { $0 > 0 ? .truncated($0) : nil })
        }
    }

    /// 見つかった録音（ISRC と説明）。通信エラーでどれも探せなかったときは nil
    static func search(_ playing: PlayingRecording) async -> [(String, RecordingDescription)]? {
        // 同じ曲の版がたくさんあると、目当ての版が上位に出てこないので、アルバム名も付けて探す
        var queries = playing.names.map(searchQuery)
        for name in playing.names {
            for album in playing.albums where !album.isEmpty {
                queries.append("\(name.title) \(LyricsQuery.primaryArtist(name.artist)) \(album)")
            }
        }
        guard var found = await tracks(queries) else { return nil }
        // 「Lemon 米津玄師」はカラオケ版で上位が埋まり、本人の曲が出てこないので、曲名だけでも探す
        if !found.contains(where: { $0.recording.map { RecordingMatch.evidence($0, playing) != nil } == true }) {
            found += await tracks(playing.names.map { LyricsQuery.clean($0.title) }) ?? []
        }
        return found.compactMap { track in
            guard let isrc = track.isrc, !isrc.isEmpty, let recording = track.recording else { return nil }
            return (isrc, recording)
        }
    }

    /// ISRC の録音の説明
    static func recording(isrc: String) async -> RecordingDescription? {
        guard let code = isrc.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let url = URL(string: "https://api.deezer.com/track/isrc:\(code)"), let data = await get(url)
        else { return nil }
        return (try? JSONDecoder().decode(Track.self, from: data))?.recording
    }

    private static func tracks(_ queries: [String]) async -> [Track]? {
        let results = await withTaskGroup(of: [Track]?.self) { group in
            for query in Set(queries) { group.addTask { await search(query) } }
            var all: [[Track]?] = []
            for await result in group { all.append(result) }
            return all
        }
        guard results.contains(where: { $0 != nil }) else { return nil }
        return results.compactMap { $0 }.flatMap { $0 }
    }

    /// 表記ひとつの「曲名 アーティスト」の検索語
    private static func searchQuery(_ name: TrackNameVariant) -> String {
        "\(LyricsQuery.clean(name.title)) \(LyricsQuery.primaryArtist(name.artist))"
    }

    /// 最初にする「曲名 アーティスト」の検索を、結果を待たずに始める（`ISRCResolver.prewarm`）
    static func prewarmSearch(_ name: TrackNameVariant) {
        guard let url = searchURL(searchQuery(name)) else { return }
        ResponseMemo.start(urlRequest(url))
    }

    private static func searchURL(_ query: String) -> URL? {
        guard var components = URLComponents(string: "https://api.deezer.com/search") else { return nil }
        components.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "25")]
        return components.url
    }

    private static func search(_ query: String) async -> [Track]? {
        guard let url = searchURL(query), let data = await get(url) else { return nil }
        return (try? JSONDecoder().decode(SearchResponse.self, from: data))?.data ?? []
    }

    private static func urlRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Sonomi/1.0 (Sonos music player for iOS; +\(LrcRedClient.contactURL))",
                         forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func get(_ url: URL) async -> Data? {
        guard let (data, response) = try? await ResponseMemo.data(for: urlRequest(url)),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
