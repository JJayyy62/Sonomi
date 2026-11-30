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
        let plain: String?
        var timed: [TimedLine]?
    }

    struct TimedLine: Decodable {
        let text: String
        var start: Double
        var end: Double?
        var words: [Word]?
        let agent: String?
        let isInstrumental: Bool?
    }

    struct Word: Decodable {
        let text: String
        var start: Double
        var end: Double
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
            let tracks = body.tracks ?? []
            guard body.error == nil, let track = pickBest(tracks, duration: duration) else { return .notFound }
            return state(from: aligned(track, among: tracks))
        } catch is CancellationError {
            return .idle
        } catch {
            return .failed
        }
    }

    // MARK: タイミングの補正

    /// Apple Music 以外の取得元の歌詞は、曲によって 0.1〜0.9 秒ほど遅れていたり早かったりする
    /// （同じ取得元でも曲ごとにずれ方が違う）。アプリの補正（`LyricsStore.baseOffset`）は、
    /// Apple Music（lrc.red も同じ）のタイミングに合わせてあるので、
    /// 候補に Apple Music の歌詞があれば、同じ文の行どうしの時刻の差を測って、選んだ歌詞をそれに合わせてずらす
    static func aligned(_ track: Track, among tracks: [Track]) -> Track {
        guard track.provider != "apple_music_liriqo", let timed = track.timed, !timed.isEmpty,
              let apple = tracks.first(where: { $0.provider == "apple_music_liriqo" && !($0.timed ?? []).isEmpty }),
              isSameSong(apple, as: tracks),
              let shift = offset(of: timed, from: apple.timed ?? []) else { return track }
        var track = track
        track.timed = timed.map { line in
            var line = line
            line.start += shift
            line.end = line.end.map { $0 + shift }
            line.words = line.words?.map { word in
                var word = word
                word.start += shift
                word.end += shift
                return word
            }
            return line
        }
        return track
    }

    /// `lines` を `reference` に合わせるために足す時間（ミリ秒）。
    /// 同じ文の行（それぞれ最初に出てくるもの）の時刻の差の中央値。
    /// 差がばらばら（別の録音や取り違え）、または 0.1 秒未満のときは nil
    static func offset(of lines: [TimedLine], from reference: [TimedLine]) -> Double? {
        func key(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
        }
        var referenceStart: [String: Double] = [:]
        for line in reference where !key(line.text).isEmpty && referenceStart[key(line.text)] == nil {
            referenceStart[key(line.text)] = line.start
        }
        var seen = Set<String>()
        var differences: [Double] = []
        for line in lines {
            let k = key(line.text)
            guard !k.isEmpty, seen.insert(k).inserted, let start = referenceStart[k] else { continue }
            differences.append(start - line.start)
        }
        guard differences.count >= 5 else { return nil }
        let sorted = differences.sorted()
        let median = sorted[sorted.count / 2]
        // 7 割以上の行が中央値から 0.5 秒以内に収まるときだけ、全体がそれだけずれているとみなす
        let consistent = differences.filter { abs($0 - median) <= 500 }.count
        guard Double(consistent) >= Double(differences.count) * 0.7, abs(median) >= 100 else { return nil }
        return median
    }

    /// 優先する取得元（前ほど優先）。時刻付きの歌詞があれば、ほかの取得元に単語単位があってもこちらを使う
    private static let preferredProviders = ["apple_music_liriqo", "petitlyrics"]

    /// 曲の長さが合う候補から選ぶ。
    /// 1. Apple Music の時刻付きの歌詞（行単位でも）
    /// 2. PetitLyrics の時刻付きの歌詞
    ///    （1・2 とも、ほかの候補と歌詞が食い違う〈別の曲に当たった〉ときは使わない）
    /// 3. それ以外は 単語単位 > 行単位 > 時刻なし の順（同じなら API が並べた順）
    static func pickBest(_ tracks: [Track], duration: Double) -> Track? {
        func rank(_ track: Track) -> Int {
            switch track.syncLevel {
            case "syllable", "word", "character": return hasWords(track) ? 3 : 2
            case "line": return 2
            case "plain": return track.plain?.isEmpty == false ? 1 : 0
            default: return 0
            }
        }
        let usable = tracks.filter { track in
            guard rank(track) > 0 else { return false }
            guard duration > 0, let d = track.duration, d > 0 else { return true }
            return abs(d - duration) <= 10
        }
        for provider in preferredProviders {
            if let track = usable.first(where: { $0.provider == provider && rank($0) >= 2 && !($0.timed ?? []).isEmpty }),
               isSameSong(track, as: usable) {
                return track
            }
        }
        // 同じ順位なら API が並べた順（品質順）を保つ
        return usable.enumerated().max { a, b in
            let (ra, rb) = (rank(a.element), rank(b.element))
            return ra != rb ? ra < rb : a.offset > b.offset
        }?.element
    }

    /// 優先する取得元の候補が、ほかの候補と同じ曲の歌詞か。
    /// LiriQo は別の曲に当たることがある（例：Lemon で Apple Music の候補が中国語のカバー「Lemon·柠檬气息」）。
    /// ほかの候補のどれとも歌詞がほとんど重ならなければ別の曲とみなす。比べる候補が無ければ同じ曲とみなす
    static func isSameSong(_ track: Track, as candidates: [Track]) -> Bool {
        let profile = LyricsSimilarity.Profile(lines(of: track))
        let others = candidates.filter { $0.provider != track.provider }
            .map { LyricsSimilarity.Profile(lines(of: $0)) }
            .filter { !$0.pairs.isEmpty }
        guard !others.isEmpty else { return true }
        return others.contains { profile.similarity(to: $0) >= 0.5 }
    }

    /// 候補の歌詞の行（時刻付きの行、なければ時刻なしの歌詞）
    private static func lines(of track: Track) -> [String] {
        if let timed = track.timed, !timed.isEmpty { return timed.map(\.text) }
        return track.plain?.components(separatedBy: .newlines) ?? []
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
                let words = wordSynced ? karaokeWords(spaced(line.words ?? [], in: text)) : []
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

    /// LiriQo の単語単位の歌詞を、カラオケ風の表示（`KaraokeRenderer`）が前提にしている
    /// Apple Music・lrc.red と同じ粒度にそろえる。
    ///
    /// - PetitLyrics などは英語も 1 文字ずつ時刻が付いている（1 文字 0.05 秒ほど）。そのままだと文字ごとに
    ///   浮き上がって跳ねて見えるので、続いている英数字の 1 文字ずつの単位を 1 単語にまとめる
    /// - 日本語は 1 文字ずつのままにするが、小さいかな・長音符・句読点は前の文字にまとめる
    /// - 空白だけの単位は、前の単語の後ろの空白にする
    /// - 長さがほとんど無い単位（Kuwo・PetitLyrics に多い）は塗りが一瞬で切り替わるので、次の単語とまとめる
    static func karaokeWords(_ input: [LyricWord]) -> [LyricWord] {
        func merged(_ a: LyricWord, _ b: LyricWord) -> LyricWord {
            LyricWord(start: min(a.start, b.start), end: max(a.end, b.end), text: a.text + b.text)
        }
        func isLatin(_ character: Character?) -> Bool {
            guard let character else { return false }
            return character.isASCII && (character.isLetter || character.isNumber || character == "'")
                || "’-".contains(character)
        }
        /// 小さいかな・長音符・句読点は、前の文字と一緒に光らせる（Apple Music の「メディ·ア」のように）
        func attachesToPrevious(_ text: String) -> Bool {
            "ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶーゕゖ、。，．！？!?,.…・」』）)".contains(text)
        }
        var words: [LyricWord] = []
        for word in input {
            let body = word.text.trimmingCharacters(in: .whitespaces)
            if body.isEmpty {
                if let last = words.indices.last, !words[last].text.hasSuffix(" ") { words[last].text += " " }
                continue
            }
            if let last = words.last, !last.text.hasSuffix(" "), body.count == 1,
               (isLatin(last.text.last) && isLatin(body.first)) || attachesToPrevious(body) {
                words[words.count - 1] = merged(last, word)
            } else {
                words.append(word)
            }
        }
        var result: [LyricWord] = []
        var pending: LyricWord?
        for word in words {
            let word = pending.map { merged($0, word) } ?? word
            pending = nil
            if word.end - word.start < 0.03 {
                pending = word
            } else {
                result.append(word)
            }
        }
        if let pending {
            if let last = result.indices.last { result[last] = merged(result[last], pending) } else { result.append(pending) }
        }
        return result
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

/// 歌詞どうしがどれだけ同じかを測る（別の曲に当たっていないかを確かめるため）。
/// 大文字小文字・全角半角・繁体字と簡体字・記号や空白の違いは無視し、行の中の 2 文字ずつの組の
/// 重なり（Dice 係数、同じ組は 1 回と数える）で比べる。行の順番や分け方が違っても、同じ歌詞なら 1 に近くなる
enum LyricsSimilarity {
    struct Profile {
        let pairs: Set<String>

        init(_ lines: [String]) {
            var pairs = Set<String>()
            let separators = CharacterSet(charactersIn: "()（）[]【】「」,，、")
            for line in lines {
                var text = line.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
                text = text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
                for part in text.components(separatedBy: separators) {
                    let characters = Array(part.filter { $0.isLetter || $0.isNumber })
                    guard characters.count >= 2 else { continue }
                    for index in 0..<(characters.count - 1) {
                        pairs.insert(String([characters[index], characters[index + 1]]))
                    }
                }
            }
            self.pairs = pairs
        }

        func similarity(to other: Profile) -> Double {
            guard !pairs.isEmpty, !other.pairs.isEmpty else { return 0 }
            return 2 * Double(pairs.intersection(other.pairs).count) / Double(pairs.count + other.pairs.count)
        }
    }
}
