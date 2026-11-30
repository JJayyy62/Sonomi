import Foundation

/// LiriQo（https://github.com/AlFarrizi-Studio/LiriQo）の公開API。実験的に歌詞の第二の取得元として使う。
///
/// Apple Music・NetEase・PetitLyrics・KuGou・QQ Music・LRCLIB などをまとめて探し、
/// 時刻を揃えた形で返す。
/// - `GET /v1/lyrics?title=&artist=&album=&duration=&full=1`
/// - `tracks[]`: 取得元ごとの候補。`syncLevel` は syllable / word / character / line / plain
/// - `timed[]`: 行（`start` / `end` はミリ秒）。単語単位なら `words[]`（同じくミリ秒、単語間の空白は含まない）
///
/// 既定の「quality」モードは数秒で返るが行単位の候補しか返らないことが多いので、
/// 全取得元を待つ `full=1` を使う（10秒以上かかることがある）
enum LiriQoClient {
    private static let endpoint = "https://api.liriqo-alfarrizi.my.id/v1/lyrics"

    struct Response: Decodable {
        let error: String?
        let tracks: [Track]?
    }

    struct Track: Decodable {
        let provider: String
        let upstreamProvider: String?
        let syncLevel: String?
        let duration: Double?
        var plain: String?
        var timed: [TimedLine]?
    }

    struct TimedLine: Decodable {
        let text: String
        let start: Double
        let end: Double?
        let words: [Word]?
        let agent: String?
        let isInstrumental: Bool?
    }

    struct Word: Decodable {
        let text: String
        let start: Double
        let end: Double
    }

    static func lookup(title: String, artist: String, album: String, duration: Double) async -> LyricsStore.State {
        guard var components = URLComponents(string: endpoint) else { return .failed }
        var items = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "full", value: "1")]
        if !artist.isEmpty { items.append(URLQueryItem(name: "artist", value: artist)) }
        if !album.isEmpty { items.append(URLQueryItem(name: "album", value: album)) }
        if duration > 0 { items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded())))) }
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { return .failed }

        var request = URLRequest(url: url, timeoutInterval: 25)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Sonomi/1.0 (Sonos music player for iOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200: break
            case 404: return .notFound
            default: return .failed
            }
            let body = try JSONDecoder().decode(Response.self, from: data)
            let tracks = (body.tracks ?? []).map { cleaned($0, title: title) }
            guard body.error == nil, let track = pickBest(tracks, duration: duration) else { return .notFound }
            return state(from: track)
        } catch is CancellationError {
            return .idle
        } catch {
            return .failed
        }
    }

    private static let appleMusic = "apple_music_liriqo"

    /// 曲の長さが合う候補から選ぶ。Apple Music の時刻付きの歌詞を最優先し、
    /// なければ 単語単位 > 行単位 > 時刻なし の順
    static func pickBest(_ tracks: [Track], duration: Double) -> Track? {
        func rank(_ track: Track) -> Int {
            switch track.syncLevel {
            case "syllable", "word", "character": return hasWords(track) ? 3 : 2
            case "line": return 2
            case "plain": return track.plain?.isEmpty == false ? 1 : 0
            default: return 0
            }
        }
        var usable = tracks.filter { track in
            guard rank(track) > 0 else { return false }
            guard duration > 0, let d = track.duration, d > 0 else { return true }
            return abs(d - duration) <= 10
        }
        // ほかの候補がほぼ中国語でないのに、ほとんどの行が中国語だけの候補は、
        // 中国語訳か、中国語のカバーなどの別の曲（例：Lemon → 「Lemon·柠檬气息」）とみなして外す
        if usable.contains(where: { chineseRatio($0) < 0.1 }) {
            usable.removeAll { chineseRatio($0) > 0.3 }
        }
        // Apple Music の時刻付きの歌詞があれば、ほかの取得元に単語単位があっても優先する
        // （PetitLyrics などは利用者の投稿で、聞き取りの誤りがあることがある）
        if let apple = usable.first(where: { $0.provider == appleMusic && rank($0) >= 2 }) { return apple }
        // それ以外は、同じ順位なら API が並べた順（品質順）を保つ
        return usable.enumerated().max { a, b in
            let (ra, rb) = (rank(a.element), rank(b.element))
            return ra != rb ? ra < rb : a.offset > b.offset
        }?.element
    }

    // MARK: 中国語の混入を取り除く

    /// 中国の配信サービス（Kuwo・NetEase・QQ Music など）の歌詞に入っている、歌詞ではない行を取り除く
    /// - 中国語訳の行：Kuwo は原文の行のあいだに、長さ 0 の訳の行を挟む
    /// - クレジットの行：「词：…」「编曲: …」「Lyrics by：…」など
    /// - 見出しの行：先頭の「曲名 - アーティスト」、「以下歌词翻译由…提供」
    static func cleaned(_ track: Track, title: String) -> Track {
        var track = track
        if var timed = track.timed {
            let wordSynced = timed.contains { $0.words?.isEmpty == false }
            timed.removeAll { line in
                (wordSynced && line.words?.isEmpty != false && line.end.map { $0 <= line.start } ?? false)
                    || isNonLyric(line.text)
            }
            if let first = timed.first, isHeading(first.text, title: title) { timed.removeFirst() }
            track.timed = timed
        }
        if let plain = track.plain {
            var lines = plain.components(separatedBy: .newlines).filter { !isNonLyric($0) }
            if let first = lines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
               isHeading(first, title: title), let index = lines.firstIndex(of: first) {
                lines.remove(at: index)
            }
            track.plain = lines.joined(separator: "\n")
        }
        return track
    }

    private static let creditPattern = try! NSRegularExpression(pattern:
        #"^\s*(作?词|作?曲|词曲|编曲|編曲|作詞|作曲|監製|监制|制作人?|製作|出品|发行|混音|混缩|母带|和声|吉他|贝斯|鼓|键盘|弦乐|录音|配唱|OP|SP|Lyrics|Lyricist|Written|Words|Music|Composed|Composer|Arranged|Arranger|Produced|Producer|Mixed|Mastered|Recorded)[^：:\n]{0,15}[：:]"#,
        options: [.caseInsensitive])

    /// クレジットや翻訳者の表記など、歌詞ではない行か
    static func isNonLyric(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        if creditPattern.firstMatch(in: text, range: range) != nil { return true }
        return text.contains("翻译") && text.contains("提供")
    }

    /// 先頭の「曲名 - アーティスト」の行か
    private static func isHeading(_ text: String, title: String) -> Bool {
        guard text.contains(" - ") else { return false }
        let fold: (String) -> String = {
            $0.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
        }
        let head = fold(text), song = fold(LyricsQuery.clean(title))
        return !song.isEmpty && head.contains(song)
    }

    /// 漢字だけで、かなを含まない（中国語とみられる）行の割合
    static func chineseRatio(_ track: Track) -> Double {
        let texts = track.timed.map { $0.map(\.text) } ?? track.plain?.components(separatedBy: .newlines) ?? []
        let lines = texts.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return 0 }
        let chinese = lines.filter { text in
            let scalars = text.unicodeScalars
            let hasHan = scalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }
            let hasKana = scalars.contains { (0x3040...0x30FF).contains($0.value) }
            let latin = scalars.filter { $0.properties.isAlphabetic && $0.isASCII }.count
            return hasHan && !hasKana && latin < 3
        }
        return Double(chinese.count) / Double(lines.count)
    }

    private static func hasWords(_ track: Track) -> Bool {
        track.timed?.contains { $0.words?.isEmpty == false } ?? false
    }

    static func state(from track: Track) -> LyricsStore.State {
        let timed = track.timed ?? []
        if track.syncLevel != "plain", !timed.isEmpty {
            let wordSynced = timed.contains { $0.words?.isEmpty == false }
            var agents: [String] = []
            for line in timed { if let agent = line.agent, !agents.contains(agent) { agents.append(agent) } }
            let lines = timed.compactMap { line -> LyricLine? in
                let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, line.isInstrumental != true else { return nil }
                let words = wordSynced ? spaced(line.words ?? [], in: text) : []
                var side = LyricLine.Side.leading
                if agents.count >= 2, let agent = line.agent, let index = agents.firstIndex(of: agent), index % 2 == 1 {
                    side = .trailing
                }
                // 行単位の歌詞の終わりは推定値（開始 + 5秒）なので使わない
                let end = wordSynced ? line.end.map { $0 / 1000 } : nil
                return LyricLine(id: 0, time: line.start / 1000, text: text, endTime: end, words: words, side: side)
            }
            if lines.contains(where: { !$0.isInterlude }) { return .synced(LyricLine.finalize(lines)) }
        }
        if let plain = track.plain, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .plain(plain.components(separatedBy: .newlines))
        }
        return .notFound
    }

    /// LiriQo の単語には間の空白が入っていないので、行の文字列と突き合わせて
    /// 各単語の後ろの空白を補う（TTML から読んだ単語と同じ形にする）
    static func spaced(_ words: [Word], in text: String) -> [LyricWord] {
        var cursor = text.startIndex
        return words.map { word in
            var piece = word.text
            if let range = text.range(of: word.text, range: cursor..<text.endIndex) {
                cursor = range.upperBound
                let gap = text[cursor...].prefix { $0.isWhitespace }
                if !gap.isEmpty, !piece.hasSuffix(" ") { piece += " " }
                cursor = text.index(cursor, offsetBy: gap.count)
            }
            return LyricWord(start: word.start / 1000, end: word.end / 1000, text: piece)
        }
    }
}
