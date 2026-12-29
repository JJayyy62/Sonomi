import Testing
@testable import Sonomi

/// ショートカットと Siri から送る操作
struct PlaybackShortcutTests {
    /// 決まった時刻に「再生」を送る使い方で、もう再生中なのに止めてしまわない
    @Test func playAndPauseDoNothingWhenAlreadyInThatState() {
        #expect(PlaybackCommand.play.changesPlayback(isPlaying: false))
        #expect(!PlaybackCommand.play.changesPlayback(isPlaying: true))
        #expect(PlaybackCommand.pause.changesPlayback(isPlaying: true))
        #expect(!PlaybackCommand.pause.changesPlayback(isPlaying: false))
    }

    @Test func toggleAlwaysChangesPlayback() {
        #expect(PlaybackCommand.togglePlayPause.changesPlayback(isPlaying: true))
        #expect(PlaybackCommand.togglePlayPause.changesPlayback(isPlaying: false))
    }

    @Test func skippingIsNotPlayOrPause() {
        #expect(!PlaybackCommand.next.changesPlayback(isPlaying: true))
    }
}
