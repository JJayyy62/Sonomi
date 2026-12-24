import Foundation

/// LiriQo（https://github.com/AlFarrizi-Studio/LiriQo）の公開API。
///
/// Apple Music・NetEase・PetitLyrics・KuGou・QQ Music・LRCLIB などをまとめて探し、
/// 時刻を揃えた形で返す。このアプリでは Apple Music・Unison・PetitLyrics・KuGou・LRCLIB・YouTube Music の
/// 候補だけを使う（`allowedProviders`）。
/// - `GET /v1/lyrics?title=&artist=&album=&duration=&full=1`
/// - `tracks[]`: 取得元ごとの候補。`syncLevel` は syllable / word / character / line / plain
/// - `timed[]`: 行（`start` / `end` はミリ秒）。単語単位なら `words[]`（同じくミリ秒、単語間の空白は含まない）
///
/// 既定の「quality」モードは数秒で返るが行単位の候補しか返らないことが多いので、
/// 全取得元を待つ `full=1` を使う（10秒以上かかることがある）
enum LiriQoClient {
    private static let endpoint = "https://api.liriqo-alfarrizi.my.id/v1/lyrics"

    /// LiriQo の利用規約で、2027-01-07 からすべての問い合わせに必須になる User-Agent（アプリ名とバージョン）。
    /// https://github.com/AlFarrizi-Studio/LiriQo/releases/tag/policy-2027-01-07
    static let userAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "Sonomi/\(version) (Sonos music player for iOS; +\(LrcRedClient.contactURL))"
    }()

    /// 同じく必須の X-Client-ID。インストールごとに 1 回だけ作って保存し、毎回同じものを送る
    /// （問い合わせごとに作り直すのは規約違反）
    static let clientID: String = {
        let key = "liriqoClientID"
        if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty { return saved }
        let id = "sonomi-ios-" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()

    struct Response: Decodable {
        let error: String?
        let tracks: [Track]?
    }

    struct Track: Decodable {
        let provider: String
        let upstreamProvider: String?
        /// 取得元での曲名（Apple Music では「Magnetic (Sped Up)」のように版が付く）
        var title: String? = nil
        var artist: String? = nil
        var isrc: String? = nil
        var syncLevel: String?
        let duration: Double?
        var plain: String?
        var timed: [TimedLine]?
    }

    struct TimedLine: Decodable {
        let text: String
        var start: Double
        var end: Double?
        var words: [Word]?
        let agent: String?
        let isInstrumental: Bool?
        /// Apple Music のバックコーラス。本編の行とは別の行として、同じ `key`（"L9" など）で続けて返ってくる
        var isBackground: Bool? = nil
        /// 行のキー（Apple Music の itunes:key）。バックコーラスを本編の行に結び付けるのに使う
        var key: String? = nil
    }

    struct Word: Decodable {
        let text: String
        var start: Double
        var end: Double
    }

    enum Fetch {
        case found([Track])
        case notFound
        case failed
        case cancelled
    }

    /// 候補をすべて取ってくる（選ぶのは `select`）
    /// `isrc` を渡すと、LiriQo はその録音の歌詞を取る。渡さないと LiriQo が曲名などから ISRC を割り出すが、
    /// 別の版を選ぶことがある（ILLIT「Magnetic」は長さを渡しても 123 秒の Sped Up 版になった。2026-12-05）
    static func fetch(title: String, artist: String, album: String, duration: Double,
                      isrc: String? = nil) async -> Fetch {
        guard var components = URLComponents(string: endpoint) else { return .failed }
        var items = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "full", value: "1")]
        if !artist.isEmpty { items.append(URLQueryItem(name: "artist", value: artist)) }
        if !album.isEmpty { items.append(URLQueryItem(name: "album", value: album)) }
        if duration > 0 { items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded())))) }
        if let isrc, !isrc.isEmpty { items.append(URLQueryItem(name: "isrc", value: isrc)) }
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { return .failed }

        var request = URLRequest(url: url, timeoutInterval: 25)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(clientID, forHTTPHeaderField: "X-Client-ID")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200: break
            case 404: return .notFound
            default: return .failed
            }
            let body = try JSONDecoder().decode(Response.self, from: data)
            guard body.error == nil, let tracks = body.tracks, !tracks.isEmpty else { return .notFound }
            return .found(tracks)
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed
        }
    }

    // MARK: 選び方

    static let appleMusic = "apple_music_liriqo"
    static let unison = "unison_community"
    static let petitLyrics = "petitlyrics"
    static let lrclib = "lrclib"
    static let youtubeMusic = "ytm_line"
    static let kugou = "kugou_legato"
    /// 使う取得元（優先する順）。これ以外（Kuwo・NetEase・QQ Music など）は使わない
    /// （KuGou は中国の配信サービスの中で一番正確だった。
    ///   30 曲で比べて、見つかったのは 25 曲・すべて単語単位・正確さ 0.97、混ざるのはクレジット行くらい）
    /// PetitLyrics は一時、ほかのどこにも歌詞が無いときだけ使っていたが、Unison の次に上げた（2026-12-23）
    static let allowedProviders = [appleMusic, unison, petitLyrics, kugou, lrclib, youtubeMusic]

    /// LyricFind の歌詞か。LiriQo に LyricFind だけの取得元は無く、YouTube Music の歌詞の提供元として返ってくる
    /// （ほかの提供元は Musixmatch など。12 曲のうち YouTube Music の歌詞があった 6 曲で、3 曲が LyricFind。2026-12-23）
    static func isLyricFind(_ track: Track) -> Bool {
        track.provider == youtubeMusic && track.upstreamProvider?.localizedCaseInsensitiveContains("LyricFind") == true
    }

    /// 歌詞の下の「歌詞提供」に出す取得元
    static func source(of track: Track) -> LyricsSource {
        if track.upstreamProvider == directLRCLIB { return .lrclib }
        if isLyricFind(track) { return .liriqoLyricFind }
        switch track.provider {
        case appleMusic: return .liriqoAppleMusic
        case unison: return .liriqoUnison
        case petitLyrics: return .liriqoPetitLyrics
        case lrclib: return .liriqoLRCLIB
        case youtubeMusic: return .liriqoYouTubeMusic
        case kugou: return .liriqoKuGou
        default: return .liriqo
        }
    }

    // MARK: 録音を確かめる

    /// LRCLIB から直接取った歌詞の印（`Track.upstreamProvider`）
    private static let directLRCLIB = "LRCLIB (direct)"

    /// 候補の時刻が、再生中の録音に合わせたものかを確かめる。確かめられない候補は、時刻を外して文章だけにする。
    ///
    /// - Apple Music：ISRC が再生中の録音のもの（`isrcs`）なら確か
    /// - LRCLIB：LiriQo の候補の代わりに、直接問い合わせて録音を確かめたもの（`lrclib.timed`）を使う
    /// - それ以外（ISRC の分からない Apple Music も）：曲名・アルバム・長さ・ISRC に、こちらが問い合わせた値がそのまま
    ///   入っているので、どの版のものか分からない。録音を確かめた LRCLIB の歌詞と時刻が合うときだけ使う
    ///
    /// 文章だけにした候補も、同じ名前の別の曲かもしれないので、ほかの取得元の歌詞と重ならなければ使わない
    static func verified(_ tracks: [Track], isrcs: Set<String>, lrclib: LrclibClient.Findings, redText: [String]?,
                         playing: PlayingRecording) -> [Track] {
        let title = playing.names.first?.title ?? ""
        let known = tracks.filter { allowedProviders.contains($0.provider) }
            .map { $0.provider == kugou ? withoutCredits($0, title: title) : $0 }
        var references = lrclib.texts + (redText.map { [$0] } ?? [])
        // Apple Music の曲名とアーティスト名は、本物が返ってくる
        func isNamedLikePlaying(_ track: Track) -> Bool {
            guard let name = track.title, let artist = track.artist else { return false }
            return RecordingMatch.isSameSong(RecordingDescription(title: name, artist: artist), playing)
        }
        references += known.filter { $0.provider == appleMusic && isNamedLikePlaying($0) }.map(lines(of:))

        var result = known.compactMap { track -> Track? in
            if track.provider == appleMusic {
                let hasSameMarkers = track.title.map { RecordingMatch.hardMarkers(of: $0) == playing.hardMarkers } ?? true
                if let isrc = track.isrc, isrcs.contains(isrc), hasSameMarkers { return track }
                guard isNamedLikePlaying(track) else { return nil }
            } else {
                let profile = LyricsSimilarity.Profile(lines(of: track))
                let others = references + known.filter { $0.provider != track.provider }.map(lines(of:))
                guard others.contains(where: { profile.similarity(to: LyricsSimilarity.Profile($0)) >= 0.5 }) else { return nil }
            }
            if track.provider != Self.lrclib, let reference = lrclib.timed, case .synced(let timed) = state(from: track),
               LyricsTiming.agrees(timed, reference) == true { return track }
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

    /// lrc.red の歌詞と LiriQo の候補から、表示する歌詞を選ぶ。
    ///
    /// 1. lrc.red と Apple Music：音節・単語単位の歌詞がある方を使う。
    ///    どちらにもある、またはどちらも行単位のときは lrc.red（2026-12-12）
    /// 2. どちらにも時刻付きの歌詞が無ければ、Unison → PetitLyrics → KuGou → LRCLIB → YouTube Music の時刻付きの歌詞。
    ///    KuGou は曲の頭のクレジット行・見出し行を取り除いてから使う（`withoutCredits`）
    /// 3. 時刻付きの歌詞がどこにも無ければ、lrc.red → Apple Music → LyricFind → Unison → PetitLyrics → KuGou →
    ///    LRCLIB → YouTube Music の時刻なしの歌詞
    ///
    /// 候補は、先に `verified` で再生中の録音のものかを確かめておく（確かめられない候補には時刻が無い）。
    /// 曲の長さが ±10 秒以上違う候補、曲名に再生中の曲に無い版の印（Sped Up・Remix・Live など）が付いた候補、
    /// ほかの歌詞とほとんど重ならない（別の曲に当たった）候補は使わない。
    /// （LiriQo は候補の長さを、実際の長さではなく問い合わせた長さで返すことがあるので、長さだけでは別の版を見分けられない）
    /// 何も無ければ nil
    static func select(lrcRed: [LyricLine]?, lrcRedPlain: [String]? = nil, tracks: [Track], duration: Double,
                       title: String = "", isrc: String? = nil) -> (LyricsStore.State, LyricsSource)? {
        let lrcRed = lrcRed.flatMap { lines in lines.contains { !$0.isInterlude } ? lines : nil }
        let lrcRedPlain = lrcRedPlain.flatMap { $0.isEmpty ? nil : $0 }
        let redText = lrcRed.map { $0.filter { !$0.isInterlude }.map(\.text) } ?? lrcRedPlain
        let usable = tracks.map { $0.provider == kugou ? withoutCredits($0, title: title) : $0 }.filter { track in
            guard allowedProviders.contains(track.provider) else { return false }
            if !title.isEmpty, LyricsQuery.isDifferentVersion(track.title, of: title) { return false }
            guard duration > 0, let d = track.duration, d > 0 else { return true }
            return abs(d - duration) <= 10
        }
        func isTimed(_ track: Track) -> Bool { track.syncLevel != "plain" && !(track.timed ?? []).isEmpty }
        func sameSong(_ track: Track) -> Bool { isSameSong(track, as: usable, references: redText.map { [$0] } ?? []) }

        // 1. lrc.red と Apple Music
        let apple = usable.first { $0.provider == appleMusic && isTimed($0) && sameSong($0) }
        if let lrcRed, let apple {
            if hasWords(apple) && !lrcRed.contains(where: \.isWordSynced) { return (state(from: apple), source(of: apple)) }
            return (.synced(lrcRed), .lrcRed)
        }
        if let lrcRed { return (.synced(lrcRed), .lrcRed) }
        if let apple { return (state(from: apple), source(of: apple)) }

        // 2. ほかの取得元の時刻付きの歌詞
        let others = allowedProviders.filter { $0 != appleMusic }
        for provider in others {
            if let track = usable.first(where: { $0.provider == provider && isTimed($0) && sameSong($0) }) {
                return (state(from: track), source(of: track))
            }
        }

        // 3. 時刻なしの歌詞：lrc.red、Apple Music、LyricFind、それからほかの取得元
        if let lrcRedPlain { return (.plain(lrcRedPlain), .lrcRed) }
        if let applePlain = usable.first(where: { $0.provider == appleMusic && !lines(of: $0).isEmpty && sameSong($0) }),
           case .plain(let text) = state(from: applePlain) {
            return (.plain(text), source(of: applePlain))
        }
        if let pick = usable.first(where: { isLyricFind($0) && !lines(of: $0).isEmpty && sameSong($0) }),
           case .plain(let text) = state(from: pick) {
            return (.plain(text), source(of: pick))
        }
        for provider in others {
            if let track = usable.first(where: { $0.provider == provider && !lines(of: $0).isEmpty && sameSong($0) }),
               case .plain(let text) = state(from: track) {
                return (.plain(text), source(of: track))
            }
        }
        return nil
    }

    // MARK: クレジット行を取り除く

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

    /// 候補が、ほかの候補（と lrc.red の歌詞）と同じ曲の歌詞か。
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
    private static func lines(of track: Track) -> [String] {
        if let timed = track.timed, !timed.isEmpty { return timed.map(\.text) }
        return track.plain?.components(separatedBy: .newlines) ?? []
    }

    /// 時刻付きか時刻なしの歌詞があるか
    static func hasLyrics(_ track: Track) -> Bool {
        !(track.timed ?? []).isEmpty || !(track.plain ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
            var lines: [LyricLine] = []
            /// 本編の行の、`lines` での位置とキー（バックコーラスを結び付ける先を探すため）
            var mains: [(index: Int, key: String?)] = []
            for line in timed {
                let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, line.isInstrumental != true else { continue }
                let words = wordSynced ? karaokeWords(spaced(line.words ?? [], in: text)) : []
                // 行単位の歌詞の終わりは推定値（開始 + 5秒）なので使わない
                let end = wordSynced ? line.end.map { $0 / 1000 } : nil
                let start = line.start / 1000

                // Apple Music のバックコーラスは別の行で返ってくるので、本編の行の小さい文字として付ける
                // （TTML の x-bg と同じ形）。同じキーの本編の行、なければ歌っている間に始まる直前の本編の行に付ける
                if line.isBackground == true {
                    let target = mains.last(where: { line.key != nil && $0.key == line.key })?.index
                        ?? mains.last.map(\.index).flatMap { index in
                            let main = lines[index]
                            return main.time <= start && start <= (main.endTime ?? .infinity) ? index : nil
                        }
                    if let target {
                        var main = lines[target]
                        main.background += words
                        main.backgroundText = [main.backgroundText, text].filter { !$0.isEmpty }.joined(separator: " ")
                        if let end, let mainEnd = main.endTime { main.endTime = max(mainEnd, end) }
                        lines[target] = main
                        continue
                    }
                    // 結び付ける本編の行が無ければ、バックコーラスだけの行にする
                    lines.append(LyricLine(id: 0, time: start, text: "", endTime: end,
                                           background: words, backgroundText: text, side: side(of: line, agents)))
                    continue
                }
                mains.append((lines.count, line.key))
                lines.append(LyricLine(id: 0, time: start, text: text, endTime: end, words: words,
                                       side: side(of: line, agents)))
            }
            if lines.contains(where: { !$0.isInterlude }) { return .synced(LyricLine.finalize(lines)) }
        }
        if let plain = track.plain, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .plain(plain.components(separatedBy: .newlines))
        }
        return .notFound
    }

    /// 2人以上の歌い手がいるときは、2人目以降を交互に右寄せ（Apple Musicのデュエット表示）
    private static func side(of line: TimedLine, _ agents: [String]) -> LyricLine.Side {
        guard agents.count >= 2, let agent = line.agent, let index = agents.firstIndex(of: agent) else { return .leading }
        return index % 2 == 1 ? .trailing : .leading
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
