import SwiftUI
import Testing
@testable import Sonomi

/// VoiceOver での再生位置・音量・キューの操作
struct PlayerAccessibilityTests {
    @Test func timeIsSpokenInWords() {
        #expect(PlayerAccessibility.spokenTime(0) == "0秒")
        #expect(PlayerAccessibility.spokenTime(59.9) == "59秒")
        #expect(PlayerAccessibility.spokenTime(208) == "3分28秒")
        #expect(PlayerAccessibility.spokenTime(3_605) == "1時間0分5秒")
        #expect(PlayerAccessibility.spokenTime(-4) == "0秒")
    }

    @Test func seekingStaysInsideTheSong() {
        #expect(PlayerAccessibility.seekTarget(from: 30, forward: true, duration: 208) == 40)
        #expect(PlayerAccessibility.seekTarget(from: 30, forward: false, duration: 208) == 20)
        #expect(PlayerAccessibility.seekTarget(from: 4, forward: false, duration: 208) == 0)
        #expect(PlayerAccessibility.seekTarget(from: 205, forward: true, duration: 208) == 208)
        #expect(PlayerAccessibility.seekTarget(from: 0, forward: true, duration: 0) == 0)
    }

    @Test func volumeStaysInRange() {
        #expect(PlayerAccessibility.volumeTarget(from: 12, up: true) == 17)
        #expect(PlayerAccessibility.volumeTarget(from: 98, up: true) == 100)
        #expect(PlayerAccessibility.volumeTarget(from: 3, up: false) == 0)
    }

    /// 移動先は `onMove` と同じ数え方（動かす前の並びでの、入れる位置）
    @Test func queueMovesByOneRow() throws {
        let songs = ["a", "b", "c"]
        func moved(_ index: Int, up: Bool) throws -> [String] {
            var result = songs
            let destination = try #require(PlayerAccessibility.queueMove(index: index, up: up, count: songs.count))
            result.move(fromOffsets: [index], toOffset: destination)
            return result
        }
        #expect(try moved(1, up: true) == ["b", "a", "c"])
        #expect(try moved(1, up: false) == ["a", "c", "b"])
        #expect(PlayerAccessibility.queueMove(index: 0, up: true, count: 3) == nil)
        #expect(PlayerAccessibility.queueMove(index: 2, up: false, count: 3) == nil)
    }

    @Test("明るいジャケットだけ、文字が読めるところまで背景を暗くする")
    func playerDimming() {
        func luminance(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        // 背景に使う色の明るさの上限（0.62）
        let bright = ArtworkPalette(colors: Array(repeating: Color(red: 0.62, green: 0.62, blue: 0.62), count: 9)).playerDimming
        let background = 0.62 * (1 - bright)
        let text = 0.8 + 0.2 * background
        #expect((luminance(text) + 0.05) / (luminance(background) + 0.05) >= 4.5)
        #expect(bright < 0.45)
        #expect(ArtworkPalette.fallback.playerDimming == 0.22)
    }

    @Test("サービスが決めた背景色は色合いを変えず、明るい色だけ白い文字が読める暗さにする")
    func pageColorFromTheService() throws {
        func rgb(_ hex: String?) throws -> [Double] {
            let color = try #require(ArtworkPalette.pageColor(hex: hex)).resolve(in: EnvironmentValues())
            return [color.red, color.green, color.blue].map { (Double($0) * 1000).rounded() / 1000 }
        }
        #expect(try rgb("331a00") == [0.2, 0.102, 0])
        #expect(try rgb("ff8000") == [0.32, 0.161, 0])
        #expect(ArtworkPalette.pageColor(hex: nil) == nil)
        #expect(ArtworkPalette.pageColor(hex: "12345") == nil)
        #expect(ArtworkPalette.pageColor(hex: "zzzzzz") == nil)
    }
}
