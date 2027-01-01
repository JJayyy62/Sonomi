import Foundation
import Testing
@testable import Sonomi

/// ホームの「最近再生した項目」。Apple Music の再生履歴に、Sonomi から Sonos で流したものを混ぜる
@MainActor
struct RecentPlaysTests {
    private let defaults: UserDefaults
    private let recents: RecentPlays
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    init() throws {
        defaults = try #require(UserDefaults(suiteName: "RecentPlaysTests-\(UUID().uuidString)"))
        recents = RecentPlays(defaults: defaults)
    }

    private func album(_ id: String, catalogID: String? = nil) -> CatalogCollection {
        CatalogCollection(service: .appleMusic, kind: .album, serviceID: id, title: "盤\(id)", subtitle: "人", catalogID: catalogID)
    }
    private func playlist(_ id: String, _ title: String) -> CatalogCollection {
        CatalogCollection(service: .appleMusic, kind: .playlist, serviceID: id, title: title, subtitle: "")
    }
    private func at(_ minutes: Double) -> Date { start + minutes * 60 }
    private var ids: [String] { recents.items.map(\.serviceID) }

    @Test func whatSonomiPlayedComesFirst() {
        recents.merge([album("1"), album("2")], at: at(0))
        recents.add(album("3"), at: at(1))
        #expect(ids == ["3", "1", "2"])
        // Apple の履歴が前と同じなら、並びは変わらない
        recents.merge([album("1"), album("2")], at: at(2))
        #expect(ids == ["3", "1", "2"])
    }

    /// 前に読んだときより後にミュージックアプリで聴いたものは、Sonomi で流したものより前に出す
    @Test func laterPlaysInTheMusicAppMoveUp() {
        recents.merge([album("1"), album("2")], at: at(0))
        recents.add(album("3"), at: at(1))
        recents.merge([album("4"), album("1"), album("2")], at: at(2))
        #expect(ids == ["4", "3", "1", "2"])
        // 前にもあったものを、もう一度聴いたとき
        recents.merge([album("2"), album("4"), album("1")], at: at(3))
        #expect(ids == ["2", "4", "3", "1"])
    }

    /// 件数の上限や削除で、一覧の終わりに古いものが現れても、新しく聴いたことにはしない
    @Test func olderItemsAppearingAtTheEndStayLast() {
        recents.merge([album("1"), album("2"), album("3")], at: at(0))
        recents.add(album("5"), at: at(1))
        recents.merge([album("1"), album("3"), album("4")], at: at(2))
        #expect(ids == ["5", "1", "2", "3", "4"])
    }

    @Test func theSameAlbumAppearsOnce() {
        recents.merge([album("1"), album("2")], at: at(0))
        recents.add(album("2"), at: at(1))
        #expect(ids == ["2", "1"])
        // ライブラリのアルバム（l.）とカタログのアルバム。流したほう（追加した曲だけのほう）を残す
        recents.add(album("l.a", catalogID: "1"), at: at(2))
        #expect(ids == ["l.a", "2"])
    }

    /// 自分で作ったプレイリストは、ライブラリ（p.）と再生履歴（pl.u-）で ID が違う
    @Test func myOwnPlaylistAppearsOnce() {
        recents.merge([playlist("pl.u-x", "朝"), playlist("pl.1", "朝")], at: at(0))
        recents.add(playlist("p.y", "朝"), at: at(1))
        #expect(ids == ["pl.u-x", "pl.1"])
        recents.add(playlist("p.z", "夜"), at: at(2))
        #expect(ids == ["p.z", "pl.u-x", "pl.1"])
    }

    @Test func itIsRememberedAndLimited() {
        recents.merge([album("a")], at: at(0))
        for i in 1...40 { recents.add(album("\(i)"), at: at(Double(i))) }
        #expect(recents.items.count == 30)
        let reopened = RecentPlays(defaults: defaults)
        #expect(reopened.items == recents.items)
        // 読み直した Apple の履歴を、新しく聴いたものと取り違えない
        reopened.merge([album("a")], at: at(50))
        #expect(reopened.items.first?.serviceID == "40")
    }

    @Test func favoritesAreRecognized() throws {
        func item(_ uri: String) -> DIDLItem {
            var item = DIDLItem(id: "FV:2/1", title: "題")
            item.resURI = uri
            return item
        }
        #expect(RecentPlays.content(of: item("x-rincon-cpcontainer:1004206calbum%3a123?sid=204&flags=8300&sn=1"))
                == .album(.appleMusic, id: "123", title: "題"))
        #expect(RecentPlays.content(of: item("x-rincon-cpcontainer:1006206clibraryplaylist%3ap.abc?sid=204&flags=8300&sn=1"))
                == .playlist(.appleMusic, id: "p.abc", title: "題"))
        #expect(RecentPlays.content(of: item("x-sonos-http:song%3a101.mp4?sid=204&flags=8224&sn=1"))
                == .song(.appleMusic, id: "101", title: "題"))
        #expect(RecentPlays.content(of: item("x-sonosapi-stream:s1234?sid=254")) == nil)
        #expect(RecentPlays.content(of: item("x-sonos-spotify:spotify%3atrack%3aabc?sid=9&sn=1")) == nil)
    }
}

/// おすすめの中の「最近の再生」を見分ける
@MainActor
struct RepeatedRecommendationTests {
    @Test func recentlyPlayedRecommendationsAreFoundByKind() async {
        let music = AppleMusicService(status: .authorized, api: AppleMusicAPI(retryDelays: []) { request in
            #expect(request.url!.path().hasSuffix("me/recommendations"))
            return (Data(#"{"data":[{"id":"1","attributes":{"kind":"music-recommendations","title":{"stringForDisplay":"おすすめ"}}},{"id":"2","attributes":{"kind":"recently-played","title":{"stringForDisplay":"最近の再生"}}}]}"#.utf8), 200)
        })
        let repeated = await music.recentlyPlayedRecommendations()
        #expect(repeated == ["2", "最近の再生"])
    }

    /// 調べられなければ、何も隠さない
    @Test func nothingIsHiddenWhenItCannotBeRead() async {
        let music = AppleMusicService(status: .authorized, api: AppleMusicAPI(retryDelays: []) { _ in (Data(), 500) })
        #expect(await music.recentlyPlayedRecommendations().isEmpty)
    }
}
