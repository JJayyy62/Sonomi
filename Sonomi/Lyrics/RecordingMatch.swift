import Foundation

/// 曲の長さ（秒）。秒未満を切り捨てた値しか分からないとき（Sonos の再生時間）は、幅を持たせて比べる
struct TrackLength: Sendable, Equatable {
    let low: Double
    let high: Double

    /// ミリ秒まで分かっている長さ
    static func exact(_ seconds: Double) -> TrackLength { TrackLength(low: seconds, high: seconds) }
    /// 秒未満を切り捨てた長さ（219 は 219.0〜220.0 のどこか）
    static func truncated(_ seconds: Double) -> TrackLength {
        let whole = seconds.rounded(.down)
        return TrackLength(low: whole, high: whole + 1)
    }
    /// 小数があればそのまま、整数なら切り捨てた値とみなす（どちらか分からない取得元のため）
    static func reported(_ seconds: Double) -> TrackLength {
        seconds == seconds.rounded() ? truncated(seconds) : exact(seconds)
    }

    var isExact: Bool { low == high }

    /// 少なくともこれだけは違う、という差（幅が重なっていれば 0）
    func gap(to other: TrackLength) -> Double { max(0, low - other.high, other.low - high) }
}

/// 再生中の録音について分かっていること。歌詞の候補がこの録音のものかを、これと比べて決める
struct PlayingRecording: Sendable {
    /// 曲名・アーティスト名の表記（先頭が再生元の名前）
    var names: [TrackNameVariant]
    /// アルバム名の表記（再生元とカタログ）
    var albums: [String]
    /// 長さ。分からなければ nil（ラジオなど）
    var length: TrackLength?
    /// Apple Music のカタログの曲 ID。同じ録音のものと分かっているときだけ入れる
    var catalogID: String?
    /// Apple Music のカタログにある、この録音の ISRC。`catalogID` と同じく、同じ録音と分かっているときだけ入れる
    var isrc: String?

    /// 決定的な版の印。言語によって片方にしか付いていないことがあるので、すべての表記の分を合わせる
    /// （「リライト (2016 Version)」の英語表記は「Rewrite (2016 Rerecorded)」）
    var hardMarkers: Set<Int> { names.reduce(into: []) { $0.formUnion(RecordingMatch.hardMarkers(of: $1.title)) } }

    /// - `match`：カタログで見つかった曲。`catalogSongID`（再生中の曲の ID）があれば、それで引いたもの（同じ曲だと確実）
    /// - `others`：別の表記。曲名だけで探したものなので、別の版の表記（「(2011 Remastered)」など）が付いていることがある
    init(title: String, artist: String, album: String, duration: Double,
         match: TrackNameLocalizer.CatalogMatch? = nil, catalogSongID: String? = nil, others: [TrackNameVariant] = []) {
        let primary = TrackNameVariant(title: title, artist: artist)
        names = [primary]
        albums = album.isEmpty ? [] : [album]
        length = duration > 0 ? .reported(duration) : nil
        catalogID = catalogSongID

        // 曲名で探した曲は、アルバムも長さも合うときだけ、同じ録音とみなす
        let isSame = catalogSongID != nil || match.map { match in
            guard let known = length, let found = match.duration, let name = match.album else { return false }
            return RecordingMatch.isSameAlbum(name, album) && known.gap(to: .exact(found)) <= 0.05
        } == true
        if let match, isSame {
            names.append(TrackNameVariant(title: match.title, artist: match.artist))
            if let name = match.album { albums.append(name) }
            if let seconds = match.duration { length = .exact(seconds) }
            isrc = match.isrc
            catalogID = catalogID ?? match.songURL.flatMap(AppleMusicAdapter().songID(inCatalogPage:))
        }
        for other in others {
            var other = other
            // 再生中の曲に無い版の表記は、別の版のものなので外す
            if !names.contains(where: { RecordingMatch.labels(of: $0.title) == RecordingMatch.labels(of: other.title) }) {
                other.title = RecordingMatch.replacingDecorations(of: other.title, with: title)
            }
            names.append(other)
        }
        var seenNames = Set<TrackNameVariant>(), seenAlbums = Set<String>()
        names = names.filter { seenNames.insert($0).inserted }
        albums = albums.filter { seenAlbums.insert($0).inserted }
    }

    init(names: [TrackNameVariant], albums: [String], length: TrackLength?, catalogID: String? = nil) {
        self.names = names
        self.albums = albums
        self.length = length
        self.catalogID = catalogID
    }
}

/// 歌詞の取得元やカタログにある録音 1 つの説明
struct RecordingDescription: Sendable, Equatable {
    var title: String
    var artist: String
    var album: String?
    var length: TrackLength?
}

/// 候補の録音が、再生中の録音と同じかを決める。
///
/// 曲名とアーティスト名が同じでも、リマスター・再録・ライブなどは歌い出しの時刻が違う。1 つの手がかりだけでは決められない
/// - 長さ：「Shake It Off」と「Shake It Off (Taylor's Version)」は、別の録音なのにどちらも 219.209 秒
/// - 曲名：「ロックンロールは鳴り止まないっ」の 2011 年リマスター版は、歌い出しが元の版より 1.1 秒早い
///
/// そこで、曲名の本体・アーティスト・決定的な版の印（ライブなど）がすべて合うことを前提に、次のどれかのときだけ同じ録音とする（`Evidence`）
/// - `exact`・`album`：同じアルバムに入っていて、長さも合う
/// - `labels`：版の表記がすべて同じで、長さがほぼぴったり合う（同じ録音は、シングルとアルバムの両方に入ることがある）
/// - `sameLength`：リマスターの表記の有無だけが違い、長さがミリ秒まで一致する
enum RecordingMatch {
    enum Evidence: Int, Sendable, Comparable {
        /// リマスターの表記が片方にだけあるが、ミリ秒まで分かっている長さが一致する
        /// （Apple Music の「Hotel California」は、ほかでは「(2013 Remaster)」と書かれている）
        case sameLength = 0
        /// 版の表記と長さが合う（アルバムは違うか、分からない）
        case labels = 1
        /// アルバムと長さが合う（版の表記の書き方は違う）
        case album = 2
        /// アルバム・長さ・版の表記がすべて合う
        case exact = 3
        static func < (a: Evidence, b: Evidence) -> Bool { a.rawValue < b.rawValue }
    }

    /// 同じアルバムの、版の表記も同じ曲で許す長さの差（秒）
    static let albumTolerance = 1.5
    /// それ以外で許す長さの差（秒）
    static let tightTolerance = 0.5
    /// 長さが一致したとみなす差（秒）
    static let identicalTolerance = 0.05

    /// 同じ録音とみなせる根拠。みなせなければ nil
    static func evidence(_ candidate: RecordingDescription, _ playing: PlayingRecording) -> Evidence? {
        guard let length = playing.length, let candidateLength = candidate.length,
              isSameSong(candidate, playing) else { return nil }
        let gap = length.gap(to: candidateLength)
        let sameLabels = playing.names.contains { labels(of: $0.title) == labels(of: candidate.title) }
        if let album = candidate.album, playing.albums.contains(where: { isSameAlbum($0, album) }),
           gap <= (sameLabels ? albumTolerance : tightTolerance) { return sameLabels ? .exact : .album }
        let isSameLength = !sameLabels && length.isExact && candidateLength.isExact && gap <= identicalTolerance
            && playing.names.contains { differsOnlyByRemaster($0.title, candidate.title) }
        guard (sameLabels && gap <= tightTolerance) || isSameLength else { return nil }
        // ライブ盤などは、曲名に印が無くてもアルバム名で分かることがある
        if let album = candidate.album, !playing.albums.isEmpty,
           !playing.albums.contains(where: { albumMarkers(of: $0) == albumMarkers(of: album) }) { return nil }
        return sameLabels ? .labels : .sameLength
    }

    /// 同じアーティストの同じ曲の、再生中とは別の録音（リマスター・ライブ・TV サイズなど）の長さ。
    /// どの版のものか分からない歌詞が、別の版のものでありうるかを確かめるのに使う（`LiriQoClient.verified`）。
    ///
    /// - `catalog`：カタログをその曲名で探した結果。再生中の録音が入っていなければ、ほかの版も見落としているかもしれないので nil
    /// - `also`：カタログと lrc.red で見つかった録音
    static func otherLengths(catalog: [RecordingDescription], also: [RecordingDescription],
                             _ playing: PlayingRecording) -> [TrackLength]? {
        guard catalog.contains(where: { evidence($0, playing) != nil }) else { return nil }
        let bases = playing.names.map { baseTitle($0.title) }.filter { !$0.isEmpty }
        var lengths: [TrackLength] = []
        for recording in catalog + also {
            // 「曲名 -Live ver.-」のように版の表記を分けられないこともあるので、曲名の始まりだけで比べる
            // （別の曲まで数えても、時刻を使わなくなるだけで、取り違えにはならない）。歌の無い版には歌詞が無い
            let title = key(recording.title)
            guard isSameArtist(recording.artist, playing.names), bases.contains(where: title.hasPrefix),
                  !LyricsQuery.isInstrumentalVersion(recording.title), evidence(recording, playing) == nil else { continue }
            guard let length = recording.length else { return nil }
            lengths.append(length)
        }
        return lengths
    }

    /// 片方にだけリマスターの表記があり、ほかの表記は同じか（どちらにもあって年が違うものは、別の版）
    static func differsOnlyByRemaster(_ a: String, _ b: String) -> Bool {
        func other(_ labels: Set<String>) -> Set<String> { labels.filter { $0 != "remaster" && Int($0) == nil } }
        let (x, y) = (labels(of: a), labels(of: b))
        return x.contains("remaster") != y.contains("remaster") && other(x) == other(y)
    }

    /// 同じ曲（曲名の本体・アーティスト・決定的な版の印が合う）か。録音まで同じとは限らない
    static func isSameSong(_ candidate: RecordingDescription, _ playing: PlayingRecording) -> Bool {
        let title = baseTitle(candidate.title)
        return isSameArtist(candidate.artist, playing.names)
            && playing.names.contains { baseTitle($0.title) == title }
            && hardMarkers(of: candidate.title) == playing.hardMarkers
    }

    // MARK: 曲名

    /// 曲名を、本体と、括弧書き・「 - 」のあとの表記に分ける
    static func split(_ title: String) -> (base: String, decorations: [String]) {
        let text = title.folding(options: .widthInsensitive, locale: nil)
        var base = text
        var decorations: [String] = []
        for match in text.matches(of: /[\(\[【〔]([^\)\]】〕]*)[\)\]】〕]/) {
            decorations.append(String(match.1))
            base = base.replacingOccurrences(of: String(match.0), with: " ")
        }
        if let dash = base.firstMatch(of: /\s[-–—]\s+(.+)$/) {
            decorations.append(String(dash.1))
            base = String(base[..<dash.range.lowerBound])
        }
        // 「(仮)」のように、括弧書きだけの曲名
        if key(base).isEmpty { return (text, []) }
        return (base, decorations)
    }

    /// `title` の版の表記を、`source` の版の表記に置き換える
    static func replacingDecorations(of title: String, with source: String) -> String {
        ([split(title).base.trimmingCharacters(in: .whitespaces)] + split(source).decorations.map { "(\($0))" })
            .joined(separator: " ")
    }

    static func baseTitle(_ title: String) -> String { key(split(title).base) }

    /// 比べるための形（大文字小文字・全角半角・記号・空白の違いを無視する）
    static func key(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    /// 版の表記（「2011 Remastered」→ 2011・remaster）。語順や書き方の違いは無視し、共演者の名前などは含めない
    static func labels(of title: String) -> Set<String> {
        var result = Set<String>()
        for decoration in split(title).decorations where !isCredit(decoration) {
            for word in words(decoration) where !ignoredWords.contains(word) { result.insert(synonyms[word] ?? word) }
        }
        return result
    }

    private static let ignoredWords: Set<String> = [
        "version", "ver", "the", "a", "digital", "explicit", "clean", "track", "バージョン", "ヴァージョン",
    ]
    private static let synonyms = [
        "remastered": "remaster", "remastering": "remaster", "リマスター": "remaster", "リマスタリング": "remaster",
        "リマスター版": "remaster", "リミックス": "remix", "ライブ": "live", "ライヴ": "live", "アコースティック": "acoustic",
    ]

    /// 共演者・提供元の表記（「feat. …」「prod. by …」）。録音の違いを表すものではない
    private static func isCredit(_ decoration: String) -> Bool {
        decoration.firstMatch(of: /^\s*(feat|ft|featuring|with|prod|duet with)\b/.ignoresCase()) != nil
    }

    /// 英数字と日本語、文字と数字の境目でも区切る（「2015remaster」→ 2015・remaster）
    private static func words(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacing(/['’]/, with: "")
        return folded.matches(of: /[0-9]+|[a-z]+|[^\s0-9a-z\p{P}\p{S}]+/).map { String($0.0) }
    }

    /// 決定的な版の印。片方にだけあれば、長さやアルバムが合っていても別の録音とする
    private static let hardGroups: [[String]] = [
        ["sped up", "speed up"], ["slowed"], ["reverb"], ["nightcore"], ["remix", "リミックス"], ["mix"],
        ["live", "ライブ", "ライヴ"], ["acoustic", "アコースティック"],
        ["instrumental", "inst", "インスト", "インストゥルメンタル", "off vocal"], ["karaoke", "カラオケ"], ["8d"],
        ["a cappella", "acapella", "アカペラ"], ["demo", "デモ"], ["rehearsal"], ["outtake"], ["commentary"],
        ["take"], ["tv size", "tv edit", "tvサイズ"], ["radio edit", "single edit", "edit"], ["extended"],
        ["rerecorded", "re recorded", "rerecording", "re recording", "再録"], ["first take"], ["cover", "カバー"],
        ["english", "eng", "en", "英語"], ["japanese", "jp", "jpn", "日本語"], ["korean", "kr", "kor", "韓国語"],
        ["chinese", "mandarin", "cantonese", "cn", "中国語"], ["spanish"], ["french"], ["german"], ["portuguese"],
        ["italian"], ["thai"], ["indonesian"], ["vietnamese"],
    ]

    private static func markers(in text: String) -> Set<Int> {
        let joined = " " + words(text).joined(separator: " ") + " "
        return Set(hardGroups.indices.filter { index in
            hardGroups[index].contains { marker in
                // 日本語の印は前後に別の語が続くことがあるので（「ライブ版」）、含まれていればよい
                let word = words(marker).joined(separator: " ")
                return marker.unicodeScalars.allSatisfy(\.isASCII) ? joined.contains(" \(word) ") : joined.contains(word)
            }
        })
    }

    static func hardMarkers(of title: String) -> Set<Int> {
        split(title).decorations.filter { !isCredit($0) }.reduce(into: []) { $0.formUnion(markers(in: $1)) }
    }

    // MARK: アルバム

    /// 同じアルバムか。「(Deluxe Edition)」のような売り方の違いは無視し、
    /// 「(Taylor's Version)」「(2021 Mix)」のような録音の違いは区別する。
    /// 同じ名前のシングルと EP も、音源が違うことがあるので区別する（「芽吹くとき」はシングルが 219.200 秒、EP が 219.294 秒）。
    /// ただし、どちらなのかを書かない取得元があるので、両方に書いてあるときだけ比べる
    static func isSameAlbum(_ a: String, _ b: String) -> Bool {
        if let x = releaseKind(of: a), let y = releaseKind(of: b), x != y { return false }
        // かっこの有無だけの違い（「Made in Abyss (Original Soundtrack 4)」と「MADE IN ABYSS ORIGINAL SOUNDTRACK 4」）
        if !key(a).isEmpty, key(a) == key(b) { return true }
        let keys = [a, b].map { album -> String in
            let (base, decorations) = split(album)
            let kept = decorations.flatMap(words).filter { !editionWords.contains($0) }.map { synonyms[$0] ?? $0 }
            return key(base) + "|" + kept.sorted().joined(separator: " ")
        }
        return keys[0] == keys[1] && keys[0] != "|"
    }

    /// アルバム名の終わりの「 - Single」「 - EP」
    private static func releaseKind(of album: String) -> String? {
        split(album).decorations.last.flatMap { words($0).last }.flatMap { ["single", "ep"].contains($0) ? $0 : nil }
    }

    private static let editionWords: Set<String> = [
        "single", "ep", "deluxe", "edition", "expanded", "special", "bonus", "track", "tracks", "version", "ver",
        "international", "standard", "limited", "complete", "the", "explicit",
    ]
    private static let albumGroups: [[String]] = [
        ["live", "ライブ", "ライヴ"], ["acoustic", "アコースティック"], ["instrumental", "instrumentals"],
        ["karaoke", "カラオケ"], ["remix", "remixes", "リミックス"], ["demo", "demos", "デモ"],
    ]

    private static func albumMarkers(of album: String) -> Set<Int> {
        let joined = " " + words(album).joined(separator: " ") + " "
        return Set(albumGroups.indices.filter { index in
            albumGroups[index].contains { $0.unicodeScalars.allSatisfy(\.isASCII) ? joined.contains(" \($0) ") : joined.contains($0) }
        })
    }

    // MARK: アーティスト

    /// どれかの表記と、同じ人が 1 人でも入っているか。名前は全体で比べる（「Ado」は「Adonis」に合わない）
    static func isSameArtist(_ candidate: String, _ names: [TrackNameVariant]) -> Bool {
        let people = Set(artistKeys(candidate))
        return names.contains { !people.isDisjoint(with: artistKeys($0.artist)) }
    }

    /// 連名を 1 人ずつに分ける。英字の名前は語順を無視する（「HIKARU UTADA」と「UTADA HIKARU」）
    private static func artistKeys(_ artist: String) -> [String] {
        let folded = artist.folding(options: .widthInsensitive, locale: nil)
        let parts = folded.split(separator: /\s*[,&、\/;()\[\]×]\s*|\s+(?:x|feat\.?|ft\.?|featuring|with|and)\s+/.ignoresCase())
            .map(String.init)
        return (parts + [folded]).compactMap { part in
            let sorted = part.split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "・" }).map { key(String($0)) }
                .filter { !$0.isEmpty && $0 != "the" }.sorted().joined()
            return sorted.isEmpty ? nil : sorted
        }
    }
}

/// 時刻どうしを比べて、2 つの歌詞が同じ録音に合わせたものかを確かめる。
///
/// LiriQo の KuGou・PetitLyrics などの候補は、曲名・アルバム・長さ・ISRC が「こちらが問い合わせた値」のまま返ってくるので、
/// どの版の歌詞かは分からない（「First Love (2022 Mix)」と問い合わせれば、どの歌詞もそう名乗る。2026-12-25）。
/// そこで、録音を確かめられた歌詞と時刻が合うものだけを使う
enum LyricsTiming {
    /// 同じ録音とみなす、ずれの中央値（秒）。手作業で付けた時刻の揺れは 0.3 秒ほど、版の違いは 1 秒前後
    static let tolerance = 0.6
    /// 行ごとのずれの、中央値からのばらつき（秒）。7 割の行がこの中に収まらなければ、中央値が近くても別の版とみなす
    /// （正しい 58 組はすべて収まり、「リライト」のシングル版とアルバム版は収まらなかった。2026-12-28）
    static let spread = 0.5

    /// true：同じ録音の時刻、false：違う、nil：同じ行が少なくて比べられない
    static func agrees(_ a: [LyricLine], _ b: [LyricLine]) -> Bool? {
        func timeline(_ lines: [LyricLine]) -> [(key: String, time: Double)] {
            lines.compactMap { line in
                let key = String(RecordingMatch.key(line.text).prefix(8))
                return key.count >= 3 ? (key, line.time) : nil
            }
        }
        let other = Dictionary(grouping: timeline(b), by: \.key).mapValues { $0.map(\.time) }
        // 繰り返しの行は、いちばん近いものと比べると、ずれが小さく見えてしまうので、1 回しか出てこない行だけを使う
        let first = Dictionary(grouping: timeline(a), by: \.key)
        let offsets = first.compactMap { key, lines -> Double? in
            guard lines.count == 1, let times = other[key], times.count == 1 else { return nil }
            return times[0] - lines[0].time
        }.sorted()
        guard offsets.count >= 4 else { return nil }
        let median = offsets[offsets.count / 2]
        let close = offsets.filter { abs($0 - median) <= spread }.count
        return abs(median) <= tolerance && Double(close) >= Double(offsets.count) * 0.7
    }
}
