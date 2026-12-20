import SwiftUI
import Testing
@testable import Sonomi

/// カラオケの行は、単語ごとの歌う時間（KaraokeWord）を付けたまま 1 つの Text にしないと、塗りが進まない
@MainActor
struct KaraokeTextTests {
    /// 描くときに届いた KaraokeWord の index を集める
    private final class Recorder: @unchecked Sendable {
        var indices: [Int] = []
    }

    private struct RecordingRenderer: TextRenderer {
        let recorder: Recorder

        func draw(layout: Text.Layout, in context: inout GraphicsContext) {
            // 描き直されることがあるので、最後に描いた分だけを残す
            recorder.indices = []
            for line in layout {
                for run in line {
                    if let word = run[KaraokeWord.self] { recorder.indices.append(word.index) }
                    context.draw(run)
                }
            }
        }
    }

    private let words = [
        LyricWord(start: 0, end: 0.4, text: "夜を"),
        LyricWord(start: 0.4, end: 0.8, text: "駆けて"),
        LyricWord(start: 0.8, end: 1.2, text: " away"),
    ]

    private func recordedIndices(_ text: Text) -> [Int] {
        let recorder = Recorder()
        let renderer = ImageRenderer(content: text.textRenderer(RecordingRenderer(recorder: recorder)).frame(width: 400))
        _ = renderer.uiImage
        // 同じ単語が折り返しなどで複数の断片になることがあるので、並びだけを見る
        return recorder.indices.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }

    @Test func keepsEveryWordsTiming() {
        #expect(recordedIndices(karaokeText(words)) == [0, 1, 2])
    }

    @Test func emptyLineMakesEmptyText() {
        #expect(recordedIndices(karaokeText([])) == [])
    }
}
