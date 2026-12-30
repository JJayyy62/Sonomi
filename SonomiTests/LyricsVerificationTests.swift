import Foundation
import Testing
@testable import Sonomi

/// 版を確かめられない歌詞の時刻を使わないこと（`LiriQoClient.verified`・`LrclibClient.findings`・保存の鍵）
struct LyricsVerificationTests {
    private let text = ["昨日の夜駅前で", "僕はビートルズを", "セックスピストルズ", "しかし何がいいんだか", "夕暮れ時部活の"]
    private let playing = PlayingRecording(
        names: [TrackNameVariant(title: "鳴り止まない", artist: "神聖かまってちゃん")], albums: ["友だちを殺してまで。"], length: .exact(232))

    private func lines(_ start: Double) -> [LyricLine] {
        text.enumerated().map { LyricLine(id: $0.offset, time: start + Double($0.offset) * 6, text: $0.element) }
    }
    private func track(_ provider: String, start: Double, title: String? = "鳴り止まない", isrc: String? = nil,
                       text: [String]? = nil) -> LiriQoClient.Track {
        LiriQoClient.Track(provider: provider, upstreamProvider: nil, title: title, artist: "神聖かまってちゃん", isrc: isrc,
                           syncLevel: "line", duration: 232, plain: nil,
                           timed: (text ?? self.text).enumerated().map {
                               LiriQoClient.TimedLine(text: $0.element, start: (start + Double($0.offset) * 6) * 1000, end: nil,
                                                      words: nil, agent: nil, isInstrumental: false)
                           })
    }
    private func pick(_ tracks: [LiriQoClient.Track], isrcs: Set<String> = [], timed: [LyricLine]? = nil,
                      texts: [[String]] = [], otherLengths: [TrackLength]? = nil) -> (LyricsStore.State, LyricsSource)? {
        let findings = LrclibClient.Findings(timed: timed, texts: texts)
        let usable = LiriQoClient.verified(tracks, isrcs: isrcs, lrclib: findings, directTexts: [], playing: playing,
                                           otherLengths: otherLengths)
        return LiriQoClient.select(lrcRed: nil, tracks: usable, duration: 232, title: "鳴り止まない")
    }

    @Test func appleMusicNeedsTheSameRecording() {
        #expect(pick([track(LiriQoClient.appleMusic, start: 14.87, isrc: "RIGHT")], isrcs: ["RIGHT"])?.0.isSynced == true)
        // 別の版：時刻は使わず、文章だけにする
        #expect(pick([track(LiriQoClient.appleMusic, start: 13.77, isrc: "WRONG")], isrcs: ["RIGHT"])?.0 == .plain(text))
        #expect(pick([track(LiriQoClient.appleMusic, start: 13.77, title: "鳴り止まない (Live)", isrc: "RIGHT")],
                     isrcs: ["RIGHT"]) == nil)
    }

    @Test func echoedMetadataIsNotTrusted() {
        // KuGou などは、問い合わせた ISRC・長さをそのまま返す
        let kugou = track(LiriQoClient.kugou, start: 13.77, isrc: "RIGHT")
        #expect(pick([kugou], isrcs: ["RIGHT"], texts: [text])?.0 == .plain(text))
        #expect(pick([kugou], isrcs: ["RIGHT"], timed: lines(14.87), texts: [text])?.1 == .lrclib)
        #expect(pick([track(LiriQoClient.kugou, start: 14.7)], timed: lines(14.87), texts: [text])?.1 == .liriqoKuGou)
    }

    /// 実例：「リライト」のシングル版で、KuGou のアルバム版の時刻が、ずれの中央値だけは近かった
    @Test func scatteredOffsetsAreNotTheSameRecording() {
        func shifted(_ offsets: [Double]) -> [LyricLine] {
            zip(lines(14.87), offsets).map { LyricLine(id: $0.id, time: $0.time + $1, text: $0.text) }
        }
        #expect(LyricsTiming.agrees(lines(14.87), shifted([0.95, 0.32, 0.34, 0.6, -1.17])) == false)
        #expect(LyricsTiming.agrees(lines(14.87), shifted([0.5, 0.4, 0.55, 0.45, 0.1])) == true)
    }

    @Test func unsupportedTextIsDropped() {
        // どの取得元とも重ならない歌詞は、同じ名前の別の曲かもしれない（YouTube Music は 4 曲に 1 曲が別の曲だった）
        #expect(pick([track(LiriQoClient.youtubeMusic, start: 14.87)]) == nil)
        #expect(pick([], texts: [text])?.0 == .plain(text))
        #expect(pick([track(LiriQoClient.kugou, start: 14.87, text: ["全く別の歌", "違う曲の歌詞", "同じ名前だけ", "他人の空似"])],
                     timed: lines(14.87), texts: [text])?.1 == .lrclib)
    }

    /// 実例：心梅「この心臓に花束を」は、使う取得元では KuGou にしか歌詞が無い
    @Test func kuGouIsUsedEvenWhenItIsTheOnlySource() {
        #expect(pick([track(LiriQoClient.kugou, start: 14.87)])?.0 == .plain(text))
    }

    @Test func textIsConfirmedByProvidersThatAreNotShown() {
        #expect(pick([track(LiriQoClient.youtubeMusic, start: 14.87), track("netease", start: 14.8)])?.0 == .plain(text))
        // 使わない取得元の歌詞そのものは出さない
        #expect(pick([track("netease", start: 14.8), track("kuwo", start: 14.8)]) == nil)
    }

    @Test func timingIsUsedWhenNoOtherRecordingFits() {
        let kugou = track(LiriQoClient.kugou, start: 14.87)   // 最後の行は 38.87 秒
        #expect(pick([kugou], otherLengths: [])?.0.isSynced == true)
        // 短い版（TV サイズなど）は、歌詞の途中で終わってしまうので、その版の歌詞ではない
        #expect(pick([kugou], otherLengths: [.exact(30)])?.0.isSynced == true)
        // 別の版の歌詞かもしれない
        #expect(pick([kugou], otherLengths: [.exact(230)])?.0 == .plain(text))
        // ほかの版があるか分からない
        #expect(pick([kugou], otherLengths: nil)?.0 == .plain(text))
        // 再生中の曲より長い
        #expect(pick([track(LiriQoClient.kugou, start: 210)], otherLengths: [])?.0 == .plain(text))
    }

    private func known(_ title: String, _ seconds: Double, album: String = "友だちを殺してまで。",
                       artist: String = "神聖かまってちゃん") -> RecordingDescription {
        RecordingDescription(title: title, artist: artist, album: album, length: .exact(seconds))
    }

    @Test func otherRecordingsAreFoundInTheCatalog() {
        let own = known("鳴り止まない", 232)
        func others(_ catalog: [RecordingDescription], _ also: [RecordingDescription] = []) -> [TrackLength]? {
            RecordingMatch.otherLengths(catalog: catalog, also: also, playing)
        }
        #expect(others([own]) == [])
        // 同じ録音のシングル、別の人の同じ名前の曲、歌の無い版は数えない
        #expect(others([own, known("鳴り止まない", 232.1, album: "鳴り止まない - Single"),
                        known("鳴り止まない", 180, artist: "別の人"), known("鳴り止まない (Instrumental)", 232)]) == [])
        #expect(others([own, known("鳴り止まない (TV size)", 89)]) == [.exact(89)])
        #expect(others([own, known("鳴り止まない -Live ver.-", 240)]) == [.exact(240)])
        #expect(others([own], [known("鳴り止まない (2011 Remaster)", 230)]) == [.exact(230)])
        // 再生中の曲がカタログに見つからなければ、ほかの版も見落としているかもしれない
        #expect(others([]) == nil)
        #expect(others([known("鳴り止まない", 180)]) == nil)
    }

    private func record(_ title: String, _ album: String, _ duration: Double, start: Double?,
                        instrumental: Bool = false) -> LrclibClient.Record {
        let lrc = start.map { start in
            text.enumerated().map { String(format: "[%02d:%05.2f] %@", Int(start + Double($0.offset) * 6) / 60,
                (start + Double($0.offset) * 6).truncatingRemainder(dividingBy: 60), $0.element) }.joined(separator: "\n")
        }
        return LrclibClient.Record(trackName: title, artistName: "神聖かまってちゃん", albumName: album, duration: duration,
                                   instrumental: instrumental, plainLyrics: nil, syncedLyrics: lrc)
    }

    @Test func lrclibUsesOnlyTheSameRecording() {
        let right = record("鳴り止まない", "友だちを殺してまで。", 232, start: 14.87)
        let remaster = record("鳴り止まない (2011 Remaster)", "サウンドトラック", 230, start: 13.77)
        let found = LrclibClient.findings([remaster, right], playing)
        #expect(found.timed?.first { !$0.isInterlude }?.time == 14.87)
        let onlyRemaster = LrclibClient.findings([remaster], playing)
        #expect(onlyRemaster.timed == nil)
        #expect(onlyRemaster.texts.count == 1)
    }

    @Test func contradictingEntriesAreNotUsed() {
        let found = LrclibClient.findings([record("鳴り止まない", "友だちを殺してまで。", 232, start: 14.87),
                                           record("鳴り止まない", "友だちを殺してまで。", 232, start: 13.5)], playing)
        #expect(found.timed == nil)
    }

    @Test func entryWithTheSameLabelWinsOverAnUnlabelledCopy() {
        // 実例：2023 年リマスター版の収録アルバム名で、元の版の時刻の歌詞も登録されている
        let remaster = PlayingRecording(names: [TrackNameVariant(title: "鳴り止まない (2023 Remaster)", artist: "神聖かまってちゃん")],
                                        albums: ["聖なる交差点"], length: .exact(230.613))
        let found = LrclibClient.findings([record("鳴り止まない", "聖なる交差点", 231, start: 15.1),
                                           record("鳴り止まない - 2023 Remaster", "聖なる交差点", 230.613, start: 13.37)], remaster)
        #expect(found.timed?.first { !$0.isInterlude }?.time == 13.37)
    }

    @Test func instrumentalMarkNeedsTheSameRecording() {
        #expect(LrclibClient.findings([record("鳴り止まない", "友だちを殺してまで。", 232, start: nil, instrumental: true)],
                                      playing).isInstrumental)
        #expect(!LrclibClient.findings([record("鳴り止まない", "別", 250, start: nil, instrumental: true)], playing).isInstrumental)
    }

    @Test func blankLRCLinesEndThePreviousLine() {
        let parsed = LrclibClient.lines(fromLRC: "[ar:x]\n[00:01.50] a\n[00:04.00]\n[00:12.00][00:20.00] b")
        #expect(parsed.map(\.time) == [1.5, 12, 20])
        #expect(parsed[0].endTime == 4)
    }

    @Test func recordingWithContradictingDescriptionsIsRejected() {
        func about(_ title: String, _ seconds: Double = 232) -> RecordingDescription {
            RecordingDescription(title: title, artist: "神聖かまってちゃん", album: "ベスト", length: .exact(seconds))
        }
        #expect(ISRCResolver.confirmed([about("鳴り止まない")], playing) == .labels)
        #expect(ISRCResolver.confirmed([about("鳴り止まない"), about("鳴り止まない (2011 Remastered)", 230.067)], playing) == nil)
    }

    @Test func namesFoundByTitleDropOtherVersionLabels() {
        let recording = PlayingRecording(title: "鳴り止まない", artist: "神聖かまってちゃん", album: "A", duration: 232,
                                         others: [TrackNameVariant(title: "Nariyamanai (2011 Remastered)", artist: "Shinsei")])
        #expect(recording.names.map(\.title) == ["鳴り止まない", "Nariyamanai"])
    }

    @MainActor @Test func savedLyricsAreKeptPerVersion() {
        func key(_ album: String, _ duration: Double, _ id: String?) -> String {
            LyricsStore.key(SongQuery(title: "X", artist: "Y", album: album, duration: duration, catalogSongID: id))
        }
        #expect(key("A", 232, "1") != key("A", 232, "2"))
        #expect(key("A", 232, nil) != key("B", 232, nil))
        #expect(key("A", 232, nil) != key("A", 230, nil))
        // 先読みではミリ秒までの長さが分かることがある
        #expect(key("A", 232.4, nil) == key("A", 232, nil))
    }
}
