import Foundation
import Testing
@testable import Sonomi

/// アプリとウィジェットが、同じ共有フォルダを使うこと
struct SharedArtworkTests {
    @Test func theGroupFollowsTheAppID() throws {
        let app = try #require(Bundle.main.bundleIdentifier)
        #expect(SharedArtwork.groupID == "group.\(app)")
    }

    @Test func theWidgetUsesTheSameGroup() throws {
        let plugIns = try #require(Bundle.main.builtInPlugInsURL)
        let widget = try #require(Bundle(url: plugIns.appendingPathComponent("SonomiWidgets.appex")))
        #expect(widget.object(forInfoDictionaryKey: "SonomiAppGroup") as? String == SharedArtwork.groupID)
    }

    /// 権限ファイル（.entitlements）には ID を直接書いているので、設定ファイルとずれていないこと
    @Test func theGroupIsAllowedByTheEntitlements() {
        #expect(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedArtwork.groupID) != nil)
        #expect(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.not.ours") == nil)
    }
}
