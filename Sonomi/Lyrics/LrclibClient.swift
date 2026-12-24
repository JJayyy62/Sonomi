import Foundation

/// LRCLIB（https://lrclib.net）に直接問い合わせる。
///
/// LiriQo 経由の LRCLIB の歌詞にはアルバムも長さも付いてこないので、どの版のものか分からない。
/// 直接問い合わせれば登録された曲名・アルバム・長さが分かり、再生中の録音のものかを確かめられる。
/// 確かめられた歌詞は、そのまま使うほか、版の分からない取得元（KuGou など）の時刻を確かめる基準にする（`LyricsTiming`）
///
/// - `GET /api/search?track_name=…&artist_name=…`
///   → `[{trackName, artistName, albumName, duration, instrumental, plainLyrics, syncedLyrics}]`
enum LrclibClient {
    struct Record: Decodable, Sendable {
        let trackName: String?
        let artistName: String?
        let albumName: String?
        let duration: Double?
        let instrumental: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?

        var recording: RecordingDescription? {
            guard let trackName, let artistName else { return nil }
            return RecordingDescription(title: trackName, artist: artistName, album: albumName,
                                        length: duration.flatMap { $0 > 0 ? .reported($0) : nil })
        }

        /// 歌詞の文章（時刻なし）
        var text: [String] {
            let plain = (plainLyrics ?? "").components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return plain.isEmpty ? LrclibClient.lines(fromLRC: syncedLyrics ?? "").map(\.text) : plain
        }
    }

    struct Findings: Sendable {
        /// 再生中の録音のものと確かめられた、時刻付きの歌詞
        var timed: [LyricLine]?
        /// 同じ曲（録音まで同じとは限らない）の歌詞の文章
        var texts: [[String]] = []
        /// インストゥルメンタルか：同じ録音の登録に印があり、歌詞の付いた登録が 1 つも無い
        /// （印は登録した人が付けるので、ときどき誤りがある）
        var isInstrumental = false
        /// どの表記でも通信エラーで調べられなかった
        var failed = false
    }

    /// すべての表記で探して、再生中の録音と比べる
    static func find(_ playing: PlayingRecording) async -> Findings {
        let perName = await withTaskGroup(of: [Record]?.self) { group in
            for name in playing.names { group.addTask { await search(name) } }
            var all: [[Record]?] = []
            for await result in group { all.append(result) }
            return all
        }
        if perName.allSatisfy({ $0 == nil }) { return Findings(failed: true) }
        return findings(perName.compactMap { $0 }.flatMap { $0 }, playing)
    }

    static func findings(_ records: [Record], _ playing: PlayingRecording) -> Findings {
        var findings = Findings()
        findings.texts = records.filter { record in
            record.recording.map { RecordingMatch.isSameSong($0, playing) } == true
        }.map(\.text).filter { !$0.isEmpty }

        let matched = records.compactMap { record in
            record.recording.flatMap { RecordingMatch.evidence($0, playing) }.map { (record, $0) }
        }
        findings.isInstrumental = matched.contains { $0.0.instrumental == true } && matched.allSatisfy { $0.0.text.isEmpty }

        // いちばんよく合う登録だけを見る（別の版の歌詞を、版の表記を付けずに同じアルバム名で登録したものがある）
        guard let best = matched.filter({ $0.0.syncedLyrics?.isEmpty == false }).map(\.1).max() else { return findings }
        let timelines = matched.filter { $0.1 == best }.map { lines(fromLRC: $0.0.syncedLyrics ?? "") }.filter { !$0.isEmpty }
        // 同じ録音のはずの登録どうしで時刻が食い違うなら、どれかは別の版に合わせたもの。どれが正しいか分からないので使わない
        // （別の版の歌詞を、アルバムだけ変えて登録したものがある）
        if let first = timelines.first, !timelines.dropFirst().contains(where: { LyricsTiming.agrees(first, $0) == false }) {
            findings.timed = LyricLine.finalize(first)
        }
        return findings
    }

    /// LRC（`[01:23.45] 歌詞`。1 行に時刻が複数付くこともある）を読む
    static func lines(fromLRC text: String) -> [LyricLine] {
        let timed = text.components(separatedBy: .newlines).flatMap { line -> [LyricLine] in
            var rest = Substring(line.trimmingCharacters(in: .whitespaces))
            var times: [Double] = []
            while let match = rest.prefixMatch(of: /\[(\d+):(\d+(?:\.\d+)?)\]\s*/) {
                if let minutes = Double(match.1), let seconds = Double(match.2) { times.append(minutes * 60 + seconds) }
                rest = rest[match.range.upperBound...]
            }
            return times.map { LyricLine(id: 0, time: $0, text: String(rest)) }
        }.sorted { $0.time < $1.time }
        // 文字の無い行は、前の行を歌い終えた時刻を表す
        var lines: [LyricLine] = []
        for line in timed {
            if !line.text.isEmpty {
                lines.append(line)
            } else if let last = lines.indices.last, lines[last].endTime == nil {
                lines[last].endTime = line.time
            }
        }
        return lines
    }

    /// nil は通信エラー
    private static func search(_ name: TrackNameVariant) async -> [Record]? {
        guard var components = URLComponents(string: "https://lrclib.net/api/search") else { return nil }
        components.queryItems = [
            URLQueryItem(name: "track_name", value: LyricsQuery.clean(name.title)),
            URLQueryItem(name: "artist_name", value: LyricsQuery.primaryArtist(name.artist)),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Sonomi/1.0 (Sonos music player for iOS; +\(LrcRedClient.contactURL))",
                         forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await ResponseMemo.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONDecoder().decode([Record].self, from: data)) ?? []
    }
}
