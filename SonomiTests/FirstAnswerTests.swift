import Foundation
import Testing
@testable import Sonomi

/// 覚えているスピーカーのうち、最初に応答した 1 台を選ぶ
struct FirstAnswerTests {
    private actor Asked {
        var hosts: [String] = []
        func add(_ host: String) { hosts.append(host) }
    }

    /// 応答しない古いアドレスが前にあっても、時間切れまで待たずに次へ進む
    @Test func silentHostsDoNotHoldUpTheOneThatAnswers() async {
        let started = Date()
        let answer = await firstAnswer(from: ["old1", "old2", "live"], stagger: .milliseconds(50)) { host -> String? in
            if host == "live" { return "ok" }
            try? await Task.sleep(for: .seconds(20))
            return nil
        }
        #expect(answer?.host == "live")
        #expect(answer?.value == "ok")
        #expect(Date().timeIntervalSince(started) < 5)
    }

    /// すぐ応答するなら、ほかのスピーカーには問い合わせない
    @Test func othersAreNotAskedWhenTheFirstAnswersQuickly() async {
        let asked = Asked()
        let answer = await firstAnswer(from: ["live", "other"], stagger: .seconds(3)) { host -> String? in
            await asked.add(host)
            return "ok"
        }
        #expect(answer?.host == "live")
        #expect(await asked.hosts == ["live"])
    }

    /// すぐ断られたときは、間を置かずに次へ進む
    @Test func aRefusalMovesOnImmediately() async {
        let started = Date()
        let answer = await firstAnswer(from: ["refused", "live"], stagger: .seconds(20)) { host -> String? in
            host == "live" ? "ok" : nil
        }
        #expect(answer?.host == "live")
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func noAnswerWhenEveryHostFails() async {
        let answer = await firstAnswer(from: ["a", "b"], stagger: .milliseconds(10)) { _ -> String? in nil }
        #expect(answer == nil)
        let empty = await firstAnswer(from: [], stagger: .milliseconds(10)) { _ -> String? in "ok" }
        #expect(empty == nil)
    }
}
