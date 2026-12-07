import Foundation
import Observation

/// 単語（音節）単位の歌詞
struct LyricWord: Equatable, Sendable, Codable {
    let start: Double
    let end: Double
    var text: String

    func progress(at time: Double) -> Double {
        guard end > start else { return time >= start ? 1 : 0 }
        return min(1, max(0, (time - start) / (end - start)))
    }
}

struct LyricLine: Identifiable, Equatable, Sendable, Codable {
    enum Side: String, Sendable, Codable { case leading, trailing }

    let id: Int
    let time: Double
    let text: String
    var endTime: Double?
    /// 単語単位のタイミング（行単位の歌詞では空）
    var words: [LyricWord]
    /// バックコーラス
    var background: [LyricWord]
    var backgroundText: String
    /// デュエットで2人目の歌い手は右寄せ
    var side: Side
    /// 翻訳（Apple Music のように原文の下に小さく出す）
    var translation: String?
    /// 取得元の歌詞に付いていた翻訳の言語（lrc.red の TTML の "en-US" など）。分からなければ nil
    var translationLanguage: String?

    init(id: Int, time: Double, text: String, endTime: Double? = nil, words: [LyricWord] = [],
         background: [LyricWord] = [], backgroundText: String = "", side: Side = .leading,
         translation: String? = nil, translationLanguage: String? = nil) {
        self.id = id
        self.time = time
        self.text = text
        self.endTime = endTime
        self.words = words
        self.background = background
        self.backgroundText = backgroundText
        self.side = side
        self.translation = translation
        self.translationLanguage = translationLanguage
    }

    /// 「原文^翻訳」のように1行に続けて入っている翻訳を、原文と翻訳に分ける。
    /// 単語単位の歌詞では "^" を含む単語で切り、それ以降の単語を翻訳として扱う
    func separatingInlineTranslation() -> LyricLine {
        guard let caret = text.firstIndex(of: "^") else { return self }
        let original = text[..<caret].trimmingCharacters(in: .whitespacesAndNewlines)
        let inline = text[text.index(after: caret)...].trimmingCharacters(in: .whitespacesAndNewlines)

        var keptWords = words
        if let index = words.firstIndex(where: { $0.text.contains("^") }) {
            keptWords = Array(words[..<index])
            var word = words[index]
            if let wordCaret = word.text.firstIndex(of: "^") {
                word.text = String(word.text[..<wordCaret])
                if !word.text.trimmingCharacters(in: .whitespaces).isEmpty { keptWords.append(word) }
            }
            if let last = keptWords.indices.last {
                keptWords[last].text = keptWords[last].text.replacingOccurrences(
                    of: #"\s+$"#, with: "", options: .regularExpression)
            }
        }
        var line = LyricLine(id: id, time: time, text: original, endTime: endTime, words: keptWords,
                             background: background, backgroundText: backgroundText, side: side,
                             translation: translation, translationLanguage: translationLanguage)
        if line.translation == nil, !inline.isEmpty { line.translation = inline }
        return line
    }

    var isInterlude: Bool { text.isEmpty && backgroundText.isEmpty }
    var isWordSynced: Bool { !words.isEmpty }

    /// 次の行の歌い始めの何秒前に、次の行へ移るか（秒）。
    /// 行の動き（`LyricsMotion`。Apple Music と同じばねと、行ごとの時間差）で、次の行がこの時間で 9 割ほど
    /// 動き終わる頃に歌い始める。Apple Music は 0.65 秒ほど前に移るが、テンポの速い曲では行を歌い終わる前に
    /// 移ってしまい、移る前に塗り終えるための先走り（`KaraokeRenderer.clock`）が大きくなるので、短めにする。
    /// 基準の補正（`LyricsStore.baseOffset`）を 0.4 秒から小さくしたときに、行の移り始めが
    /// 遅れすぎないよう、0.35 秒から 0.1 秒早めた。基準の補正を 0.0 にしたときに、さらに 0.1 秒早めた
    static let transitionDuration: Double = 0.55

    /// 歌い終わってから間奏の「•••」へ移るまで、歌い終えた行を残しておく時間（秒）。余韻
    static let interludeHold: Double = 0.5

    /// 間奏の「•••」を出しておく最短の時間（秒）。短い間奏では余韻をこれに収まるだけ縮める
    static let minimumInterludeShown: Double = 1.0

    /// `index` の行へ移る時刻。次の行の歌い始めの `transitionDuration` 秒前（前の行が始まるより前には移らない）。
    /// 曲の途中の間奏へは、歌い終わってから `interludeHold` 秒の余韻を置いてから移る
    static func switchTime(to index: Int, in lines: [LyricLine]) -> Double {
        let early = lines[index].time - transitionDuration
        guard index > 0 else { return early }
        let normal = max(early, lines[index - 1].time)
        guard lines[index].isInterlude else { return normal }
        var held = lines[index].time + interludeHold
        if index + 1 < lines.count {
            held = min(held, lines[index + 1].time - transitionDuration - minimumInterludeShown)
        }
        return max(normal, held)
    }

    /// 画面で「いま歌っている行」として強調する行。
    /// Apple Music と同じく、次の行へ移る動きがほぼ終わる頃に次の行を歌い始めるよう、
    /// 次の行の歌い始めの少し前（`switchTime`）に次の行へ移る。間奏の余韻の間は、歌い終えた行のまま
    static func displayIndex(in lines: [LyricLine], at time: Double) -> Int? {
        let current = activeIndex(in: lines, at: time)
        var index = min((current ?? -1) + 1, lines.count - 1)
        while index >= 0, time < switchTime(to: index, in: lines) { index -= 1 }
        return index >= 0 ? index : nil
    }

    /// time 以前で最後に始まった行
    static func activeIndex(in lines: [LyricLine], at time: Double) -> Int? {
        var low = 0, high = lines.count - 1
        var answer: Int?
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= time {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }

    /// 時刻順に並べ、前奏と長い間奏に「•••」の行を入れて、IDを振り直す
    static func finalize(_ input: [LyricLine]) -> [LyricLine] {
        let sorted = input.map { $0.separatingInlineTranslation() }.sorted { $0.time < $1.time }
        var result: [LyricLine] = []
        if let first = sorted.first, first.time > 4, !first.isInterlude {
            result.append(LyricLine(id: 0, time: 0, text: ""))
        }
        for (index, line) in sorted.enumerated() {
            result.append(line)
            guard !line.isInterlude, let end = line.endTime, index + 1 < sorted.count else { continue }
            if sorted[index + 1].time - end > 5 {
                result.append(LyricLine(id: 0, time: end, text: ""))
            }
        }
        return result.enumerated().map { offset, line in
            LyricLine(id: offset, time: line.time, text: line.text, endTime: line.endTime, words: line.words,
                      background: line.background, backgroundText: line.backgroundText, side: line.side,
                      translation: line.translation, translationLanguage: line.translationLanguage)
        }
    }
}

// MARK: - Sources

enum LyricsSource: String, Sendable, Codable {
    case lrcRed = "lrc.red"
    /// LiriQo 経由の歌詞は、どの取得元のものかも表示する
    case liriqoAppleMusic = "LiriQo(Apple Music)"
    case liriqoUnison = "LiriQo(Unison)"
    case liriqoPetitLyrics = "LiriQo(PetitLyrics)"
    case liriqoLRCLIB = "LiriQo(LRCLIB)"
    case liriqoYouTubeMusic = "LiriQo(YouTube Music)"
    case liriqoKuGou = "LiriQo(KuGou)"
    /// 以前に保存した歌詞（取得元が分からないもの）を読むために残す
    case liriqo = "LiriQo"

    /// 歌詞の下のクレジットに付けるリンク（lrc.red は利用規約でリンクが必須）
    var link: URL? {
        switch self {
        case .lrcRed: return URL(string: "https://lrc.red")
        default: return nil
        }
    }
}

enum LyricsService {
    /// 以前は設定で取得元（Better Lyrics・LRCLIB・Karalyr）を選べたが、いまは使わない。古い設定値が残っていても使わないよう消す
    static func removeLegacySourceSettings() {
        for key in ["useBetterLyrics", "debug.disableLRCLIB", "debug.disableKaralyr"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// 別の表記（日本語表記・英語表記）が分かるのを待つ長さ（秒）。普段は保存済みですぐ分かる
    private static let alternateNamesWait: Double = 4

    /// 歌詞を探す（選び方は `LiriQoClient.select`）
    /// 1. 再生元の名前に加え、Apple のカタログで別の表記（日本語表記・英語表記）を調べる
    /// 2. すべての表記で、Deezer と lrc.red から曲の ISRC を探す（`ISRCResolver`）
    /// 3. lrc.red の歌詞を ISRC で取り、同時に ISRC を付けて LiriQo（Apple Music・Unison、
    ///    最後の手段に KuGou・LRCLIB・YouTube Music）に問い合わせる。
    ///    LiriQo は ISRC が無いと曲名から割り出し、別の版（Sped Up など）の歌詞を返すことがあるため
    /// 4. LiriQo が Apple Music の歌詞を返さず、lrc.red にも単語単位の歌詞が無ければ、
    ///    ISRC を付けずに（または別の表記で）もう一度 LiriQo に問い合わせる。
    ///    LiriQo の Apple Music は、問い合わせ方によって見つかったり見つからなかったりするため
    ///    （46 曲で、どれか 1 つの問い合わせ方だけでは 26〜38 曲、合わせると 43 曲）
    static func lookup(title: String, artist: String, album: String, duration: Double,
                       catalogSongID: String? = nil) async -> (LyricsStore.State, LyricsSource?) {
        let result = await lookupForSaving(title: title, artist: artist, album: album, duration: duration,
                                           catalogSongID: catalogSongID)
        return (result.state, result.source)
    }

    /// `lookup` と同じだが、結果を端末に保存してよいかも返す
    /// （LiriQo が答えなかったときの「見つからない」は保存しない。LiriQo が戻れば、次に再生したときに見つかるかもしれないため）
    static func lookupForSaving(title: String, artist: String, album: String, duration: Double,
                                catalogSongID: String? = nil)
        async -> (state: LyricsStore.State, source: LyricsSource?, saveable: Bool) {
        let primary = TrackNameVariant(title: title, artist: artist)
        // nil：回数制限などで別の表記を調べられなかった
        let others = await within(alternateNamesWait) {
            await TrackNameLocalizer.shared.alternateNames(title: title, artist: artist, album: album,
                                                           duration: duration, catalogSongID: catalogSongID)
        } ?? nil
        let names = [primary] + (others ?? []).filter { $0 != primary }
        let resolved = await ISRCResolver.resolve(names: names, duration: duration)
        if Task.isCancelled { return (.idle, nil, false) }

        let isrc = resolved.isrcs.first
        async let red: LyricsStore.State = resolved.isrcs.isEmpty
            ? (resolved.failed ? .failed : .notFound)
            : LrcRedClient.lyrics(isrcs: Array(resolved.isrcs.prefix(3)))
        async let first = LiriQoClient.fetch(title: title, artist: artist, album: album, duration: duration, isrc: isrc)
        let redState = await red
        var liriqoResult = await first

        // 2 回目の問い合わせ：1 回目に ISRC を付けたなら付けずに、付けられなかったなら別の表記で
        let retryName: TrackNameVariant? = isrc != nil ? primary : names.dropFirst().first
        if let retryName, !Task.isCancelled, needsAnotherTry(liriqoResult, red: redState) {
            let second = await LiriQoClient.fetch(title: retryName.title, artist: retryName.artist, album: album,
                                                  duration: duration, isrc: nil)
            liriqoResult = merged(liriqoResult, second)
        }

        let (state, source) = choose(redState: redState, liriqoResult: liriqoResult, isrc: isrc, title: title,
                                     duration: duration)
        var liriqoFailed = false
        if case .failed = liriqoResult { liriqoFailed = true }
        // 別の表記を調べられないまま lrc.red・Apple Music の歌詞が見つからなかったときも保存しない
        // （別の表記なら見つかるかもしれない。`LyricsStore` が少しして探し直す）
        let incomplete = others == nil && source != .lrcRed && source != .liriqoAppleMusic
        let saveable = state != .failed && state != .idle && !(state == .notFound && liriqoFailed) && !incomplete
        return (state, source, saveable)
    }

    /// LiriQo にもう一度問い合わせるか：Apple Music の歌詞が無く、lrc.red にも単語単位の歌詞が無いとき。
    /// LiriQo が落ちている（通信エラー）ときは問い合わせない
    private static func needsAnotherTry(_ result: LiriQoClient.Fetch, red: LyricsStore.State) -> Bool {
        if case .synced(let lines) = red, lines.contains(where: \.isWordSynced) { return false }
        switch result {
        case .found(let tracks):
            return !tracks.contains { $0.provider == LiriQoClient.appleMusic && LiriQoClient.hasLyrics($0) }
        case .notFound: return true
        case .failed, .cancelled: return false
        }
    }

    /// 2 回の問い合わせの候補を合わせる（選ぶときは、同じ取得元なら 1 回目の候補が先に使われる）
    private static func merged(_ a: LiriQoClient.Fetch, _ b: LiriQoClient.Fetch) -> LiriQoClient.Fetch {
        switch (a, b) {
        case (.found(let x), .found(let y)): return .found(x + y)
        case (.found, _): return a
        case (_, .found): return b
        default: return a
        }
    }

    /// `work` の結果。`seconds` 秒たっても終わらなければ nil
    private static func within<T: Sendable>(_ seconds: Double,
                                            _ work: @escaping @Sendable () async -> T) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private static func choose(redState: LyricsStore.State, liriqoResult: LiriQoClient.Fetch, isrc: String?,
                               title: String, duration: Double) -> (LyricsStore.State, LyricsSource?) {
        if Task.isCancelled { return (.idle, nil) }

        var redLines: [LyricLine]?
        var redPlain: [String]?
        if case .synced(let lines) = redState { redLines = lines }
        if case .plain(let text) = redState { redPlain = text }
        var tracks: [LiriQoClient.Track] = []
        if case .found(let found) = liriqoResult { tracks = found }
        if let (state, source) = LiriQoClient.select(lrcRed: redLines, lrcRedPlain: redPlain, tracks: tracks,
                                                     duration: duration, title: title, isrc: isrc) {
            return (state, source)
        }
        // 両方とも通信エラーのときだけ「失敗」（保存せず、少しして探し直す）。
        // どちらか一方でも答えて無かったなら「見つからない」
        if case .failed = liriqoResult, redState == .failed { return (.failed, nil) }
        return (.notFound, nil)
    }
}

/// 歌詞を探すときの曲名・アーティスト名の整え方
enum LyricsQuery {
    /// 曲名から取り除く「(feat. …)」「- Remastered」など（検索結果の曲名 1 つずつにも使うので、組み立ては 1 回だけ）
    private static let decorations: [NSRegularExpression] = [
        #"\s*[\(\[（【][^\)\]）】]*(feat|ft\.|with |remaster|version|ver\.|edit|mix|live|mono|stereo|bonus|single|from)[^\)\]）】]*[\)\]）】]"#,
        #"\s+-\s+.*(remaster|version|edit|mix|live|mono|single).*$"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    static func clean(_ title: String) -> String {
        var t = title
        for regex in decorations {
            t = regex.stringByReplacingMatches(in: t, range: NSRange(location: 0, length: (t as NSString).length), withTemplate: "")
        }
        let trimmed = t.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? title : trimmed
    }

    static func primaryArtist(_ artist: String) -> String {
        let separators = [", ", " & ", " feat. ", " ft. ", "、", " x ", " × ", " / "]
        var result = artist
        for separator in separators {
            if let range = result.range(of: separator, options: .caseInsensitive) {
                result = String(result[..<range.lowerBound])
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    // MARK: 別の版を見分ける

    /// 曲名の括弧書きや「 - 」のあとに付く、別の版の印。
    /// 言語違いの版（「(English Version)」「(Japanese ver.)」など）は録音も歌詞も別物なので、これも別の版とみなす。
    /// 英字の印は単語として比べる（「live」が「Alive」に、「en」が「Golden」に当たらないように）
    /// 同じ意味の印は 1 組にまとめる（再生中が「(English Version)」なら、候補の「(Eng Ver.)」は同じ版）
    private static let versionMarkers: [[String]] = [
        ["sped up", "speed up"], ["slowed"], ["reverb"], ["nightcore"], ["remix"], ["live"], ["acoustic"],
        ["instrumental", "inst", "インスト"], ["karaoke", "カラオケ"], ["8d"], ["a cappella", "acapella"],
        ["english", "eng", "en", "英語"], ["japanese", "jp", "jpn", "日本語"], ["korean", "kr", "kor", "韓国語"],
        ["chinese", "mandarin", "cantonese", "cn", "中国語"], ["spanish"], ["french"], ["german"], ["portuguese"],
        ["italian"], ["thai"], ["indonesian"], ["vietnamese"],
    ]
    private static let versionDecorations: [NSRegularExpression] = [
        #"[\(\[（【]([^\)\]）】]*)[\)\]）】]"#,
        #"\s-\s(.+)$"#,
        #"\s-([^-]+)-\s*$"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    /// 候補の曲名（`candidate`）の括弧書きなどに、再生中の曲名（`title`）に無い版の印があるか
    /// （例：「Magnetic (Sped Up)」は「Magnetic」とは別の版。「Magnetic (Sped Up)」を再生中なら同じ版。
    ///   「Sparkle (English Version)」は「Sparkle (Original Version)」とは別の版）
    static func isDifferentVersion(_ candidate: String?, of title: String) -> Bool {
        guard let candidate, !candidate.isEmpty else { return false }
        let range = NSRange(location: 0, length: (candidate as NSString).length)
        let decorations = versionDecorations.flatMap { regex in
            regex.matches(in: candidate, range: range).map { (candidate as NSString).substring(with: $0.range(at: 1)) }
        }
        return versionMarkers.contains { group in
            group.contains { marker in decorations.contains { has(marker, in: $0) } }
                && !group.contains { has($0, in: title) }
        }
    }

    private static func has(_ marker: String, in text: String) -> Bool {
        guard marker.unicodeScalars.allSatisfy(\.isASCII) else { return text.contains(marker) }
        func words(_ s: String) -> String {
            " " + s.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "
        }
        return words(text).contains(words(marker))
    }
}

// MARK: - Store

@Observable @MainActor
final class LyricsStore {
    enum State: Equatable {
        case idle, loading
        case synced([LyricLine])
        case plain([String])
        case instrumental, notFound, failed

        var isSynced: Bool {
            if case .synced = self { return true }
            return false
        }
    }

    private(set) var state: State = .idle
    private(set) var source: LyricsSource?

    /// Gemini での翻訳の状態（歌詞の画面の一番下に出す）
    enum TranslationStatus: Equatable {
        case none
        case translating
        /// model：訳したモデル（以前に保存した翻訳では分からないので nil）
        case translated(language: String, model: String?)
        case failed(String)
    }
    private(set) var translationStatus: TranslationStatus = .none
    /// 常にかける基準の補正（秒）。プラスで歌詞を早めに進める。画面に出す補正値はこれを 0.0 として表す。
    /// 再生位置は秒未満まで推定していて、録音で測ると音と 0.05 秒以内で合っている（2026-12-06）。
    /// 一時は見た目の好みとして 0.1 秒早めていたが、いまは早めずに再生位置どおりにしている
    static let baseOffset = 0.0

    /// 利用者が設定する補正（秒、基準からの差）。プラスで歌詞が早く進む
    private(set) var offset: Double = LyricsStore.loadOffset()

    /// 実際に歌詞の表示にかける補正（基準 + 利用者の補正）
    var timingOffset: Double { Self.baseOffset + offset }

    private static let offsetKey = "lyricsOffsetAdjustment"

    /// 以前の保存値（"lyricsOffset" は実際にかける補正そのもの）があれば、基準からの差に置き換えて引き継ぐ
    private static func loadOffset() -> Double {
        let defaults = UserDefaults.standard
        if let value = defaults.object(forKey: offsetKey) as? Double { return value }
        guard let legacy = defaults.object(forKey: "lyricsOffset") as? Double else { return 0 }
        let migrated = ((legacy - baseOffset) * 10).rounded() / 10
        defaults.set(migrated, forKey: offsetKey)
        defaults.removeObject(forKey: "lyricsOffset")
        return migrated
    }

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var translationTask: Task<Void, Never>?
    /// 次の翻訳だけ、保存した訳を使わない
    @ObservationIgnored private var skipSavedTranslation = false
    /// 翻訳を付ける前の歌詞（設定を変えたときに付け直すため）
    @ObservationIgnored private var untranslatedLines: [LyricLine]?
    @ObservationIgnored private var cache: [String: (State, LyricsSource?)] = [:]
    @ObservationIgnored private var currentKey: String?
    @ObservationIgnored private var lastRequest: (title: String, artist: String, album: String, duration: Double,
                                                  catalogSongID: String?)?

    var hasSyncedLyrics: Bool { state.isSynced }

    func setOffset(_ value: Double) {
        offset = (value * 10).rounded() / 10
        UserDefaults.standard.set(offset, forKey: Self.offsetKey)
    }

    /// 端末に保存するときのキー。取得元の設定ごとに分ける
    /// （v7: 最後の手段に KuGou を足したので、それ以前に保存した歌詞〈特に「見つからない」〉は使わない）
    /// （v8: Apple Music のバックコーラスが本編の行になっていたのを直したので、それ以前に保存した歌詞は使わない）
    /// （v9: LiriQo が別の版〈Sped Up など〉の歌詞を返していたのを直したので、それ以前に保存した歌詞は使わない）
    /// （v11: Unison などの歌詞の時刻を Apple Music に合わせてずらすのをやめたので、それ以前に保存した歌詞は使わない）
    /// （v12: Apple Music の時刻なしの歌詞を、ほかの取得元の時刻付きの歌詞より優先するようにしたので、それ以前に保存した歌詞は使わない）
    /// （v13: v12 の優先を戻し、ほかの取得元の時刻付きの歌詞を先に使うようにしたので、それ以前に保存した歌詞は使わない）
    /// （v14: ほかに歌詞が無いときの最後の手段として PetitLyrics を戻したので、それ以前の「見つからない」は使わない）
    private static func diskKey(_ key: String) -> String {
        "v14|\(key)"
    }

    func load(title: String, artist: String, album: String, duration: Double, catalogSongID: String? = nil) {
        let key = "\(title)|\(artist)".lowercased()
        guard key != currentKey else { return }
        currentKey = key
        lastRequest = (title, artist, album, duration, catalogSongID)
        task?.cancel()
        resetTranslation()

        guard !title.isEmpty else {
            state = .idle
            source = nil
            return
        }
        if let cached = cache[key] {
            show(cached.0, source: cached.1)
            return
        }

        state = .loading
        source = nil
        let diskKey = Self.diskKey(key)
        task = Task { [weak self] in
            // 端末に保存してあれば、通信せずにそれを使う
            if let saved = await LyricsDiskCache.shared.load(diskKey) {
                guard let self, !Task.isCancelled, self.currentKey == key else { return }
                self.cache[key] = saved
                self.show(saved.0, source: saved.1)
                return
            }
            // 取得元が落ちているとき、別の表記を調べられなかったときなど（保存できない結果のとき）は、
            // 同じ曲を再生している間、間をあけて探し直す
            let retryDelays: [Double] = [10, 20, 40, 80, 160, 300]
            for attempt in 0... {
                let (result, source, saveable) = await LyricsService.lookupForSaving(
                    title: title, artist: artist, album: album, duration: duration, catalogSongID: catalogSongID)
                guard let self, !Task.isCancelled, self.currentKey == key else { return }
                if saveable {
                    self.cache[key] = (result, source)
                    await LyricsDiskCache.shared.save(diskKey, state: result, source: source)
                }
                self.show(result, source: source)
                guard !saveable, result != .idle else { return }
                try? await Task.sleep(for: .seconds(retryDelays[min(attempt, retryDelays.count - 1)]))
                if Task.isCancelled { return }
            }
        }
    }

    /// 取得したままの時間同期の歌詞（取得元の翻訳を含む）。翻訳の設定を変えたときに付け直すため
    @ObservationIgnored private var fetchedLines: [LyricLine]?
    /// 歌詞を表示し、必要なら翻訳を始める
    private func show(_ newState: State, source: LyricsSource?) {
        if case .synced(let lines) = newState {
            fetchedLines = lines
            state = .synced(Self.keepingTargetTranslations(lines))
        } else {
            fetchedLines = nil
            state = newState
        }
        self.source = source
        translateIfNeeded()
    }

    /// 取得元の翻訳（lrc.red の英訳など）のうち、設定の「翻訳先の言語」と違う言語のものを外す。
    /// 外した曲は、翻訳がオンなら Gemini で翻訳先の言語に訳す
    private static func keepingTargetTranslations(_ lines: [LyricLine]) -> [LyricLine] {
        let target = LyricsTranslator.targetLanguage
        return lines.map { line in
            guard let language = line.translationLanguage,
                  !LyricsTranslator.isSameLanguage(language, target) else { return line }
            var line = line
            line.translation = nil
            return line
        }
    }

    private func resetTranslation() {
        translationTask?.cancel()
        translationTask = nil
        untranslatedLines = nil
        translationStatus = .none
    }

    /// 翻訳の設定（オン・オフ、言語、API キー）を変えたときに、いまの歌詞の翻訳を付け直す
    func refreshTranslation() {
        let lines = untranslatedLines
        resetTranslation()
        if let fetchedLines {
            state = .synced(Self.keepingTargetTranslations(fetchedLines))
        } else if let lines {
            state = .synced(lines)
        }
        translateIfNeeded()
    }

    /// 保存した訳を使わずに、いまの曲をもう一度訳す（再生画面の「…」メニューから）
    func retranslate() {
        skipSavedTranslation = true
        refreshTranslation()
    }

    /// 訳し直せる状態か（翻訳が表示されている、または失敗している）
    var canRetranslate: Bool {
        switch translationStatus {
        case .translated, .failed: return true
        case .none, .translating: return false
        }
    }

    /// 翻訳に失敗していたら、もう一度試す（歌詞の画面を開いたとき）
    func retryTranslationIfFailed() {
        if case .failed = translationStatus { refreshTranslation() }
    }

    /// 時間同期の歌詞を Gemini で訳して、各行の下に付ける。
    /// 歌詞にもともと翻訳が付いている曲、歌詞が翻訳先の言語で書かれている曲は訳さない
    private func translateIfNeeded() {
        guard case .synced(let lines) = state, let key = currentKey,
              LyricsTranslator.isEnabled, let apiKey = LyricsTranslator.apiKey,
              !lines.contains(where: { !($0.translation ?? "").isEmpty }) else { return }
        let targets = lines.filter { !$0.isInterlude && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        let texts = targets.map(\.text)
        let language = LyricsTranslator.targetLanguage
        guard LyricsTranslator.needsTranslation(texts, to: language) else { return }

        untranslatedLines = lines
        // 歌詞の本文も鍵に含める（歌詞が取り直されて変わったら訳し直す）
        let cacheKey = "v6|\(language)|\(key)|\(texts.joined(separator: "\n"))"
        translationTask = Task { [weak self] in
            let useSaved = !(self?.skipSavedTranslation ?? false)
            self?.skipSavedTranslation = false
            var translated = useSaved ? await LyricsDiskCache.shared.loadTranslation(cacheKey) : nil
            if translated == nil {
                guard let self, !Task.isCancelled, self.currentKey == key else { return }
                self.translationStatus = .translating
                do {
                    let result = try await LyricsTranslator.translate(texts, to: language, apiKey: apiKey)
                    await LyricsDiskCache.shared.saveTranslation(cacheKey, lines: result.lines, model: result.model)
                    translated = (result.lines, result.model)
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled, self.currentKey == key else { return }
                    self.translationStatus = .failed(error.localizedDescription)
                    return
                }
            }
            guard let self, !Task.isCancelled, self.currentKey == key, let translated else { return }
            var byID: [Int: String] = [:]
            for (line, text) in zip(targets, translated.lines) where !text.isEmpty && text != line.text {
                byID[line.id] = text
            }
            self.state = .synced(lines.map { line in
                var line = line
                line.translation = byID[line.id]
                return line
            })
            self.translationStatus = .translated(language: language, model: translated.model)
        }
    }

    func retry() {
        guard let request = lastRequest else { return }
        let key = "\(request.title)|\(request.artist)".lowercased()
        cache[key] = nil
        let diskKey = Self.diskKey(key)
        currentKey = nil
        // 保存してある結果を消し終えてから取り直す（先に読むと、消す前の古い結果を使ってしまう）
        Task {
            await LyricsDiskCache.shared.remove(diskKey)
            self.load(title: request.title, artist: request.artist, album: request.album, duration: request.duration,
                      catalogSongID: request.catalogSongID)
        }
    }

    func clear() {
        task?.cancel()
        resetTranslation()
        currentKey = nil
        state = .idle
        source = nil
    }

    /// メモリと端末に保存した歌詞をすべて消して、いまの曲の歌詞を取り直す
    func clearAllCaches() async {
        cache.removeAll()
        await LyricsDiskCache.shared.removeAll()
        guard let request = lastRequest else { return }
        currentKey = nil
        load(title: request.title, artist: request.artist, album: request.album, duration: request.duration,
             catalogSongID: request.catalogSongID)
    }
}
