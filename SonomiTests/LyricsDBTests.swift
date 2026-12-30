import Foundation
import Testing
@testable import Sonomi

/// LyricsDB の歌詞を、再生中の録音のものと確かめられたときだけ時刻付きで使う
struct LyricsDBTests {
    private let playing = PlayingRecording(names: [TrackNameVariant(title: "夜に駆ける", artist: "YOASOBI")],
                                           albums: ["夜に駆ける - Single"], length: .exact(261.013),
                                           catalogID: "1490256995")

    private func track(isrc: String? = "JPP301900716", appleID: String? = "1490256995", title: String = "夜に駆ける",
                       artist: String = "YOASOBI", seconds: Double = 261.013) -> LyricsDBClient.Track {
        LyricsDBClient.Track(id: "a", isrc: isrc, appleMusicId: appleID, title: title, artists: [artist],
                             album: "THE BOOK", durationMs: seconds * 1000, hasLyrics: true)
    }

    private func lines(shift: Double = 0) -> [LyricLine] {
        ["沈むように溶けて", "二人だけの空が", "さよならだけだった", "その一言で全てが", "日が沈み出した空と"].enumerated()
            .map { LyricLine(id: $0.offset, time: Double($0.offset + 1) * 6 + shift, text: $0.element) }
    }

    // MARK: 曲

    @Test func trackIsReadFromTheAPI() throws {
        let json = #"{"id":"047b","isrc":"JPP301900716","appleMusicId":"1490256995","title":"夜に駆ける","artists":["YOASOBI"],"album":"THE BOOK","durationMs":258840,"lyricsType":"word","hasLyrics":true}"#
        let track = try JSONDecoder().decode(LyricsDBClient.Track.self, from: Data(json.utf8))
        #expect(track.isrc == "JPP301900716")
        #expect(track.recording.length == .exact(258.84))
    }

    @Test func confirmedISRCIsThePlayingRecording() {
        #expect(LyricsDBClient.isPlaying(track(appleID: nil, artist: "別名"), isrcs: ["JPP301900716"], playing))
        #expect(!LyricsDBClient.isPlaying(track(appleID: nil, artist: "別名"), isrcs: ["JPXXX0000000"], playing))
    }

    @Test func sameAppleMusicSongIsThePlayingRecording() {
        #expect(LyricsDBClient.isPlaying(track(isrc: nil, artist: "別名"), isrcs: [], playing))
        #expect(!LyricsDBClient.isPlaying(track(isrc: nil, appleID: "1", artist: "別名"), isrcs: [], playing))
    }

    @Test func anotherVersionIsRejectedEvenWithTheSameISRC() {
        #expect(!LyricsDBClient.isPlaying(track(title: "夜に駆ける (Live)"), isrcs: ["JPP301900716"], playing))
    }

    // MARK: 時刻

    /// 別の曲 ID で登録されている曲
    private func other(seconds: Double = 261.013) -> LyricsDBClient.Track { track(appleID: "1", seconds: seconds) }

    /// 実例：「夜に駆ける」は「THE BOOK」の長さで登録されているが、時刻は登録された曲 ID（シングル）のもの
    @Test func timingBelongsToTheRegisteredAppleMusicSong() {
        #expect(LyricsDBClient.isTimingTrusted(lines(), of: track(seconds: 258.84), playing, references: [lines(shift: 0.8)],
                                               unsure: [lines(shift: 0.8)]))
    }

    @Test func timingIsUsedWhenTheLengthMatchesAndNothingContradicts() {
        #expect(LyricsDBClient.isTimingTrusted(lines(), of: other(), playing, references: []))
    }

    @Test func timingIsNotUsedWhenOnlyTheLengthDiffers() {
        #expect(!LyricsDBClient.isTimingTrusted(lines(), of: other(seconds: 258.84), playing, references: []))
    }

    @Test func timingIsUsedWhenAConfirmedSourceAgreesDespiteTheLength() {
        #expect(LyricsDBClient.isTimingTrusted(lines(), of: other(seconds: 258.84), playing, references: [lines(shift: 0.1)]))
    }

    @Test func timingIsNotUsedWhenConfirmedSourcesDisagree() {
        #expect(!LyricsDBClient.isTimingTrusted(lines(), of: other(), playing, references: [lines(shift: 0.8)]))
    }

    @Test func oneAgreeingSourceIsEnough() {
        #expect(LyricsDBClient.isTimingTrusted(lines(), of: other(), playing, references: [lines(shift: 0.8), lines()]))
    }

    /// 実例：「THE BOOK」の「夜に駆ける」。長さは合うのに時刻はシングルのもので、lrc.red と 0.8 秒食い違う
    @Test func unsureSourceCanOnlyRaiseDoubt() {
        #expect(!LyricsDBClient.isTimingTrusted(lines(), of: other(), playing, references: [], unsure: [lines(shift: 0.8)]))
        #expect(!LyricsDBClient.isTimingTrusted(lines(), of: other(seconds: 250), playing, references: [], unsure: [lines()]))
        #expect(LyricsDBClient.isTimingTrusted(lines(), of: other(), playing, references: [lines()], unsure: [lines(shift: 0.8)]))
    }

    // MARK: 歌詞

    /// LyricsDB の TTML は、単語の間に改行と空白が入っている（単語の間の空白は、単語の中に入っている）
    @Test func indentationIsNotPartOfTheLyrics() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
          <body dur="0:05.000">
            <div begin="1.000" end="4.000">
              <p begin="1.000" end="4.000" ttm:agent="v1">
                <span begin="1.000" end="1.500">Hello </span>
                <span begin="1.500" end="2.000">wor</span>
                <span begin="2.000" end="2.500">ld</span>
                <span ttm:role="x-bg" begin="3.000" end="4.000">
                  <span begin="3.000" end="3.500">(Oh </span>
                  <span begin="3.500" end="4.000">oh)</span>
                </span>
              </p>
            </div>
          </body>
        </tt>
        """
        guard case .synced(let parsed) = LyricsDBClient.state(fromTTML: ttml) else { Issue.record("時刻付きではない"); return }
        let line = try #require(parsed.first { !$0.isInterlude })
        #expect(line.text == "Hello world")
        #expect(line.backgroundText == "(Oh oh)")
        #expect(line.isWordSynced)
    }

    @Test func untimedTTMLBecomesPlainText() {
        let ttml = "<tt><body><div>\n<p>一行目</p>\n<p>二行目</p>\n</div></body></tt>"
        #expect(LyricsDBClient.state(fromTTML: ttml) == .plain(["一行目", "二行目"]))
        #expect(LyricsDBClient.state(fromTTML: "<tt><body/></tt>") == .notFound)
    }

    // MARK: 曲 ID

    @Test func catalogIDComesFromTheMatchOnlyForTheSameRecording() {
        func match(_ seconds: Double) -> TrackNameLocalizer.CatalogMatch {
            TrackNameLocalizer.CatalogMatch(title: "夜に駆ける", artist: "YOASOBI", album: "夜に駆ける - Single",
                                            songURL: URL(string: "https://music.apple.com/jp/album/x/1490256978?i=1490256995&uo=4"),
                                            duration: seconds)
        }
        func id(_ seconds: Double) -> String? {
            PlayingRecording(title: "夜に駆ける", artist: "YOASOBI", album: "夜に駆ける - Single", duration: 261,
                             match: match(seconds)).catalogID
        }
        #expect(id(261.013) == "1490256995")
        #expect(id(258.84) == nil)
        #expect(PlayingRecording(title: "a", artist: "b", album: "", duration: 1, catalogSongID: "42").catalogID == "42")
    }
}
