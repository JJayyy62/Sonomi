import Foundation

/// LiriQo の候補が再生中の録音のものかを確かめ、表示する歌詞を選ぶ（取得元の優先順位は `LiriQoProvider`）
extension LiriQoClient {
    // MARK: 録音を確かめる

    /// LRCLIB から直接取った歌詞の印（`Track.upstreamProvider`）
    static let directLRCLIB = "LRCLIB (direct)"

    /// 候補の時刻が、再生中の録音に合わせたものかを確かめる。確かめられない候補は、時刻を外して文章だけにする。
    ///
    /// - Apple Music：ISRC が再生中の録音のもの（`isrcs`）なら確か
    /// - LRCLIB：LiriQo の候補の代わりに、直接問い合わせて録音を確かめたもの（`lrclib.timed`）を使う
    /// - それ以外（ISRC の分からない Apple Music も）：曲名・アルバム・長さ・ISRC に、こちらが問い合わせた値がそのまま
    ///   入っているので、どの版のものか分からない。次のどちらかのときだけ使う
    ///   - 録音を確かめた LRCLIB の歌詞と時刻が合う
    ///   - その歌詞に合う録音が、再生中のもの以外に無い（`otherLengths`。ほかの版が無いか、あっても歌詞の途中で終わる）。
    ///     取得元どうしの時刻が合うだけでは決めない（「リライト」は、KuGou と NetEase がそろって別の版の時刻を返す）
    ///
    /// 文章だけにした候補も、同じ名前の別の曲かもしれないので、ほかの取得元（歌詞を出さない NetEase なども含む）の歌詞と
    /// 重ならなければ使わない。KuGou は、LRCLIB・LyricsDB・lrc.red に歌詞が無ければ単独でも使う（`LiriQoProvider.isReliableAlone`）
    ///
    /// `otherLengths`：再生中の曲の、ほかの録音の長さ（`RecordingMatch.otherLengths`）。分からなければ nil
    static func verified(_ tracks: [Track], isrcs: Set<String>, lrclib: LrclibClient.Findings, directTexts: [[String]],
                         playing: PlayingRecording, otherLengths: [TrackLength]? = nil) -> [Track] {
        let title = playing.names.first?.title ?? ""
        let known = tracks.filter { allowedProviders.contains($0.provider) }
            .map { cleaned($0, title: title) }
        var references = lrclib.texts + directTexts
        // Apple Music の曲名とアーティスト名は、本物が返ってくる
        func isNamedLikePlaying(_ track: Track) -> Bool {
            guard let name = track.title, let artist = track.artist else { return false }
            return RecordingMatch.isSameSong(RecordingDescription(title: name, artist: artist), playing)
        }
        references += known.filter { $0.provider == appleMusic && isNamedLikePlaying($0) }.map(lines(of:))

        /// 再生中の録音には収まり、ほかの録音には収まらない歌詞か
        func fitsOnlyPlaying(_ timed: [LyricLine]) -> Bool {
            guard let otherLengths, let length = playing.length,
                  let last = timed.last(where: { !$0.isInterlude })?.time else { return false }
            return last < length.high && otherLengths.allSatisfy { $0.high < last }
        }

        var result = known.compactMap { track -> Track? in
            if track.provider == appleMusic {
                let hasSameMarkers = track.title.map { RecordingMatch.hardMarkers(of: $0) == playing.hardMarkers } ?? true
                if let isrc = track.isrc, isrcs.contains(isrc), hasSameMarkers { return track }
                guard isNamedLikePlaying(track) else { return nil }
            } else {
                let profile = LyricsSimilarity.Profile(lines(of: track))
                let others = references + tracks.filter { $0.provider != track.provider }.map(lines(of:))
                let isTrusted = references.isEmpty && LiriQoProvider.of(track)?.isReliableAlone == true
                guard isTrusted || others.contains(where: { profile.similarity(to: LyricsSimilarity.Profile($0)) >= 0.5 })
                else { return nil }
            }
            if track.provider != Self.lrclib, case .synced(let timed) = state(from: track) {
                if let reference = lrclib.timed {
                    if LyricsTiming.agrees(timed, reference) == true { return track }
                } else if fitsOnlyPlaying(timed) {
                    return track
                }
            }
            return untimed(track)
        }
        if let timed = lrclib.timed {
            result.removeAll { $0.provider == Self.lrclib }
            result.append(Track(provider: Self.lrclib, upstreamProvider: directLRCLIB, syncLevel: "line", duration: nil,
                                plain: timed.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n"),
                                timed: timed.filter { !$0.isInterlude }.map {
                                    TimedLine(text: $0.text, start: $0.time * 1000, end: $0.endTime.map { $0 * 1000 },
                                              words: nil, agent: nil, isInstrumental: false)
                                }))
        } else if let text = lrclib.texts.first {
            // 時刻は確かめられなくても、曲名とアーティスト名の合う登録の文章は使える
            result.removeAll { $0.provider == Self.lrclib }
            result.append(Track(provider: Self.lrclib, upstreamProvider: directLRCLIB, syncLevel: "plain", duration: nil,
                                plain: text.joined(separator: "\n"), timed: nil))
        }
        return result
    }

    private static func untimed(_ track: Track) -> Track {
        var track = track
        track.plain = lines(of: track).joined(separator: "\n")
        track.timed = nil
        track.syncLevel = "plain"
        return track
    }

    // MARK: 選ぶ

    /// LyricsDB・lrc.red の歌詞と LiriQo の候補から、表示する歌詞を選ぶ。
    ///
    /// 1. LyricsDB に時刻付きの歌詞があれば、行単位でもそれを使う（2027-01-01）。
    ///    無ければ、lrc.red → Apple Music の順に、音節・単語単位の歌詞があるもの。どちらも行単位なら、同じ順で行単位の歌詞
    /// 2. どれにも時刻付きの歌詞が無ければ、Unison → PetitLyrics → KuGou → LRCLIB → YouTube Music の時刻付きの歌詞。
    ///    KuGou は曲の頭のクレジット行・見出し行を取り除いてから使う（`withoutCredits`）
    /// 3. 時刻付きの歌詞がどこにも無ければ、LyricsDB → lrc.red → Apple Music → LyricFind → Unison → PetitLyrics → KuGou →
    ///    LRCLIB → YouTube Music の時刻なしの歌詞
    ///
    /// 候補は、先に `verified` で再生中の録音のものかを確かめておく（確かめられない候補には時刻が無い）。
    /// 曲の長さが ±10 秒以上違う候補、曲名に再生中の曲に無い版の印（Sped Up・Remix・Live など）が付いた候補、
    /// ほかの歌詞とほとんど重ならない（別の曲に当たった）候補は使わない。
    /// （LiriQo は候補の長さを、実際の長さではなく問い合わせた長さで返すことがあるので、長さだけでは別の版を見分けられない）
    /// 何も無ければ nil
    static func select(lyricsDB: [LyricLine]? = nil, lyricsDBPlain: [String]? = nil,
                       lrcRed: [LyricLine]?, lrcRedPlain: [String]? = nil, tracks: [Track], duration: Double,
                       title: String = "") -> (LyricsStore.State, LyricsSource)? {
        /// ISRC などで録音を確かめて取った歌詞（優先する順）
        let direct: [(source: LyricsSource, timed: [LyricLine]?, plain: [String]?)] = [
            (.lyricsDB, lyricsDB, lyricsDBPlain), (.lrcRed, lrcRed, lrcRedPlain),
        ].map { source, timed, plain in
            (source, timed.flatMap { lines in lines.contains { !$0.isInterlude } ? lines : nil },
             plain.flatMap { $0.isEmpty ? nil : $0 })
        }
        let directTexts = direct.compactMap { found in
            found.timed.map { $0.filter { !$0.isInterlude }.map(\.text) } ?? found.plain
        }
        let usable = tracks.map { cleaned($0, title: title) }.filter { track in
            guard allowedProviders.contains(track.provider) else { return false }
            if !title.isEmpty, LyricsQuery.isDifferentVersion(track.title, of: title) { return false }
            guard duration > 0, let d = track.duration, d > 0 else { return true }
            return abs(d - duration) <= 10
        }
        func isTimed(_ track: Track) -> Bool { track.syncLevel != "plain" && !(track.timed ?? []).isEmpty }
        func sameSong(_ track: Track) -> Bool { isSameSong(track, as: usable, references: directTexts) }

        // 1. LyricsDB と lrc.red と Apple Music
        let apple = usable.first { $0.provider == appleMusic && isTimed($0) && sameSong($0) }
        if let timed = direct[0].timed { return (.synced(timed), direct[0].source) }
        for found in direct {
            if let timed = found.timed, timed.contains(where: \.isWordSynced) { return (.synced(timed), found.source) }
        }
        if let apple, hasWords(apple) { return (state(from: apple), source(of: apple)) }
        for found in direct { if let timed = found.timed { return (.synced(timed), found.source) } }
        if let apple { return (state(from: apple), source(of: apple)) }

        // 2. ほかの取得元の時刻付きの歌詞
        let others = allowedProviders.filter { $0 != appleMusic }
        for provider in others {
            if let track = usable.first(where: { $0.provider == provider && isTimed($0) && sameSong($0) }) {
                return (state(from: track), source(of: track))
            }
        }

        // 3. 時刻なしの歌詞：LyricsDB、lrc.red、Apple Music、LyricFind、それからほかの取得元
        for found in direct { if let plain = found.plain { return (.plain(plain), found.source) } }
        let untimedOrder: [(Track) -> Bool] = [{ $0.provider == appleMusic }, isLyricFind]
            + others.map { provider in { $0.provider == provider } }
        for matches in untimedOrder {
            if let track = usable.first(where: { matches($0) && !lines(of: $0).isEmpty && sameSong($0) }),
               case .plain(let text) = state(from: track) {
                return (.plain(text), source(of: track))
            }
        }
        return nil
    }

    // MARK: クレジット行を取り除く

    /// 曲の頭にクレジット行が付く取得元の歌詞なら、それを取り除く
    private static func cleaned(_ track: Track, title: String) -> Track {
        LiriQoProvider.of(track)?.hasCredits == true ? withoutCredits(track, title: title) : track
    }

    /// KuGou の歌詞の頭にある、歌詞ではない行を取り除く
    /// - クレジット：「编曲：Ayase」「Lyrics by：…」「Produced by：…」「Mix：…」「Recorded at：…」など、
    ///   短い見出しにコロン（全角・半角）が続く行。曲の頭に続くものだけを取り除く（歌詞の途中の「：」は残す）
    /// - 見出し：「曲名 - アーティスト (中国語の訳名)」の行
    static func withoutCredits(_ track: Track, title: String) -> Track {
        guard var timed = track.timed, !timed.isEmpty else { return track }
        let fold: (String) -> String = {
            $0.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
        }
        let song = fold(LyricsQuery.clean(title))
        func isCredit(_ text: String) -> Bool {
            text.firstMatch(of: /^[^：:]{1,30}[：:]/) != nil
        }
        func isHeading(_ text: String) -> Bool {
            text.contains(" - ") && !song.isEmpty && fold(text).contains(song)
        }
        while let first = timed.first, isCredit(first.text) || isHeading(first.text) {
            timed.removeFirst()
        }
        var track = track
        track.timed = timed
        return track
    }

    /// 候補が、ほかの候補（と LyricsDB・lrc.red の歌詞）と同じ曲の歌詞か。
    /// LiriQo は別の曲に当たることがある（例：Lemon で Apple Music の候補が中国語のカバー「Lemon·柠檬气息」）。
    /// どれとも歌詞がほとんど重ならなければ別の曲とみなす。比べる相手が無ければ同じ曲とみなす
    static func isSameSong(_ track: Track, as candidates: [Track], references: [[String]] = []) -> Bool {
        let profile = LyricsSimilarity.Profile(lines(of: track))
        let others = (candidates.filter { $0.provider != track.provider }.map { lines(of: $0) } + references)
            .map { LyricsSimilarity.Profile($0) }
            .filter { !$0.pairs.isEmpty }
        guard !others.isEmpty else { return true }
        return others.contains { profile.similarity(to: $0) >= 0.5 }
    }

    /// 候補の歌詞の行（時刻付きの行、なければ時刻なしの歌詞）
    static func lines(of track: Track) -> [String] {
        if let timed = track.timed, !timed.isEmpty { return timed.map(\.text) }
        return track.plain?.components(separatedBy: .newlines) ?? []
    }

    /// 時刻付きか時刻なしの歌詞があるか
    static func hasLyrics(_ track: Track) -> Bool {
        !(track.timed ?? []).isEmpty || !(track.plain ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 単語単位の歌詞か（均等に割っただけのものは、`state(from:)` で行単位になる）
    private static func hasWords(_ track: Track) -> Bool {
        guard case .synced(let lines) = state(from: track) else { return false }
        return lines.contains(where: \.isWordSynced)
    }
}
