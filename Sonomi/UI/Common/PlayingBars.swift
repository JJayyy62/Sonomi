import SwiftUI

/// 再生中の印の、上下に動く細いバー（純正の「再生中」の波形に似せたもの）。
/// 音は Sonos で鳴っていて iPhone には音のデータが来ないので、実際の音には合わせられない。
/// 代わりに、速さの違う波を重ねて不規則に見える動きにしている。止まっているときは低くそろえる。
/// 色は `foregroundStyle` に従う
struct PlayingBars: View {
    /// 動かすか（再生中か）
    var isAnimating: Bool
    /// バーのいちばん高いときの高さ
    var height: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let barCount = 4
    /// バーごとの 2 つの波の速さ（ラジアン毎秒）とずれ。バーごとに変えて、そろって動かないようにする
    private static let waves: [(fast: Double, slow: Double, phase: Double)] = [
        (11.3, 4.1, 0.0), (9.1, 5.3, 1.7), (12.7, 3.7, 3.1), (8.3, 4.9, 4.6),
    ]

    var body: some View {
        let moving = isAnimating && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: height * 0.14) {
                ForEach(0..<Self.barCount, id: \.self) { index in
                    Capsule()
                        .frame(width: height * 0.16, height: height * level(index, at: time, moving: moving))
                }
            }
            .frame(height: height)
        }
        .accessibilityHidden(true)
    }

    /// バーの高さ（いちばん高いときを 1 とする割合）
    private func level(_ index: Int, at time: Double, moving: Bool) -> CGFloat {
        guard moving else {
            // 止まっているとき：再生中のまま動きを止めた（視差効果を減らす）なら中くらい、一時停止中なら低く
            return isAnimating ? [0.55, 0.85, 0.65, 0.4][index] : 0.28
        }
        let wave = Self.waves[index]
        let value = 0.55 + 0.28 * sin(time * wave.fast + wave.phase) + 0.2 * sin(time * wave.slow + wave.phase * 2)
        return CGFloat(min(max(value, 0.2), 1))
    }
}

#Preview {
    HStack(spacing: 24) {
        PlayingBars(isAnimating: true, height: 14)
        PlayingBars(isAnimating: true, height: 24)
        PlayingBars(isAnimating: false, height: 24)
    }
    .foregroundStyle(.white)
    .padding()
    .background(.black)
}
