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
                      texts: [[String]] = []) -> (LyricsStore.State, LyricsSource)? {
        let findings = LrclibClient.Findings(timed: timed, texts: texts)
        let usable = LiriQoClient.verified(tracks, isrcs: isrcs, lrclib: findings, redText: nil, playing: playing)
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

    @Test func unsupportedTextIsDropped() {
        // どの取得元とも重ならない歌詞は、同じ名前の別の曲かもしれない
        #expect(pick([track(LiriQoClient.kugou, start: 14.87)]) == nil)
        #expect(pick([], texts: [text])?.0 == .plain(text))
        #expect(pick([track(LiriQoClient.kugou, start: 14.87, text: ["全く別の歌", "違う曲の歌詞", "同じ名前だけ", "他人の空似"])],
                     timed: lines(14.87), texts: [text])?.1 == .lrclib)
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
