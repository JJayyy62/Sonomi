import Foundation
import Testing
@testable import Sonomi

/// 歌詞の取得元の優先順位（`LiriQoClient.select`）
struct LyricsSourceOrderTests {
    private let text = ["沈むように溶けてゆくように", "二人だけの空が広がる夜に"]

    private func track(_ provider: String, upstream: String? = nil, timed: Bool = true) -> LiriQoClient.Track {
        LiriQoClient.Track(
            provider: provider, upstreamProvider: upstream, syncLevel: timed ? "line" : "plain", duration: nil,
            plain: text.joined(separator: "\n"),
            // LiriQo は時刻なしの歌詞でも、開始が 0 の行を返す
            timed: text.enumerated().map { index, line in
                LiriQoClient.TimedLine(text: line, start: timed ? Double(index + 1) * 5000 : 0, end: nil, words: nil,
                                       agent: nil, isInstrumental: false)
            })
    }

    private func source(_ tracks: [LiriQoClient.Track]) -> LyricsSource? {
        LiriQoClient.select(lrcRed: nil, tracks: tracks, duration: 200)?.1
    }

    @Test func timedLyricsFollowTheChosenOrder() {
        let order: [(LiriQoClient.Track, LyricsSource)] = [
            (track(LiriQoClient.appleMusic), .liriqoAppleMusic),
            (track(LiriQoClient.unison), .liriqoUnison),
            (track(LiriQoClient.petitLyrics), .liriqoPetitLyrics),
            (track(LiriQoClient.kugou), .liriqoKuGou),
            (track(LiriQoClient.lrclib), .liriqoLRCLIB),
            (track(LiriQoClient.youtubeMusic, upstream: "Musixmatch"), .liriqoYouTubeMusic),
        ]
        for start in order.indices {
            #expect(source(order[start...].reversed().map(\.0)) == order[start].1)
        }
    }

    private func lines(words: Bool) -> [LyricLine] {
        text.enumerated().map { index, line in
            let start = Double(index + 1) * 5
            return LyricLine(id: index, time: start, text: line,
                             words: words ? [LyricWord(start: start, end: start + 1, text: line)] : [])
        }
    }

    /// LyricsDB → lrc.red → LiriQo の順
    @Test func lyricsDBComesFirstThenLrcRedThenLiriQo() {
        func source(db: [LyricLine]?, red: [LyricLine]?) -> LyricsSource? {
            LiriQoClient.select(lyricsDB: db, lrcRed: red, tracks: [track(LiriQoClient.appleMusic)], duration: 200)?.1
        }
        #expect(source(db: lines(words: true), red: lines(words: true)) == .lyricsDB)
        #expect(source(db: lines(words: false), red: lines(words: false)) == .lyricsDB)
        #expect(source(db: nil, red: lines(words: true)) == .lrcRed)
        #expect(source(db: nil, red: nil) == .liriqoAppleMusic)
    }

    /// LyricsDB に時刻付きの歌詞があれば、ほかに単語単位の歌詞があっても、行単位のまま使う
    @Test func lineSyncedLyricsDBBeatsWordSyncedLrcRed() {
        #expect(LiriQoClient.select(lyricsDB: lines(words: false), lrcRed: lines(words: true),
                                    tracks: [track(LiriQoClient.appleMusic)], duration: 200)?.1 == .lyricsDB)
    }

    /// LyricsDB の歌詞に時刻が無い（または再生中の版の時刻と確かめられない）ときは、時刻付きの lrc.red を使う
    @Test func timedLrcRedBeatsUntimedLyricsDB() {
        #expect(LiriQoClient.select(lyricsDBPlain: text, lrcRed: lines(words: false), tracks: [],
                                    duration: 200)?.1 == .lrcRed)
    }

    /// 時刻なしの歌詞は、ほかの取得元の時刻付きの歌詞より後
    @Test func untimedLyricsDBComesFirstAmongUntimedLyrics() {
        func source(_ tracks: [LiriQoClient.Track]) -> LyricsSource? {
            LiriQoClient.select(lyricsDBPlain: text, lrcRed: nil, lrcRedPlain: text, tracks: tracks, duration: 200)?.1
        }
        #expect(source([]) == .lyricsDB)
        #expect(source([track(LiriQoClient.kugou)]) == .liriqoKuGou)
    }

    /// LyricsDB の時刻付きの歌詞か、lrc.red の単語単位の歌詞があれば、10 秒以上かかる LiriQo には問い合わせない
    @Test func liriqoIsAskedOnlyWhenItCouldBeUsed() {
        #expect(!LyricsService.needsLiriQo(lyricsDB: .synced(lines(words: true)), lrcRed: .notFound))
        #expect(!LyricsService.needsLiriQo(lyricsDB: .failed, lrcRed: .synced(lines(words: true))))
        #expect(!LyricsService.needsLiriQo(lyricsDB: .synced(lines(words: false)), lrcRed: .notFound))
        #expect(LyricsService.needsLiriQo(lyricsDB: .plain(text), lrcRed: .synced(lines(words: false))))
        #expect(LyricsService.needsLiriQo(lyricsDB: .notFound, lrcRed: .plain(text)))
    }

    @Test func timedLyricFindIsTreatedAsYouTubeMusic() {
        let lyricFind = track(LiriQoClient.youtubeMusic, upstream: "LyricFind")
        #expect(source([lyricFind, track(LiriQoClient.lrclib)]) == .liriqoLRCLIB)
        #expect(source([lyricFind, track(LiriQoClient.appleMusic, timed: false)]) == .liriqoLyricFind)
    }

    @Test func untimedLyricFindComesRightAfterAppleMusic() {
        let lyricFind = track(LiriQoClient.youtubeMusic, upstream: "LyricFind", timed: false)
        #expect(source([lyricFind, track(LiriQoClient.lrclib)]) == .liriqoLRCLIB)
        #expect(source([track(LiriQoClient.unison, timed: false), lyricFind]) == .liriqoLyricFind)
        #expect(source([lyricFind, track(LiriQoClient.appleMusic, timed: false)]) == .liriqoAppleMusic)
    }

    @Test func untimedPetitLyricsFollowsUnison() {
        let petit = track(LiriQoClient.petitLyrics, timed: false)
        #expect(source([track(LiriQoClient.kugou, timed: false), petit]) == .liriqoPetitLyrics)
        #expect(source([petit, track(LiriQoClient.unison, timed: false)]) == .liriqoUnison)
    }

    @Test func creditNamesOnlyTheService() {
        #expect(LyricsSource.liriqoKuGou.displayName == "LiriQo")
        #expect(LyricsSource.liriqoYouTubeMusic.displayName == "LiriQo")
        #expect(LyricsSource.lrcRed.displayName == "lrc.red")
        #expect(LyricsSource.lyricsDB.displayName == "LyricsDB")
        #expect(LyricsSource.lyricsDB.link?.host() == "lyricsdb.kollod.dev")
    }

    @Test func lyricsSavedBeforeTheOrderChangedAreLookedUpAgain() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = LyricsDiskCache(directory: directory)
        /// 保存した日時を、順番を変える前に書き換える
        func saveOld(_ key: String, _ state: LyricsStore.State, source: LyricsSource) async throws {
            let before = Set((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            await cache.save(key, state: state, source: source)
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            let file = try #require(files.first { !before.contains($0) })
            var entry = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            // 2026-12-22 00:00 UTC
            entry["savedAt"] = Date(timeIntervalSince1970: 1_797_897_600).timeIntervalSinceReferenceDate
            try JSONSerialization.data(withJSONObject: entry).write(to: file)
        }
        let synced = LyricsStore.State.synced([LyricLine(id: 0, time: 1, text: text[0])])
        try await saveOld("kugou", synced, source: .liriqoKuGou)
        try await saveOld("unison", synced, source: .liriqoUnison)
        // 時刻なしの歌詞は、PetitLyrics に時刻付きの歌詞があれば替わる
        try await saveOld("plain", .plain(text), source: .lrcRed)
        await cache.save("new", state: synced, source: .liriqoKuGou)
        #expect(await cache.load("kugou") == nil)
        #expect(await cache.load("unison") != nil)
        #expect(await cache.load("plain") == nil)
        #expect(await cache.load("new") != nil)
    }

    /// 順番を変える前に保存した歌詞のうち、順番が下になった取得元のものだけを探し直す
    @Test func onlyLoweredSourcesAreOutdated() {
        func outdated(_ source: LyricsSource?, untimed: Bool = false, at seconds: TimeInterval) -> Bool {
            LyricsOrderChange.isOutdated(source: source, isUntimed: untimed, savedAt: Date(timeIntervalSince1970: seconds))
        }
        for source in [LyricsSource.lrcRed, .liriqoAppleMusic] {
            #expect(outdated(source, at: 1_798_815_599))
            #expect(!outdated(source, at: 1_798_815_600))
        }
        #expect(!outdated(.lyricsDB, at: 1_798_815_599))
        for source in [LyricsSource.liriqoKuGou, .liriqoLRCLIB, .liriqoYouTubeMusic, .liriqoLyricFind] {
            #expect(outdated(source, at: 1_798_029_857))
            #expect(!outdated(source, at: 1_798_029_858))
        }
        for source in [LyricsSource.liriqoUnison, .liriqoPetitLyrics, .lyricsDB, .lrclib, nil] {
            #expect(!outdated(source, at: 1_798_029_857))
            #expect(outdated(source, untimed: true, at: 1_798_029_857))
            #expect(!outdated(source, untimed: true, at: 1_798_029_858))
        }
    }

    /// 端末に保存する値なので、変えると保存済みの歌詞が読めなくなる
    @Test func savedSourceNamesNeverChange() {
        #expect([LyricsSource.lrcRed, .lrclib, .liriqoAppleMusic, .liriqoLyricFind, .liriqoUnison, .liriqoPetitLyrics,
                 .liriqoLRCLIB, .liriqoYouTubeMusic, .liriqoKuGou, .liriqo].map(\.rawValue)
                == ["lrc.red", "LRCLIB", "LiriQo(Apple Music)", "LiriQo(LyricFind)", "LiriQo(Unison)",
                    "LiriQo(PetitLyrics)", "LiriQo(LRCLIB)", "LiriQo(YouTube Music)", "LiriQo(KuGou)", "LiriQo"])
    }
}
