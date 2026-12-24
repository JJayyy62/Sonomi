import Foundation
import Testing
@testable import Sonomi

/// 別の版・別のアルバム・同じ名前の別の曲の歌詞を取り違えないこと（値はすべて実際のカタログのもの。2026-12-25）
struct RecordingMatchTests {
    private func playing(_ title: String, _ artist: String, _ album: String, _ seconds: Double,
                         others: [TrackNameVariant] = []) -> PlayingRecording {
        PlayingRecording(names: [TrackNameVariant(title: title, artist: artist)] + others, albums: [album],
                         length: .exact(seconds))
    }
    private func candidate(_ title: String, _ artist: String, _ album: String?, _ length: TrackLength?) -> RecordingDescription {
        RecordingDescription(title: title, artist: artist, album: album, length: length)
    }

    @Test func remasterFromAnotherAlbumIsRejected() {
        let song = playing("ロックンロールは鳴り止まないっ", "Shinsei kamattechan", "友だちを殺してまで。", 232.0,
                           others: [TrackNameVariant(title: "ロックンロールは鳴り止まないっ", artist: "神聖かまってちゃん")])
        #expect(RecordingMatch.evidence(candidate("ロックンロールは鳴り止まないっ (2011 Remastered)", "Shinsei kamattechan",
            "劇場版 神聖かまってちゃん ロックンロールは鳴り止まないっ サウンドトラック", .exact(230.067)), song) == nil)
        #expect(RecordingMatch.evidence(candidate("ロックンロールは鳴り止まないっ", "神聖かまってちゃん",
            "友だちを殺してまで。", .truncated(232)), song) == .exact)
    }

    @Test func remastersOfTheSameSongAreToldApart() {
        let song = playing("ロックンロールは鳴り止まないっ (2023 Remaster)", "神聖かまってちゃん", "聖なる交差点", 230.613)
        #expect(RecordingMatch.evidence(candidate("ロックンロールは鳴り止まないっ (2011 remaster)", "神聖かまってちゃん",
            "劇場版 サウンドトラック", .truncated(230)), song) == nil)
        #expect(RecordingMatch.evidence(candidate("ロックンロールは鳴り止まないっ - 2023 Remaster", "神聖かまってちゃん",
            "聖なる交差点 (International Version)", .truncated(230)), song) == .exact)
    }

    @Test func rerecordingOfIdenticalLengthIsRejected() {
        let original = playing("Shake It Off", "Taylor Swift", "1989", 219.209)
        let rerecorded = candidate("Shake It Off (Taylor's Version)", "Taylor Swift", "1989 (Taylor's Version)", .exact(219.209))
        #expect(RecordingMatch.evidence(rerecorded, original) == nil)
        #expect(RecordingMatch.evidence(candidate("Shake It Off", "Taylor Swift", "1989 (Deluxe)", .truncated(219)), original) == .exact)
        let new = playing("Shake It Off (Taylor's Version)", "Taylor Swift", "1989 (Taylor's Version) [Deluxe]", 219.209)
        #expect(RecordingMatch.evidence(rerecorded, new) == .exact)
        #expect(RecordingMatch.evidence(candidate("Shake It Off", "Taylor Swift", "1989", .exact(219.209)), new) == nil)
    }

    @Test func differentlyLabelledEntryOnTheSameAlbumIsWeaker() {
        let song = playing("ロックンロールは鳴り止まないっ (2023 Remaster)", "神聖かまってちゃん", "聖なる交差点", 230.613)
        #expect(RecordingMatch.evidence(candidate("ロックンロールは鳴り止まないっ", "神聖かまってちゃん", "聖なる交差点",
                                                  .truncated(231)), song) == .album)
    }

    @Test func labelsInEitherLanguageCount() {
        let song = playing("Rewrite (2016 Rerecorded)", "Asian Kung-Fu Generation", "ソルファ (2016)", 279.853,
                           others: [TrackNameVariant(title: "リライト (2016 Version)", artist: "ASIAN KUNG-FU GENERATION")])
        #expect(RecordingMatch.evidence(candidate("リライト (2016 Version) (2016 Rerecorded)", "ASIAN KUNG-FU GENERATION",
                                                  "ソルファ (2016)", .truncated(279)), song) == .exact)
        #expect(RecordingMatch.evidence(candidate("リライト", "ASIAN KUNG-FU GENERATION", "ソルファ", .truncated(225)), song) == nil)
    }

    @Test func liveAlbumWithoutALabelIsNotTheStudioVersion() {
        // 「BOYS DON'T CRY」はライブ盤だが、曲名にもアルバム名にも印が無い
        let song = playing("Lolita Kills Me", "Art-School", "Boys Don't Cry", 164.627,
                           others: [TrackNameVariant(title: "ロリータ キルズ ミー", artist: "ART-SCHOOL")])
        #expect(RecordingMatch.evidence(candidate("ロリータ　キルズ　ミー", "ART-SCHOOL", "MEAN STREET", .truncated(152)), song) == nil)
    }

    @Test func missingRemasterLabelNeedsTheIdenticalLength() {
        let song = playing("Hotel California", "Eagles", "Hotel California", 391.357)
        let title = "Hotel California (2013 Remaster)"
        #expect(RecordingMatch.evidence(candidate(title, "Eagles", "Selected Works", .exact(391.376)), song) == .sameLength)
        #expect(RecordingMatch.evidence(candidate(title, "Eagles", "Selected Works", .exact(391.6)), song) == nil)
        #expect(RecordingMatch.evidence(candidate(title, "Eagles", "Selected Works", .truncated(391)), song) == nil)
        // 長さが同じでも、再録やリマスターの年の違いは別の版
        #expect(!RecordingMatch.differsOnlyByRemaster("Shake It Off", "Shake It Off (Taylor's Version)"))
        #expect(!RecordingMatch.differsOnlyByRemaster("X (2011 Remaster)", "X (2023 Remaster)"))
    }

    @Test func rerecordingOfTheOriginalSingleIsRejected() {
        let song = playing("天体観測", "BUMP OF CHICKEN", "天体観測 - Single", 264.107)
        #expect(RecordingMatch.evidence(candidate("天体観測 (2022 Rerecording Version)", "BUMP OF CHICKEN",
                                                  "天体観測", .exact(262.528)), song) == nil)
    }

    @Test func singleAndEPOfTheSameNameAreDifferentAlbums() {
        // yonige「芽吹くとき」：シングル 219.200 秒、EP 219.294 秒
        #expect(!RecordingMatch.isSameAlbum("芽吹くとき - Single", "芽吹くとき - EP"))
        #expect(!RecordingMatch.isSameAlbum("Blooming With you - EP", "Blooming With you - Single"))
        #expect(RecordingMatch.isSameAlbum("芽吹くとき - EP", "芽吹くとき - EP"))
        // Deezer などはシングルか EP かを書かないので、どちらとも決められない
        #expect(RecordingMatch.isSameAlbum("芽吹くとき - EP", "芽吹くとき"))
        #expect(RecordingMatch.isSameAlbum("1989", "1989 (Deluxe)"))
    }

    /// 同じアルバムでも、ストアによってかっこの有無が違うことがある
    @Test func bracketsAloneDoNotMakeAnotherAlbum() {
        #expect(RecordingMatch.isSameAlbum("Made in Abyss (Original Soundtrack 4)", "MADE IN ABYSS ORIGINAL SOUNDTRACK 4"))
        #expect(!RecordingMatch.isSameAlbum("Made in Abyss (Original Soundtrack 4)", "MADE IN ABYSS ORIGINAL SOUNDTRACK 3"))
        #expect(!RecordingMatch.isSameAlbum("1989", "1989 Taylor's Version"))
    }

    @Test func versionMarkerOnEitherSideIsRejected() {
        let studio = candidate("Creep", "Radiohead", "Creep - EP", .exact(238.64))
        #expect(RecordingMatch.evidence(studio, playing("Creep (Acoustic)", "Radiohead", "Creep - EP", 238.64)) == nil)
        #expect(RecordingMatch.evidence(candidate("First Love (Live Version)", "UTADA HIKARU", nil, .exact(258.6)),
                                        playing("First Love", "HIKARU UTADA", "First Love", 258.627)) == nil)
    }

    @Test func unlabelledTrackOnALiveAlbumIsRejected() {
        let song = playing("Reborn", "syrup16g", "delayed", 361.107)
        #expect(RecordingMatch.evidence(candidate("Reborn", "syrup16g", "Live at Budokan", .exact(361.0)), song) == nil)
        #expect(RecordingMatch.evidence(candidate("Reborn", "syrup16g", "Best", .exact(361.0)), song) == .labels)
    }

    @Test func sameTitleByAnotherArtistIsRejected() {
        let song = playing("うっせぇわ", "Ado", "狂言", 203)
        #expect(RecordingMatch.evidence(candidate("うっせぇわ", "Adonis", "狂言", .exact(203)), song) == nil)
        #expect(RecordingMatch.evidence(candidate("うっせぇわ", "Ado & syudou", "狂言", .exact(203)), song) == .exact)
    }

    @Test func unknownLengthIsNeverAMatch() {
        var song = playing("Lemon", "米津玄師", "Lemon", 255)
        #expect(RecordingMatch.evidence(candidate("Lemon", "米津玄師", "Lemon", nil), song) == nil)
        song.length = nil
        #expect(RecordingMatch.evidence(candidate("Lemon", "米津玄師", "Lemon", .exact(255)), song) == nil)
    }

    @Test func labelsIgnoreSpelling() {
        #expect(RecordingMatch.labels(of: "Let It Be (2009 - Remaster)") == RecordingMatch.labels(of: "Let It Be (Remastered 2009)"))
        #expect(RecordingMatch.labels(of: "X(2015remaster)") == RecordingMatch.labels(of: "X - 2015 Remaster"))
        #expect(RecordingMatch.labels(of: "X (feat. Y)").isEmpty)
        #expect(RecordingMatch.labels(of: "X (Taylor's Version)") == ["taylors"])
    }

    @Test func truncatedLengthsKeepTheirRange() {
        #expect(TrackLength.truncated(229).gap(to: .exact(229.32)) == 0)
        #expect(abs(TrackLength.truncated(229).gap(to: .exact(232)) - 2) < 0.001)
    }

    // MARK: 時刻

    private func lines(_ start: Double, shift: Double = 0) -> [LyricLine] {
        ["昨日の夜駅前", "僕はビートルズ", "セックスピストルズ", "しかし何がいい", "夕暮れ時部活"].enumerated().map {
            LyricLine(id: $0.offset, time: start + Double($0.offset) * 6 + shift, text: $0.element)
        }
    }

    @Test func timingShiftedByAnotherMasterDisagrees() {
        #expect(LyricsTiming.agrees(lines(14.87), lines(14.87, shift: 0.2)) == true)
        #expect(LyricsTiming.agrees(lines(14.87), lines(14.87, shift: -1.1)) == false)
        #expect(LyricsTiming.agrees(lines(14.87), Array(lines(14.87).prefix(2))) == nil)
    }
}
