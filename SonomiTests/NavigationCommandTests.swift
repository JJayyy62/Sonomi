import Testing
@testable import Sonomi

/// メニューとキーボードのショートカットで開く画面
@MainActor
struct NavigationCommandTests {
    @Test func playerShortcutOpensAndCloses() {
        let navigator = AppNavigator()
        navigator.apply(.player)
        #expect(navigator.showNowPlaying)
        navigator.apply(.player)
        #expect(!navigator.showNowPlaying)
    }

    @Test func panelShortcutOpensThePlayerThenClosesOnlyThePanel() {
        let navigator = AppNavigator()
        // 前に開いていた欄が残っていても、再生画面が閉じているときは開く
        navigator.panel = .queue
        navigator.apply(.panel(.queue))
        #expect(navigator.showNowPlaying && navigator.panel == .queue)
        navigator.apply(.panel(.lyrics))
        #expect(navigator.showNowPlaying && navigator.panel == .lyrics)
        navigator.apply(.panel(.lyrics))
        #expect(navigator.showNowPlaying && navigator.panel == .none)
    }

    @Test func searchShortcutLeavesThePlayerAndOpensTheField() {
        let navigator = AppNavigator()
        navigator.showNowPlaying = true
        navigator.paths[.search] = [.musicLibrary]
        navigator.apply(.search)
        #expect(!navigator.showNowPlaying)
        #expect(navigator.section == .search)
        #expect(navigator.paths[.search] == [])
        #expect(navigator.wantsSearchFocus)
    }
}
