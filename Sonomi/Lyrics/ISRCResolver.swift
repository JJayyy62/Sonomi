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
/// 探し方（取りこぼさないために、すべてで探して合わせる。カタログの代わりに Deezer で探しても、
/// 61 曲中 60 曲で同じ結果になることを 2027-01-01 に確かめた）
/// - 曲名の表記：再生元の名前（Sonos は英語表記・ローマ字、AirPlay は日本語表記）と、カタログで分かった別の表記
/// - 探す先：Apple Music のカタログと lrc.red の検索。版を見分けられるよう、アルバム名でも探す
///
/// Apple Music のカタログで再生中の曲と分かったときは、その ISRC をいちばん先に使う（`PlayingRecording.isrc`）。
/// 同じ録音に別の ISRC が付いていることもあるので、ほかの ISRC も探す
///
/// 選び方：ISRC ごとに分かっている説明（曲名・アルバム・長さ）を集め、再生中の録音と同じと確かめられたものだけを使う
/// （`RecordingMatch`）。lrc.red の曲名はローマ字のことがあるので（「Rock'n' Roll Wa Nariyamanai」）、
/// アーティストと長さが合えば、カタログでその ISRC を引いて曲名を確かめる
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
        /// 見つかったすべての録音（別の版や別の曲も含む）
        var known: [RecordingDescription] = []

        var isrcs: [String] { candidates.map(\.isrc) }
    }

    /// 別の表記が分かるのを待つ間に、再生元の名前での曲探し（lrc.red の「曲名 アーティスト」）を始めておく。
    /// `resolve` が必ず最初にする問い合わせなので、余分な問い合わせは増えない（`ResponseMemo`）
    static func prewarm(_ name: TrackNameVariant) {
        guard !name.title.isEmpty else { return }
        LrcRedClient.prewarmSearch(name)
    }

    static func resolve(_ playing: PlayingRecording, catalog: RecordingCatalog = .shared) async -> Result {
        // 長さが分からなければ、どの版かを確かめようがない
        guard playing.length != nil, playing.names.contains(where: { !$0.title.isEmpty }) else {
            return Result(candidates: [], failed: false)
        }
        async let catalogSearch = catalog.search(playing)
        async let redSearch = LrcRedClient.search(playing)
        let (official, red) = await (catalogSearch, redSearch)

        var descriptions: [String: [RecordingDescription]] = [:]
        for (isrc, description) in official ?? [] { descriptions[isrc, default: []].append(description) }
        let hits = Dictionary((red ?? []).map { ($0.isrc, $0) }, uniquingKeysWith: { a, _ in a })
        for hit in hits.values { descriptions[hit.isrc, default: []].append(hit.recording) }

        // まだ確かめられていない lrc.red の曲のうち、アーティストと長さが合うものを、カタログで確かめる
        let unsure = hits.values.filter { hit in
            confirmed(descriptions[hit.isrc] ?? [], playing) == nil && couldMatch(hit.recording, playing)
        }.sorted { gap($0, playing) < gap($1, playing) }.prefix(5)
        let confirmations = await catalog.recordings(unsure.map(\.isrc))
        for hit in unsure {
            for var found in confirmations[hit.isrc] ?? [] {
                descriptions[hit.isrc, default: []].append(found)
                // カタログに残っているのは、その録音が入ったアルバムの一部だけのことがある。lrc.red のアルバムと長さでも比べる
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
        let sorted = candidates.sorted { ($0.1, $1.0.isrc) > ($1.1, $0.0.isrc) }.map(\.0)
        let officialGap = playing.isrc.flatMap { hits[$0] }.map { gap($0, playing) }
        return Result(candidates: preferring(playing.isrc, in: sorted,
                                             lengthMatches: officialGap.map { $0 <= RecordingMatch.tightTolerance } ?? false),
                      failed: official == nil && red == nil, known: descriptions.values.flatMap { $0 })
    }

    /// Apple Music のカタログで分かった ISRC を、推定したものより先にする
    /// - Parameter lengthMatches: lrc.red に登録された長さも合うか（推定した中に無いときに使う。分からなければ false）
    static func preferring(_ official: String?, in candidates: [Candidate], lengthMatches: Bool) -> [Candidate] {
        guard let official else { return candidates }
        let known = candidates.first { $0.isrc == official }
        return [known ?? Candidate(isrc: official, evidence: .exact, lengthMatches: lengthMatches)]
            + candidates.filter { $0.isrc != official }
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
    static func confirm(isrc: String, _ playing: PlayingRecording, catalog: RecordingCatalog = .shared) async -> Bool {
        confirmed(await catalog.recordings([isrc])[isrc] ?? [], playing) != nil
    }
}

/// Apple Music のカタログで、録音（ISRC と説明）を探す
struct RecordingCatalog: Sendable {
    static let shared = RecordingCatalog()

    /// 見つかった録音。通信エラーや、アクセスを許可していないためにどれも探せなかったときは nil
    var search: @Sendable (PlayingRecording) async -> [(String, RecordingDescription)]?
    /// ISRC ごとの録音の説明（同じ録音が入ったアルバムの数だけある）
    var recordings: @Sendable (_ isrcs: [String]) async -> [String: [RecordingDescription]]

    init(catalog: AppleMusicCatalog = .shared) {
        search = { playing in
            // 同じ曲の版がたくさんあると、目当ての版が上位に出てこないので、アルバム名も付けて探す
            var terms: Set<String> = []
            for name in playing.names where !name.title.isEmpty {
                let term = "\(LyricsQuery.clean(name.title)) \(LyricsQuery.primaryArtist(name.artist))"
                terms.insert(term)
                for album in playing.albums where !album.isEmpty { terms.insert("\(term) \(album)") }
            }
            let results = await withTaskGroup(of: [AppleMusicCatalog.Song]?.self) { group in
                for term in terms {
                    group.addTask { try? await catalog.songs(matching: term, language: AppleMusicCatalog.language).data }
                }
                return await group.reduce(into: []) { $0.append($1) }
            }
            guard results.contains(where: { $0 != nil }) else { return nil }
            return results.compactMap { $0 }.flatMap { $0 }.compactMap { song in
                guard let isrc = song.attributes?.isrc, let recording = song.recording else { return nil }
                return (isrc, recording)
            }
        }
        recordings = { isrcs in
            guard !isrcs.isEmpty, let songs = try? await catalog.songs(isrcs: isrcs, language: AppleMusicCatalog.language)
            else { return [:] }
            return songs.reduce(into: [:]) { found, song in
                if let isrc = song.attributes?.isrc, let recording = song.recording { found[isrc, default: []].append(recording) }
            }
        }
    }

    init(search: @escaping @Sendable (PlayingRecording) async -> [(String, RecordingDescription)]?,
         recordings: @escaping @Sendable ([String]) async -> [String: [RecordingDescription]]) {
        self.search = search
        self.recordings = recordings
    }
}

extension AppleMusicCatalog.Song {
    var recording: RecordingDescription? {
        attributes.map {
            RecordingDescription(title: $0.name, artist: $0.artistName, album: $0.albumName,
                                 length: $0.duration.map(TrackLength.exact))
        }
    }
}
