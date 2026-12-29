import Foundation
import Testing
@testable import Sonomi

/// 読み込みに失敗したときの表示
struct LoadPhaseTests {
    @Test func offlineIsNamedEvenInsideAnotherError() {
        #expect(LoadFailure(URLError(.notConnectedToInternet)) == .offline)
        let wrapped = NSError(domain: "MusicKit", code: 1, userInfo: [NSUnderlyingErrorKey: URLError(.networkConnectionLost)])
        #expect(LoadFailure(wrapped) == .offline)
    }

    @Test func timeoutIsNotCalledOffline() {
        #expect(LoadFailure(URLError(.timedOut)) == .timedOut)
    }

    /// 英語や番号だけの説明は見せず、アプリが用意した説明だけを見せる
    @Test func onlyExplanationsWrittenForPeopleAreShown() {
        struct Explained: LocalizedError { var errorDescription: String? { "Spotifyにつなぎ直してください" } }
        #expect(LoadFailure(Explained()).message == "Spotifyにつなぎ直してください")
        #expect(LoadFailure(NSError(domain: "X", code: 42)) == .other(nil))
    }

    /// 画面を離れて止めた読み込みは、失敗ではない。戻ってきたらまた読み込む
    @Test func leavingThePageIsNotAFailure() {
        var phase = LoadPhase.loading
        phase.fail(CancellationError())
        #expect(phase == .loading)
        phase.fail(URLError(.cancelled))
        #expect(phase == .loading)
        phase.fail(URLError(.timedOut))
        #expect(phase == .failed(.timedOut))
    }
}

/// 短い知らせを、いちばん手前の画面にだけ出す
@MainActor
struct ToastHostsTests {
    @Test func onlyTheFrontScreenShowsTheMessage() {
        let hosts = ToastHosts()
        let root = UUID(), sheet = UUID()
        hosts.appear(root)
        #expect(hosts.isFront(root))
        hosts.appear(sheet)
        #expect(hosts.isFront(sheet) && !hosts.isFront(root))
        hosts.disappear(sheet)
        #expect(hosts.isFront(root))
    }

    /// 全画面の覆いを閉じるとき、下の画面が先に戻ってきても、最後は下の画面に出る
    @Test func messageReturnsToTheScreenBelowInEitherOrder() {
        let hosts = ToastHosts()
        let root = UUID(), cover = UUID()
        hosts.appear(root)
        hosts.appear(cover)
        hosts.appear(root)
        hosts.disappear(cover)
        #expect(hosts.isFront(root))
    }
}
