import AVFoundation
import CoreHaptics
import UIKit

/// ロック画面・ダイナミックアイランドの音量ボタンを押したときの感触。
/// アプリの中の音量つまみと同じく、1 段変わるたびに軽く、端（0・100）でそれ以上変わらないときは硬く返す。
///
/// ボタンの操作はアプリが裏にいる間に届くことが多いが、UIKit の感触は前に出ているアプリでしか鳴らない。
/// 裏では Core Haptics で鳴らしてみる（iOS が裏のアプリの感触を許さないときは鳴らない）
@MainActor
final class VolumeHaptics {
    private let tick = UISelectionFeedbackGenerator()
    private let limit = UIImpactFeedbackGenerator(style: .rigid)
    private var engine: CHHapticEngine?

    /// - Parameter atLimit: 端に着いていて、音量が変わらなかった
    func play(atLimit: Bool, inForeground: Bool) {
        if inForeground {
            if atLimit {
                limit.impactOccurred()
            } else {
                tick.selectionChanged()
            }
            return
        }
        playInBackground(atLimit: atLimit)
    }

    private func playInBackground(atLimit: Bool) {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let engine = try self.engine ?? makeEngine()
            self.engine = engine
            try engine.start()
            let event = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: atLimit ? 1.0 : 0.55),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: atLimit ? 0.9 : 0.45),
                ],
                relativeTime: 0)
            let player = try engine.makePlayer(with: CHHapticPattern(events: [event], parameters: []))
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            engine = nil
        }
    }

    private func makeEngine() throws -> CHHapticEngine {
        let engine = try CHHapticEngine(audioSession: AVAudioSession.sharedInstance())
        engine.playsHapticsOnly = true
        // 鳴らし終わったら止め、次に押したときにまた動かす
        engine.isAutoShutdownEnabled = true
        engine.stoppedHandler = { [weak self] _ in
            Task { @MainActor in self?.engine = nil }
        }
        engine.resetHandler = { [weak self] in
            Task { @MainActor in self?.engine = nil }
        }
        return engine
    }
}
