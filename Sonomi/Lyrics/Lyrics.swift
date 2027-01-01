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
    /// 遅れすぎないよう、0.35 秒から 0.1 秒早めた。基準の補正を 0.0 にしたときに、さらに 0.1 秒早めた。
    /// 次の行が動いている途中から塗り始めてよいことになったので、0.55 秒から 0.4 秒にした（2026-12-12）。
    /// その後、行の動きが歌い始めより前に落ち着くよう、0.6 秒にした（同日）。さらに 0.5 秒にした（同日）
    static let transitionDuration: Double = 0.5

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

    /// 次の行とこれだけ（秒）以上重なる行は、歌い終えるまで次の行と一緒に強調する（2 行にわたって表示する）
    static let overlapToShowTogether: Double = 0.5

    /// 本編の歌詞を歌い終える時刻（単語単位なら最後の単語の終わり）。バックコーラスは含めない。
    /// 単語の時刻が無い行の `endTime` にはバックコーラスの分も入っているので、バックコーラスの前までとし、
    /// 本編がいつ終わるか分からない行（バックコーラスだけの行など）は nil
    /// （歌詞の画面で毎コマ呼ばれるので、配列を作らずに最大を探す）
    var vocalEnd: Double? {
        if let end = words.lazy.map(\.end).max() { return end }
        guard let backing = background.lazy.map(\.start).min() else { return endTime }
        guard !text.isEmpty, backing > time else { return nil }
        return min(endTime ?? backing, backing)
    }

    /// バックコーラスを歌い終える時刻
    var backingEnd: Double? { background.lazy.map(\.end).max() }

    /// バックコーラスがまだ残っているか。行が送られた後も、歌い終わるまではバックコーラスだけを光らせておく
    func isSingingBacking(at time: Double) -> Bool { backingEnd.map { time < $0 } ?? false }

    /// `index` の行を、次の行に移っても強調したままにしておく時刻（本編を歌い終える時刻）。
    /// 残すのは、本編が次の行と `overlapToShowTogether` 秒以上重なるときだけ。次の行へ移るときに強調を終えてよければ nil。
    /// バックコーラスだけが残っているときは 2 行にせず、送られた行の中で塗り続ける（`isSingingBacking`）
    static func heldUntil(_ index: Int, in lines: [LyricLine]) -> Double? {
        guard index + 1 < lines.count, !lines[index].isInterlude, !lines[index + 1].isInterlude else { return nil }
        return lines[index].vocalEnd.flatMap {
            $0 - lines[index + 1].time >= overlapToShowTogether ? $0 : nil
        }
    }

    /// 各行を画面の基準の高さ（いまの行の位置）に置き始める時刻。
    /// ふつうは `switchTime` だが、前の行が重なって歌い続けている間は、前の行を基準の高さに残して
    /// 次の行をその下に並べる（2 行とも見えるように）。前の行を歌い終えたら次の行へ移る。
    /// 強調するのは 2 行までなので、さらに次の行へ移るとき（2 行目が送られるとき）は、
    /// 前の行がまだ歌い終わっていなくても一緒に送る
    static func anchorSwitchTimes(in lines: [LyricLine]) -> [Double] {
        var result: [Double] = []
        result.reserveCapacity(lines.count)
        for index in lines.indices {
            var at = switchTime(to: index, in: lines)
            if index > 0, let end = heldUntil(index - 1, in: lines) {
                at = max(at, end)
                if index + 1 < lines.count { at = min(at, switchTime(to: index + 1, in: lines)) }
            }
            if index > 0 { at = max(at, result[index - 1]) }
            result.append(at)
        }
        return result
    }

    /// 画面で強調する行（歌っている行）。ふつうは `displayIndex` の 1 行だが、前の行と 0.5 秒以上重なっている間は
    /// 前の行も含める（2 行まで）。`anchor` は基準の高さに置く行（強調する行のうち上の行）
    struct Focus: Equatable {
        var latest: Int?
        var anchor: Int?
        var active: Set<Int>

        static let none = Focus(latest: nil, anchor: nil, active: [])
    }

    static func focus(in lines: [LyricLine], at time: Double, anchorSwitchTimes: [Double]) -> Focus {
        guard let latest = displayIndex(in: lines, at: time) else { return .none }
        var active: Set<Int> = [latest]
        if latest > 0, time < anchorSwitchTimes[latest], let end = heldUntil(latest - 1, in: lines), time < end {
            active.insert(latest - 1)
            return Focus(latest: latest, anchor: latest - 1, active: active)
        }
        return Focus(latest: latest, anchor: latest, active: active)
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

    /// 空白だけの単語を除いた単語（LyricsDB には、行の終わりに空白だけの単語が付いている曲がある）
    private var sungWords: [LyricWord] { words.filter { !$0.text.allSatisfy(\.isWhitespace) } }

    /// 単語の時刻が、行の時刻を均等に割っただけのものか。均等なら、実際の歌い方とは合わない。
    /// 割り方は、単語ごとに同じ長さ、文字数に比例（空白は数えない・数える）のどれか。
    /// 2 語以下の行は、たまたま同じ長さになりやすいので調べない（nil）
    private var hasEvenlySplitWords: Bool? {
        let sung = sungWords
        guard sung.count >= 3 else { return nil }
        let total = sung.reduce(0) { $0 + $1.end - $1.start }
        guard total > 0 else { return nil }
        let weights: [(String) -> Int] = [{ _ in 1 }, { $0.filter { !$0.isWhitespace }.count }, { $0.count }]
        return weights.contains { weight in
            let counts = sung.map { Double(weight($0.text)) }
            let unit = total / counts.reduce(0, +)
            // 時刻はミリ秒に丸めてあるので、その分だけ違ってもよい
            return zip(sung, counts).allSatisfy { abs($0.end - $0.start - $1 * unit) <= 0.002 }
        }
    }

    /// 均等に割った時刻でも、歌い方とのずれが目立たないほど行が短いか。長い行ほど重く数えた平均の長さで決める
    /// （短い行が多い曲に長い行が混ざっていると、ただの平均や中央値では見落とすため）。
    /// LyricsDB の均等に割った 12 曲を、ほかの取得元の単語単位の歌詞と比べると、0.3 秒以内に収まった文字は、
    /// 平均が 2.5 秒以下の 3 曲で 82〜87%、3.7 秒の「サクラキミワタシ」で 64%、7 秒を超える曲で 31〜59% だった（2027-01-01）
    private static func hasShortLines(_ lines: [LyricLine]) -> Bool {
        let lengths = lines.compactMap { line -> Double? in
            let sung = line.sungWords
            guard let first = sung.first, let last = sung.last else { return nil }
            return last.end - first.start
        }
        let total = lengths.reduce(0, +)
        guard total > 0 else { return false }
        return lengths.reduce(0) { $0 + $1 * $1 } / total <= 2.5
    }

    /// 行の時刻を均等に割っただけの「単語単位」の歌詞を、行単位の歌詞にする。
    /// 取得元は本物の単語単位と区別せずに返すので、単語の長さで見分ける。LyricsDB の 24 曲で、均等な行の割合は、
    /// 割っただけの曲（「芽吹くとき」「晩餐歌（弾き語りver）」）ではすべて、ほかの曲では多くて 7% だった（2026-12-31）
    /// - Parameter keepingShortLines: 行の短い曲（`hasShortLines`）なら、均等に割った単語のまま使うか
    private static func removingEvenlySplitWords(_ lines: [LyricLine], keepingShortLines: Bool) -> [LyricLine] {
        let judged = lines.filter { $0.hasEvenlySplitWords != nil }
        guard judged.count >= 5, judged.count(where: { $0.hasEvenlySplitWords == true }) * 2 > judged.count,
              !(keepingShortLines && hasShortLines(judged)) else { return lines }
        return lines.map { line in
            var line = line
            // 行の終わりにはバックコーラスの分も入っているので、本編の終わりにしておく
            line.endTime = line.vocalEnd
            line.words = []
            line.background = []
            return line
        }
    }

    /// 時刻順に並べ、前奏と長い間奏に「•••」の行を入れて、IDを振り直す。
    /// 見せかけの単語単位の歌詞は、行単位にする（`removingEvenlySplitWords`）
    /// - Parameter keepingShortEvenSplits: 見せかけでも、行の短い曲なら単語単位のまま使うか（確かめた LyricsDB だけ）
    static func finalize(_ input: [LyricLine], keepingShortEvenSplits: Bool = false) -> [LyricLine] {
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
        return removingEvenlySplitWords(result, keepingShortLines: keepingShortEvenSplits).enumerated().map { offset, line in
            LyricLine(id: offset, time: line.time, text: line.text, endTime: line.endTime, words: line.words,
                      background: line.background, backgroundText: line.backgroundText, side: line.side,
                      translation: line.translation, translationLanguage: line.translationLanguage)
        }
    }
}

// MARK: - Sources

enum LyricsSource: String, Sendable, Codable {
    case lyricsDB = "LyricsDB"
    case lrcRed = "lrc.red"
    /// LRCLIB に直接問い合わせて、再生中の録音のものと確かめた歌詞
    case lrclib = "LRCLIB"
    /// LiriQo 経由の歌詞は、どの取得元のものかも記録する（保存済みの歌詞の判定に使う。画面には出さない）
    case liriqoAppleMusic = "LiriQo(Apple Music)"
    /// YouTube Music の歌詞のうち、提供元が LyricFind のもの
    case liriqoLyricFind = "LiriQo(LyricFind)"
    case liriqoUnison = "LiriQo(Unison)"
    case liriqoPetitLyrics = "LiriQo(PetitLyrics)"
    case liriqoLRCLIB = "LiriQo(LRCLIB)"
    case liriqoYouTubeMusic = "LiriQo(YouTube Music)"
    case liriqoKuGou = "LiriQo(KuGou)"
    /// 以前に保存した歌詞（取得元が分からないもの）を読むために残す
    case liriqo = "LiriQo"

    /// 歌詞の下の「歌詞提供」に出す名前
    var displayName: String { [.lyricsDB, .lrcRed, .lrclib].contains(self) ? rawValue : Self.liriqo.rawValue }

    /// 優先する取得元か（LyricsDB・lrc.red・Apple Music）
    var isTopRanked: Bool { [.lyricsDB, .lrcRed, .liriqoAppleMusic].contains(self) }

    /// 歌詞の下のクレジットに付けるリンク（lrc.red は利用規約でリンクが必須）
    var link: URL? {
        switch self {
        case .lyricsDB: return URL(string: "https://lyricsdb.kollod.dev")
        case .lrcRed: return URL(string: "https://lrc.red")
        case .lrclib: return URL(string: "https://lrclib.net")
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

    /// 歌詞を探す。別の版（リマスター・再録・ライブなど）や同じ名前の別の曲の歌詞を使わないよう、
    /// 再生中の録音のものと確かめられた歌詞だけを時刻付きで使う（選び方は `RecordingMatch`・`LiriQoClient.verified`）
    /// 1. 再生中の録音を特定する：カタログから、曲名の別の表記（日本語表記・英語表記）・アルバム・ミリ秒までの長さを得る
    /// 2. Apple Music のカタログと lrc.red で曲を探し、同じ録音と確かめられた ISRC だけを残す（`ISRCResolver`）
    /// 3. LyricsDB と lrc.red の歌詞を ISRC で取り、同時に LRCLIB に直接問い合わせる（時刻を確かめるため）。
    ///    LyricsDB に時刻付きの歌詞があるか、lrc.red に単語単位の歌詞があれば、それで決まり（`needsLiriQo`）
    /// 4. 無ければ、ISRC を付けて LiriQo（Apple Music・Unison・PetitLyrics・KuGou・LRCLIB・YouTube Music）に
    ///    問い合わせる。LiriQo が同じ録音の Apple Music の歌詞を返さなければ、
    ///    ISRC を付けずに（または別の表記で）もう一度 LiriQo に問い合わせる。
    ///    LiriQo の Apple Music は、問い合わせ方によって見つかったり見つからなかったりするため
    ///    （46 曲で、どれか 1 つの問い合わせ方だけでは 26〜38 曲、合わせると 43 曲）
    /// 5. どの版のものか確かめられない歌詞しか無ければ、カタログでほかの版を探す。ほかの版が無ければその歌詞を使い、
    ///    あれば時刻の無い歌詞（文章だけ）を出す
    /// 6. どの取得元にも歌詞が無ければ、LRCLIB の同じ録音の登録で、インストゥルメンタルかを調べる。
    ///    再生中の曲名にインストゥルメンタル版の印（「(Instrumental)」など）があれば、最初からインストゥルメンタルとする
    static func lookup(_ query: SongQuery) async -> (LyricsStore.State, LyricsSource?) {
        let result = await lookupForSaving(query)
        return (result.state, result.source)
    }

    typealias Outcome = (state: LyricsStore.State, source: LyricsSource?, saveable: Bool)
    /// 途中経過の歌詞を受け取る（最終の結果より先に表示するため）
    typealias Interim = @MainActor (LyricsStore.State, LyricsSource?) -> Void

    /// `lookup` と同じだが、結果を端末に保存してよいかも返す
    /// （LiriQo が答えなかったときの「見つからない」は保存しない。LiriQo が戻れば、次に再生したときに見つかるかもしれないため）
    ///
    /// LiriQo は全取得元を待つので 10 秒以上かかる。LyricsDB も、登録の無い曲ではその場で探すので時間がかかることがある。
    /// 待つ間は、届いた中でいちばん良い歌詞を `interim` に渡す
    static func lookupForSaving(_ query: SongQuery, interim: Interim? = nil) async -> Outcome {
        let memo = ResponseMemo()
        return await withTaskCancellationHandler {
            await ResponseMemo.$current.withValue(memo) {
                await search(query, interim: interim)
            }
        } onCancel: {
            memo.cancelAll()
        }
    }

    private static func search(_ query: SongQuery, interim: Interim?) async -> Outcome {
        let title = query.title, artist = query.artist, album = query.album ?? "", duration = query.duration
        // 曲名にインストゥルメンタル版の印があれば、歌詞は探さない。歌の入った版の歌詞を
        // 曲名だけで選んでしまうことがあるため（「Lemon (Instrumental)」に KuGou の歌入りの歌詞が付いた。2026-12-12）
        if LyricsQuery.isInstrumentalVersion(title) { return (.instrumental, nil, true) }
        let primary = TrackNameVariant(title: title, artist: artist)
        // 別の表記を調べている間に、再生元の名前での曲探しを始めておく
        ISRCResolver.prewarm(primary)
        // nil：通信エラーなどで別の表記を調べられなかった
        async let alternates = within(alternateNamesWait) {
            await TrackNameLocalizer.shared.alternateNames(query)
        }
        // 曲の詳しい情報（E マークなど）を出すときと同じ問い合わせなので、1 回にまとまる
        async let catalog = within(alternateNamesWait) {
            await TrackNameLocalizer.shared.match(query)
        }
        let others = await alternates ?? nil
        let playing = PlayingRecording(title: title, artist: artist, album: album, duration: duration,
                                       match: await catalog ?? nil, catalogSongID: query.catalogSongID,
                                       others: (others ?? []).filter { $0 != primary })
        let resolved = await ISRCResolver.resolve(playing)
        if Task.isCancelled { return (.idle, nil, false) }

        let isrc = resolved.isrcs.first
        async let lrclib = LrclibClient.find(playing)
        async let red = resolved.isrcs.isEmpty
            ? (state: resolved.failed ? LyricsStore.State.failed : .notFound, isrc: nil)
            : LrcRedClient.lyrics(isrcs: Array(resolved.isrcs.prefix(5)))
        async let lyricsDB = LyricsDBClient.fetch(isrcs: resolved.isrcs, playing: playing)
        let found = await lrclib
        let redFound = await red
        var redState = redFound.state
        // 同じ録音でも、収録したアルバムによって曲の頭の長さが違うことがある。lrc.red に登録された長さが違うときは、
        // 長さまで合う LRCLIB の歌詞と時刻が食い違えば使わない
        let redLengthMatches = resolved.candidates.first { $0.isrc == redFound.isrc }?.lengthMatches != false
        if case .synced(let lines) = redState, let timed = found.timed, !redLengthMatches,
           LyricsTiming.agrees(lines, timed) == false {
            redState = .plain(lines.filter { !$0.isInterlude }.map(\.text))
        }

        // LyricsDB がすぐに答えないときだけ、届いている lrc.red の歌詞を先に出す
        let shownFirst = redState
        let early = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await report(interim, dbState: .loading, redState: shownFirst, liriqoResult: .notFound, title: title,
                         duration: duration)
        }
        let dbFound = await lyricsDB
        early.cancel()
        await early.value
        if Task.isCancelled { return (.idle, nil, false) }
        var dbState = dbFound.state
        if case .synced(let lines) = dbState, let track = dbFound.track {
            var references = found.timed.map { [$0] } ?? []
            var unsure: [[LyricLine]] = []
            if case .synced(let red) = redState { if redLengthMatches { references.append(red) } else { unsure.append(red) } }
            if !LyricsDBClient.isTimingTrusted(lines, of: track, playing, references: references, unsure: unsure) {
                dbState = .plain(lines.filter { !$0.isInterlude }.map(\.text))
            }
        }
        if !needsLiriQo(lyricsDB: dbState, lrcRed: redState) {
            let (state, source) = choose(dbState: dbState, redState: redState, liriqoResult: .notFound, title: title,
                                         duration: duration)
            return (state, source, state.isSynced)
        }

        /// LiriQo の候補を、再生中の録音のものか確かめる
        func verify(_ fetched: LiriQoClient.Fetch, otherLengths: [TrackLength]? = nil) async -> LiriQoClient.Fetch {
            var tracks: [LiriQoClient.Track] = []
            if case .found(let fetchedTracks) = fetched { tracks = fetchedTracks }
            var isrcs = Set(resolved.isrcs)
            for track in tracks where track.provider == LiriQoClient.appleMusic {
                guard let code = track.isrc, !isrcs.contains(code) else { continue }
                if await ISRCResolver.confirm(isrc: code, playing) { isrcs.insert(code) }
            }
            let usable = LiriQoClient.verified(tracks, isrcs: isrcs, lrclib: found,
                                               directTexts: [dbState, redState].compactMap(text(of:)), playing: playing,
                                               otherLengths: otherLengths)
            if !usable.isEmpty { return .found(usable) }
            if case .found = fetched { return .notFound }
            return fetched
        }
        // LiriQo を待つ間、LyricsDB・lrc.red・LRCLIB の歌詞を先に出す
        await report(interim, dbState: dbState, redState: redState, liriqoResult: await verify(.notFound), title: title,
                     duration: duration)
        let fetched = await LiriQoClient.fetch(title: title, artist: artist, album: album, duration: duration, isrc: isrc)
        var liriqoFailed = false
        if case .failed = fetched { liriqoFailed = true }
        var liriqoResult = await verify(fetched)
        var fetches = [fetched]

        // 2 回目の問い合わせ：1 回目に ISRC を付けたなら付けずに、付けられなかったなら別の表記で
        let retryName: TrackNameVariant? = isrc != nil ? primary : playing.names.dropFirst().first
        if let retryName, !Task.isCancelled, !liriqoFailed, needsAnotherTry(liriqoResult) {
            // 2 回目を待つ間、1 回目までで選べる歌詞（Unison など）を出しておく
            await report(interim, dbState: dbState, redState: redState, liriqoResult: liriqoResult, title: title,
                         duration: duration)
            let second = await LiriQoClient.fetch(title: retryName.title, artist: retryName.artist, album: album,
                                                  duration: duration, isrc: nil)
            liriqoResult = merged(liriqoResult, await verify(second))
            fetches.append(second)
        }

        // 時刻付きの歌詞はあるのに、どの版のものか確かめられなかったとき：ほかの版がカタログに無ければ、再生中の録音のもの
        var catalogFailed = false
        if !Task.isCancelled, !dbState.isSynced, !redState.isSynced, found.timed == nil, !hasTimed(liriqoResult),
           fetches.contains(where: hasTimed) {
            await report(interim, dbState: dbState, redState: redState, liriqoResult: liriqoResult, title: title,
                         duration: duration)
            let catalog = await within(alternateNamesWait) {
                await TrackNameLocalizer.shared.recordings(of: playing.names)
            } ?? nil
            if let catalog {
                if let others = RecordingMatch.otherLengths(catalog: catalog, also: resolved.known, playing) {
                    var checked = LiriQoClient.Fetch.notFound
                    for fetch in fetches { checked = merged(checked, await verify(fetch, otherLengths: others)) }
                    liriqoResult = checked
                }
            } else {
                catalogFailed = true
            }
        }

        var (state, source) = choose(dbState: dbState, redState: redState, liriqoResult: liriqoResult, title: title,
                                     duration: duration)
        // どの取得元にも歌詞が無かったときだけ、インストゥルメンタルとする（歌詞が 1 つでもあれば必ず歌詞を出す）
        if state == .notFound, !liriqoFailed, found.isInstrumental { state = .instrumental }
        // 取得元が落ちていたり、別の表記を調べられなかったりしたときは、もっと良い歌詞があるかもしれないので保存しない
        // （`LyricsStore` が少しして探し直す）。LyricsDB・lrc.red・Apple Music の歌詞なら、それより良いものはまず無い
        let incomplete = others == nil || dbState == .failed || liriqoFailed || catalogFailed || resolved.failed
            || (found.failed && !state.isSynced)
        let isBest = state.isSynced && source?.isTopRanked == true && dbState != .failed
        let saveable = state != .failed && state != .idle && (isBest || !incomplete)
        return (state, source, saveable)
    }

    private static func text(of state: LyricsStore.State) -> [String]? {
        switch state {
        case .synced(let lines): return lines.map(\.text).filter { !$0.isEmpty }
        case .plain(let text): return text
        default: return nil
        }
    }

    /// ここまでに届いた分で選べる歌詞があれば、途中経過として渡す
    private static func report(_ interim: Interim?, dbState: LyricsStore.State, redState: LyricsStore.State,
                               liriqoResult: LiriQoClient.Fetch, title: String, duration: Double) async {
        guard let interim, !Task.isCancelled else { return }
        let (state, source) = choose(dbState: dbState, redState: redState, liriqoResult: liriqoResult, title: title,
                                     duration: duration)
        switch state {
        case .synced, .plain: await interim(state, source)
        default: break
        }
    }

    /// LiriQo に問い合わせるか：LyricsDB に時刻付きの歌詞が無く、lrc.red にも単語単位の歌詞が無いとき
    static func needsLiriQo(lyricsDB: LyricsStore.State, lrcRed: LyricsStore.State) -> Bool {
        if lyricsDB.isSynced { return false }
        if case .synced(let lines) = lrcRed { return !lines.contains(where: \.isWordSynced) }
        return true
    }

    /// LiriQo にもう一度問い合わせるか：Apple Music の歌詞が無いとき。
    /// LiriQo が落ちている（通信エラー）ときは問い合わせない
    private static func needsAnotherTry(_ result: LiriQoClient.Fetch) -> Bool {
        switch result {
        case .found(let tracks):
            return !tracks.contains { $0.provider == LiriQoClient.appleMusic && LiriQoClient.hasLyrics($0) }
        case .notFound: return true
        case .failed, .cancelled: return false
        }
    }

    /// 使う取得元の、時刻付きの歌詞があるか
    private static func hasTimed(_ fetch: LiriQoClient.Fetch) -> Bool {
        guard case .found(let tracks) = fetch else { return false }
        return tracks.contains { track in
            LiriQoClient.allowedProviders.contains(track.provider) && track.syncLevel != "plain" && track.timed?.isEmpty == false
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

    private static func choose(dbState: LyricsStore.State, redState: LyricsStore.State, liriqoResult: LiriQoClient.Fetch,
                               title: String, duration: Double) -> (LyricsStore.State, LyricsSource?) {
        if Task.isCancelled { return (.idle, nil) }

        func timed(_ state: LyricsStore.State) -> [LyricLine]? {
            if case .synced(let lines) = state { return lines }
            return nil
        }
        func plain(_ state: LyricsStore.State) -> [String]? {
            if case .plain(let text) = state { return text }
            return nil
        }
        var tracks: [LiriQoClient.Track] = []
        if case .found(let found) = liriqoResult { tracks = found }
        if let (state, source) = LiriQoClient.select(lyricsDB: timed(dbState), lyricsDBPlain: plain(dbState),
                                                     lrcRed: timed(redState), lrcRedPlain: plain(redState),
                                                     tracks: tracks, duration: duration, title: title) {
            return (state, source)
        }
        // すべて通信エラーのときだけ「失敗」（保存せず、少しして探し直す）。
        // どれか 1 つでも答えて無かったなら「見つからない」
        if case .failed = liriqoResult, redState == .failed, dbState == .failed { return (.failed, nil) }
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

    /// インストゥルメンタル版の印（曲名の括弧書きや「 - 」のあとに付くもの）
    private static let instrumentalMarkers = ["instrumental", "inst", "インスト", "off vocal", "karaoke", "カラオケ"]

    /// 曲名の括弧書きなどに、インストゥルメンタル版の印があるか
    /// （例：「Lemon (Instrumental)」「アイドル - Off Vocal」。括弧の外の言葉は曲名の一部かもしれないので見ない）
    static func isInstrumentalVersion(_ title: String) -> Bool {
        let range = NSRange(location: 0, length: (title as NSString).length)
        let decorations = versionDecorations.flatMap { regex in
            regex.matches(in: title, range: range).map { (title as NSString).substring(with: $0.range(at: 1)) }
        }
        return instrumentalMarkers.contains { marker in decorations.contains { has(marker, in: $0) } }
    }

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

    /// 端末への保存と、歌詞の探し方（テストで差し替えるため）
    @ObservationIgnored private let disk: LyricsDiskCache
    @ObservationIgnored private let lookup: Lookup
    typealias Lookup = (SongQuery, LyricsService.Interim?) async -> LyricsService.Outcome

    init(disk: LyricsDiskCache = .shared,
         lookup: @escaping Lookup = { await LyricsService.lookupForSaving($0, interim: $1) }) {
        self.disk = disk
        self.lookup = lookup
    }

    private(set) var state: State = .idle
    private(set) var source: LyricsSource?

    /// 翻訳の状態（歌詞の画面の一番下に出す）
    enum TranslationStatus: Equatable {
        case none
        case translating
        /// 取得元の歌詞に付いていた、人の訳
        case provided(by: String)
        /// model：訳したモデル
        case translated(language: String, model: String)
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
    @ObservationIgnored private var cache: [String: (State, LyricsSource?)] = [:]
    @ObservationIgnored private var currentKey: String?
    @ObservationIgnored private var lastRequest: SongQuery?
    /// 読み込んだ歌詞の、翻訳先の言語
    @ObservationIgnored private var loadedLanguage = TranslationSettings.targetLanguage

    /// いまの曲の最終の結果（途中経過ではないもの）を表示したか。表示したら途中経過では置き換えない
    @ObservationIgnored private var showingFinal = false

    /// 次に流れる曲の歌詞の先読み（`prefetch`）
    private struct Prefetch {
        let key: String
        let task: Task<LyricsService.Outcome?, Never>
        /// 最終の結果の前に届いた途中経過
        var interim: (State, LyricsSource?)?
    }
    @ObservationIgnored private var prefetching: Prefetch?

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
    /// （v15: 別の版の歌詞を使わないようにし、鍵を版ごとに分けたので、それ以前に保存した歌詞は使わない）
    /// （v16: 比べる歌詞の無い曲でも出すようにし、別の版の見分け方も厳しくしたので、それ以前に保存した歌詞は使わない）
    /// （v17: LyricsDB をいちばん優先するようにしたので、それ以前に保存した歌詞は使わない）
    /// （v18: 時刻を均等に割っただけの単語単位の歌詞を行単位にし、LyricsDB の訳を付けたので、それ以前に保存した歌詞は使わない）
    /// - Parameter language: 翻訳先の言語。LyricsDB の訳はこの言語のものだけを取るので、言語ごとに分ける
    static func diskKey(_ key: String, language: String = TranslationSettings.targetLanguage) -> String {
        "v18|\(language)|\(key)"
    }

    /// 曲を区別する鍵。曲名とアーティスト名が同じでも、アルバムや版が違えば別の曲として扱う
    /// （歌い出しの時刻が違うことがあるため）。カタログの曲 ID が分かれば、それで区別する
    static func key(_ query: SongQuery) -> String {
        let song = query.catalogSongID.map { "id:\($0)" } ?? "\(query.album ?? "")|\(Int(query.duration))"
        return "\(query.title)|\(query.artist)|\(song)".lowercased()
    }

    func load(_ query: SongQuery) {
        let key = Self.key(query)
        guard key != currentKey else { return }
        currentKey = key
        lastRequest = query
        task?.cancel()
        resetTranslation()
        showingFinal = false
        // 先読みしていたのが別の曲なら、もう要らない
        if let prefetching, prefetching.key != key {
            prefetching.task.cancel()
            self.prefetching = nil
        }

        guard !query.title.isEmpty else {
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
        task = Task { [weak self, disk, lookup] in
            // 端末に保存してあれば、通信せずにそれを使う
            if let saved = await disk.load(diskKey) {
                guard let self, !Task.isCancelled, self.currentKey == key else { return }
                self.remember(saved, for: key)
                self.show(saved.0, source: saved.1)
                return
            }
            // 期限の切れた歌詞があれば、取り直す間も出しておく。途中経過では置き換えず、最終の結果だけで置き換える。
            // 取得元が落ちていて取り直せなければ、そのまま使う
            var showsExpired = false
            if let expired = await disk.load(diskKey, allowingExpired: true) {
                guard let self, !Task.isCancelled, self.currentKey == key else { return }
                self.showingFinal = true
                self.show(expired.0, source: expired.1, translating: false)
                showsExpired = true
            }
            // 先読みしている曲なら、同じ問い合わせをもう一度せずにその結果を待つ
            var adopted = await self?.adoptPrefetch(key)
            // 取得元が落ちているとき、別の表記を調べられなかったときなど（保存できない結果のとき）は、
            // 同じ曲を再生している間、間をあけて探し直す
            let retryDelays: [Double] = [10, 20, 40, 80, 160, 300]
            for attempt in 0... {
                let outcome: LyricsService.Outcome
                // 先読みの結果は、先読みが保存済み（もう一度保存すると、保存した日時が変わって期限が延びる）
                var alreadySaved = false
                if let pending = adopted {
                    outcome = pending
                    adopted = nil
                    alreadySaved = true
                } else {
                    outcome = await lookup(
                        query, { [weak self] state, source in self?.showInterim(state, source: source, for: key) })
                }
                let (result, source, saveable) = outcome
                guard let self, !Task.isCancelled, self.currentKey == key else { return }
                if saveable {
                    self.remember((result, source), for: key)
                    if !alreadySaved { await disk.save(diskKey, state: result, source: source) }
                }
                self.showingFinal = true
                if saveable || !showsExpired {
                    if showsExpired { self.resetTranslation() }
                    self.show(result, source: source)
                } else if attempt == 0 {
                    self.translateIfNeeded()
                }
                guard !saveable, result != .idle else { return }
                try? await Task.sleep(for: .seconds(retryDelays[min(attempt, retryDelays.count - 1)]))
                if Task.isCancelled { return }
            }
        }
    }

    /// メモリに覚える。「見つからない」は覚えず、毎回端末の保存を見る（1 日の期限が、アプリを開いたままでも効くように）
    private func remember(_ found: (State, LyricsSource?), for key: String) {
        if found.0 != .notFound { cache[key] = found }
    }

    /// 途中経過の歌詞を表示する（最終の結果をまだ表示していないときだけ）。
    /// 最終の結果で置き換わることがあるので、Gemini での翻訳は最終の結果まで待つ
    private func showInterim(_ newState: State, source: LyricsSource?, for key: String) {
        guard currentKey == key, !showingFinal, newState != state || source != self.source else { return }
        show(newState, source: source, translating: false)
    }

    /// 次に流れる曲の歌詞を先に探して、端末に保存しておく（曲が変わったらすぐ表示できるように）。
    /// 先読みは 1 曲だけ。別の曲を先読みしていたらやめる
    func prefetch(_ query: SongQuery) {
        let key = Self.key(query)
        guard !query.title.isEmpty, key != currentKey, cache[key] == nil, prefetching?.key != key else { return }
        prefetching?.task.cancel()
        let diskKey = Self.diskKey(key)
        let task = Task<LyricsService.Outcome?, Never> { [weak self, disk, lookup] in
            if let saved = await disk.load(diskKey) {
                self?.remember(saved, for: key)
                self?.pretranslateIfPrefetching(saved.0, key: key, title: query.title, artist: query.artist)
                return (saved.0, saved.1, true)
            }
            let outcome = await lookup(
                query, { [weak self] state, source in
                    guard let self else { return }
                    if self.prefetching?.key == key { self.prefetching?.interim = (state, source) }
                    // 先読みの途中でその曲になったら、途中経過をそのまま表示する
                    self.showInterim(state, source: source, for: key)
                })
            guard !Task.isCancelled else { return nil }
            if outcome.saveable {
                self?.remember((outcome.state, outcome.source), for: key)
                await disk.save(diskKey, state: outcome.state, source: outcome.source)
                self?.pretranslateIfPrefetching(outcome.state, key: key, title: query.title, artist: query.artist)
            }
            return outcome
        }
        prefetching = Prefetch(key: key, task: task)
    }

    /// 再生し始めた曲を先読みしていたら、その結果を待って使う（途中経過があれば先に表示する）。
    /// 先読みしていなければ nil
    private func adoptPrefetch(_ key: String) async -> LyricsService.Outcome? {
        guard let prefetching, prefetching.key == key else { return nil }
        self.prefetching = nil
        if let interim = prefetching.interim { showInterim(interim.0, source: interim.1, for: key) }
        let task = prefetching.task
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// 取得したままの時間同期の歌詞（取得元の翻訳を含む）。翻訳の設定を変えたときに付け直すため
    @ObservationIgnored private var fetchedLines: [LyricLine]?
    /// 歌詞を表示し、必要なら翻訳を始める
    private func show(_ newState: State, source: LyricsSource?, translating: Bool = true) {
        if case .synced(let lines) = newState {
            fetchedLines = lines
            showProvidedTranslation(of: lines, from: source)
        } else {
            fetchedLines = nil
            state = newState
            if case .provided = translationStatus { translationStatus = .none }
        }
        self.source = source
        if translating { translateIfNeeded() }
    }

    /// 取得元の歌詞に付いていた訳のうち、使えるものだけを付けて表示する（`ProvidedTranslation`）。
    /// 使えなければ、翻訳がオンなら Gemini で訳す
    private func showProvidedTranslation(of lines: [LyricLine], from source: LyricsSource?) {
        let shown = Self.keepingUsableTranslations(lines)
        state = .synced(shown)
        if source == .lyricsDB, shown.contains(where: { $0.translation != nil }) {
            translationStatus = .provided(by: "Apple Music")
        } else if case .provided = translationStatus {
            translationStatus = .none
        }
    }

    private static func keepingUsableTranslations(_ lines: [LyricLine]) -> [LyricLine] {
        guard lines.contains(where: { $0.translation != nil }) else { return lines }
        let isEnabled = TranslationSettings.isEnabled
        return ProvidedTranslation.applying(lines, to: TranslationSettings.targetLanguage, isEnabled: isEnabled,
                                            canTranslate: TranslationSettings.engine != nil
                                                || (isEnabled && TranslationSharing.isOn))
    }

    private func resetTranslation() {
        translationTask?.cancel()
        translationTask = nil
        translationStatus = .none
    }

    /// 翻訳の設定（オン・オフ、言語、API キー）を変えたときに、いまの歌詞の翻訳を付け直す
    func refreshTranslation() {
        // LyricsDB の訳は言語ごとに取るので、言語が変わったら歌詞を取り直す
        if loadedLanguage != TranslationSettings.targetLanguage {
            loadedLanguage = TranslationSettings.targetLanguage
            cancelPrefetch()
            cache.removeAll()
            if let request = lastRequest, currentKey != nil {
                currentKey = nil
                load(request)
                return
            }
        }
        resetTranslation()
        if let fetchedLines { showProvidedTranslation(of: fetchedLines, from: source) }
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
        case .none, .translating, .provided: return false
        }
    }

    /// 翻訳に失敗していたら、もう一度試す（歌詞の画面を開いたとき）
    func retryTranslationIfFailed() {
        if case .failed = translationStatus { refreshTranslation() }
    }

    // MARK: 翻訳

    /// 1 曲分の翻訳の依頼
    private struct TranslationJob {
        let sheet: LyricSheet
        let language: String
        /// API キーが無ければ nil（ほかの端末が共有した訳だけを使う）
        let engine: LyricsTranslationEngine?
        let cacheKey: String
    }

    /// Gemini に送った 1 曲分の翻訳の依頼。
    ///
    /// 曲を変えても止めず、届いた訳はすべて保存する。依頼はもう送っていて無料枠の回数を使ったので、
    /// 30 秒たって速いモデルの訳を先に出したあとに届く良いモデルの訳も、次にその曲を再生したときに使えるように。
    /// 同じ曲にまた戻ってきたら、新しく頼まずにこの依頼の訳を待つ
    private struct TranslationFlight {
        /// 依頼を最後まで受け取って保存する
        let task: Task<Void, Never>
        /// 最初に届いた訳（予備のモデルの訳のこともある）。どのモデルも訳せなければ、その理由で失敗する
        let first: Task<LyricsTranslationEngine.Translation, any Error>
    }
    /// 送った依頼（保存の鍵 → 依頼）。訳が全部届くか、失敗したら消える
    @ObservationIgnored private var flights: [String: TranslationFlight] = [:]

    /// その曲の翻訳を頼む。同じ依頼をもう送っていれば、それを返す
    /// - Parameter redoing: 訳し直しか。ほかの端末でも、前の訳と入れ替わるようにする
    private func flight(for job: TranslationJob, engine: LyricsTranslationEngine, redoing: Bool = false,
                        patience: Duration) -> TranslationFlight {
        if let existing = flights[job.cacheKey] { return existing }
        let (results, continuation) = AsyncThrowingStream.makeStream(of: LyricsTranslationEngine.Translation.self)
        // 曲を変えても止まらないよう、どの画面の処理にも属さない Task で受け取る
        let task = Task { [weak self, disk] in
            let revision = redoing ? await disk.nextTranslationRevision(job.cacheKey) : 0
            do {
                for try await translation in engine.translations(of: job.sheet, to: job.language, patience: patience) {
                    let chosen = await disk.saveTranslation(job.cacheKey, translation, revision: revision)
                    #if DEBUG
                    print("[Translation] saved \(job.sheet.title): \(translation.model) best=\(translation.isBest)")
                    #endif
                    // ほかの端末が先に訳していれば、その訳を出す
                    continuation.yield(chosen)
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
            self?.flights[job.cacheKey] = nil
        }
        let first = Task<LyricsTranslationEngine.Translation, any Error> {
            for try await translation in results { return translation }
            throw TranslationError.badResponse
        }
        let flight = TranslationFlight(task: task, first: first)
        flights[job.cacheKey] = flight
        return flight
    }

    /// 翻訳を頼むまでの間。最初の 1 秒は、曲を続けて飛ばしている間は頼まないため（無料枠の回数を、聴かない曲に使わない）。
    /// どのモデルも混んでいて訳せなかったときは、同じ曲を再生している間、間をあけてもう 2 回試す
    private static let translationDelays: [Duration] = [.seconds(1), .seconds(15), .seconds(45)]
    /// 良いモデルの訳をこれだけ待っても来なければ、速いモデルにも頼む
    private static let translationPatience: Duration = .seconds(30)
    /// 先読みのときは急がないので、良いモデルを長く待つ
    private static let pretranslationPatience: Duration = .seconds(60)

    /// 訳す必要があれば、その依頼を作る。
    /// 翻訳がオフのとき、歌詞にもともと翻訳が付いている曲、歌詞が翻訳先の言語で書かれている曲は nil
    private static func translationJob(for lines: [LyricLine], title: String, artist: String) -> TranslationJob? {
        let engine = TranslationSettings.engine
        guard engine != nil || (TranslationSettings.isEnabled && TranslationSharing.isOn),
              !lines.contains(where: { !($0.translation ?? "").isEmpty }) else { return nil }
        let language = TranslationSettings.targetLanguage
        let sheet = LyricSheet(title: title, artist: artist, lyrics: lines)
        guard LyricsLanguage.needsTranslation(sheet.texts, to: language) else { return nil }
        return TranslationJob(sheet: sheet, language: language, engine: engine,
                              cacheKey: LyricsTranslationEngine.cacheKey(for: sheet, to: language))
    }

    /// 時間同期の歌詞を訳して、各行の下に付ける
    private func translateIfNeeded() {
        let useSaved = !skipSavedTranslation
        skipSavedTranslation = false
        guard case .synced(let lines) = state, let key = currentKey, let request = lastRequest,
              let job = Self.translationJob(for: lines, title: request.title, artist: request.artist) else { return }
        translationTask = Task { [weak self, disk] in
            if useSaved, let saved = await disk.loadTranslation(job.cacheKey) {
                self?.apply(saved, to: lines, language: job.language, for: key)
                await self?.followShared(job, showing: saved, lines: lines, for: key)
                return
            }
            guard let engine = job.engine else {
                await self?.followShared(job, showing: nil, lines: lines, for: key)
                return
            }
            self?.setTranslating(for: key)
            for delay in Self.translationDelays {
                do {
                    // この曲をすぐ飛ばしたなら、ここで取りやめる（まだ何も送っていない）
                    try await Task.sleep(for: delay)
                    guard let self else { return }
                    // 先読みで頼んでいた・前に再生したときに頼んだ依頼がまだ続いていれば、その訳を待つ。
                    // 曲を変えても依頼は止めない（あとから届く良い訳も保存する。`flight(for:patience:)`）
                    let flight = self.flight(for: job, engine: engine, redoing: !useSaved,
                                             patience: Self.translationPatience)
                    let translation = try await flight.first.value
                    // あとから届く、より良い訳は保存だけして、次に再生したときに使う（読んでいる途中で訳が変わらないように）
                    self.apply(translation, to: lines, language: job.language, for: key)
                    await self.followShared(job, showing: translation, lines: lines, for: key)
                    return
                } catch {
                    guard let self, !Task.isCancelled, !(error is CancellationError),
                          self.currentKey == key else { return }
                    let isLast = delay == Self.translationDelays.last
                    if isLast || (error as? TranslationError)?.isTemporary != true {
                        self.translationStatus = .failed(error.localizedDescription)
                        return
                    }
                }
            }
        }
    }

    /// 表示したあと、共有フォルダを見に行くまでの間。iCloud が届けるまで、ふつう数秒から数十秒かかる
    private static let sharedChecks: [Duration] = [.seconds(5), .seconds(10), .seconds(15), .seconds(30), .seconds(60)]

    /// 2 台で同じ曲を開いて別々に訳したときや、ほかの端末で訳し直したときに、同じ訳にそろえる。
    /// 共有していなければ、読んでいる途中で訳を変えない
    private func followShared(_ job: TranslationJob, showing shown: LyricsTranslationEngine.Translation?,
                              lines: [LyricLine], for key: String) async {
        guard TranslationSharing.isOn else { return }
        var shown = shown
        for delay in Self.sharedChecks {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, currentKey == key else { return }
            if let latest = await disk.loadTranslation(job.cacheKey), latest != shown {
                apply(latest, to: lines, language: job.language, for: key)
                shown = latest
            }
        }
    }

    private func setTranslating(for key: String) {
        guard !Task.isCancelled, currentKey == key else { return }
        translationStatus = .translating
    }

    /// 訳を行の番号で対応付けて表示する
    private func apply(_ translation: LyricsTranslationEngine.Translation, to lines: [LyricLine], language: String,
                       for key: String) {
        guard !Task.isCancelled, currentKey == key else { return }
        state = .synced(lines.map { line in
            var line = line
            line.translation = translation.lines[line.id]
            return line
        })
        translationStatus = .translated(language: language, model: translation.model)
    }

    /// 次の曲の翻訳を先読みし始めるまで、さらにいまの曲を聴いている長さ（歌詞の先読みの 20 秒に足す）。
    /// 翻訳は無料枠の回数を使うので、次々に飛ばす曲のためには頼まない
    private static let pretranslationDelay: Duration = .seconds(40)

    /// まだ先読み中の（再生が始まっていない）曲なら、少し待ってから翻訳も先読みする。始まっていれば、表示するときに訳す
    private func pretranslateIfPrefetching(_ state: State, key: String, title: String, artist: String) {
        guard !Task.isCancelled, prefetching?.key == key, currentKey != key else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.pretranslationDelay)
            // 待っている間に曲が変わった・その曲の再生が始まったなら、先読みしない（始まった曲は、表示するときに訳す）
            guard let self, self.prefetching?.key == key, self.currentKey != key else { return }
            self.pretranslate(state, key: key, title: title, artist: artist)
        }
    }

    /// 先読みした次の曲の歌詞を、先に訳して保存しておく（曲が変わったらすぐ訳を出せるように）。
    /// 頼んだら最後まで受け取って保存する（`flight(for:patience:)`）。その曲になったら、この依頼の訳を待って使う
    private func pretranslate(_ state: State, key: String, title: String, artist: String) {
        guard case .synced(let lines) = state,
              let job = Self.translationJob(for: Self.keepingUsableTranslations(lines), title: title, artist: artist),
              let engine = job.engine, flights[job.cacheKey] == nil else { return }
        Task { [weak self, disk] in
            guard await disk.loadTranslation(job.cacheKey) == nil else { return }
            _ = self?.flight(for: job, engine: engine, patience: Self.pretranslationPatience)
        }
    }

    func retry() {
        guard let request = lastRequest else { return }
        let key = Self.key(request)
        cache[key] = nil
        let diskKey = Self.diskKey(key)
        currentKey = nil
        // 保存してある結果を消し終えてから取り直す（先に読むと、消す前の古い結果を使ってしまう）
        Task {
            await disk.remove(diskKey)
            self.load(request)
        }
    }

    func clear() {
        task?.cancel()
        cancelPrefetch()
        resetTranslation()
        currentKey = nil
        state = .idle
        source = nil
    }

    private func cancelPrefetch() {
        prefetching?.task.cancel()
        prefetching = nil
    }

    /// メモリと端末に保存した歌詞をすべて消して、いまの曲の歌詞を取り直す
    func clearAllCaches() async {
        cancelPrefetch()
        cache.removeAll()
        await disk.removeAll()
        guard let request = lastRequest else { return }
        currentKey = nil
        load(request)
    }
}
