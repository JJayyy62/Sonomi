import Foundation
import Testing
@testable import Sonomi

/// 「次に再生」「最後に追加」が成功したときだけ、感触を返す合図（`queueAdditions`）が出ること
/// 同じ `SonosStore.shared` の数を見比べるので、1 つずつ順に動かす
@Suite(.serialized) @MainActor
struct QueueAdditionTests {
    private let store = SonosStore.shared
    private let candidates = [(uri: "a", metadata: ""), (uri: "b", metadata: "")]

    @Test(arguments: [EnqueueMode.next, .end])
    func signalsOnceWhenAdded(mode: EnqueueMode) async throws {
        let before = store.queueAdditions
        var tried: [String] = []
        try await store.addToQueue(candidates, mode: mode) { uri, _ in
            tried.append(uri)
            if uri == "a" { throw URLError(.badServerResponse) }
        }
        #expect(tried == ["a", "b"])
        #expect(store.queueAdditions == before + 1)
    }

    @Test func staysSilentWhenRefused() async {
        let before = store.queueAdditions
        await #expect(throws: URLError.self) {
            try await store.addToQueue(candidates, mode: .next) { _, _ in throw URLError(.badServerResponse) }
        }
        #expect(store.queueAdditions == before)
    }
}
