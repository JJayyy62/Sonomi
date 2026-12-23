import AudioToolbox
import UIKit

/// ロック画面・ダイナミックアイランドの音量ボタンを押したときの感触。
/// アプリの中の音量つまみと同じく、1 段変わるたびに軽く、端（0・100）でそれ以上変わらないときは強く返す。
///
/// ボタンの操作はアプリが裏にいる間に届くことが多いが、裏では UIKit の感触も Core Haptics も
/// エラーを出さずに鳴らない（iPhone 12 Pro で確認）。鳴ったのはシステムの感触だけなので、裏ではそれを使う
@MainActor
final class VolumeHaptics {
    /// システムの感触の番号。Apple が公開していないので、将来の iOS で鳴らなくなることがある
    private enum SystemHaptic {
        static let light: SystemSoundID = 1519
        static let strong: SystemSoundID = 1520
    }

    private let tick = UISelectionFeedbackGenerator()
    private let limit = UIImpactFeedbackGenerator(style: .rigid)

    /// - Parameter atLimit: 端に着いていて、音量が変わらなかった
    func play(atLimit: Bool, inForeground: Bool) {
        if !inForeground {
            AudioServicesPlaySystemSound(atLimit ? SystemHaptic.strong : SystemHaptic.light)
        } else if atLimit {
            limit.impactOccurred()
        } else {
            tick.selectionChanged()
        }
    }
}
