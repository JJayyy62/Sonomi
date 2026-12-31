import SwiftUI

/// ルーム名のボタンを押している間の状態。短く押すとスピーカーの画面を開き、長押しで次のルームに切り替える
struct RoomHold: Equatable {
    private enum Phase { case idle, holding, switched }
    private var phase = Phase.idle

    var isHolding: Bool { phase == .holding }

    mutating func press() { phase = .holding }

    /// 押し続ける時間が過ぎた。切り替えてよければ true（もう指を離していたら false）
    @discardableResult
    mutating func finish() -> Bool {
        guard phase == .holding else { return false }
        phase = .switched
        return true
    }

    /// 切り替えた後は、次に押すまで覚えておく（指を離したときにスピーカーの画面を開かないため）
    mutating func release() { if phase == .holding { phase = .idle } }

    func shouldOpenList() -> Bool { phase != .switched }
}

/// 再生画面のルーム名。押すとスピーカーの画面を開き、長押しすると次のルームに切り替える。
/// ロック画面の曲名と同じく、押している間は文字が暗くなる。切り替わると、押したままでも元の明るさに戻る
struct RoomButton: View {
    /// 切り替わるまで押し続ける時間（秒）
    private static let holdDuration = 0.5
    /// 押している間の濃さと、元に戻る時間（秒）。ロック画面の録画（2027-01-01）から測った
    private static let pressedOpacity = 0.2
    private static let fadeDuration = 0.2

    @Environment(SonosStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let openList: () -> Void
    @State private var hold = RoomHold()
    @State private var holdTask: Task<Void, Never>?
    @State private var switchCount = 0

    private var canSwitch: Bool { store.nextGroup != nil }

    var body: some View {
        Button {
            if hold.shouldOpenList() { openList() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: store.isUnreachable ? "exclamationmark.triangle.fill"
                      : (store.selectedGroup?.members.count ?? 1) > 1 ? "hifispeaker.2.fill" : "hifispeaker.fill")
                Text(store.isUnreachable ? "応答しません" : store.selectedGroup?.name ?? "スピーカー")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    // 切り替わったときは、下から新しい名前が入ってくる
                    .id(store.selectedGroup?.id)
                    .transition(reduceMotion ? .opacity : .push(from: .bottom))
            }
            .foregroundStyle(Theme.playerSecondary)
            // 触れた瞬間に暗くし、戻すときだけなめらかにする
            .opacity(hold.isHolding ? Self.pressedOpacity : 1)
            .animation(hold.isHolding ? nil : .easeInOut(duration: Self.fadeDuration), value: hold.isHolding)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            // 名前が入れ替わるときに、上下のボタンに重ならないようにする
            .clipped()
            .contentShape(Rectangle())
            .contentShape(.hoverEffect, Capsule())
            .hoverEffect()
        }
        .buttonStyle(PressReportingStyle(onChange: pressChanged))
        .sensoryFeedback(.success, trigger: switchCount)
        .onDisappear { pressChanged(false) }
        .accessibilityLabel("スピーカー: \(store.selectedGroup?.name ?? "未接続")")
        .accessibilityValue(store.isUnreachable ? "応答しません" : "")
        .accessibilityHint("スピーカーとグループを選びます")
        .accessibilityActions {
            if canSwitch { Button("次のルームに切り替える") { switchRoom() } }
        }
    }

    private func pressChanged(_ pressed: Bool) {
        holdTask?.cancel()
        guard pressed else { return hold.release() }
        hold.press()
        // 切り替え先が無いときは、長く押しても、離せばスピーカーの画面が開く
        guard canSwitch else { return }
        holdTask = Task {
            try? await Task.sleep(for: .seconds(Self.holdDuration))
            guard !Task.isCancelled, canSwitch, hold.finish() else { return }
            switchRoom()
        }
    }

    private func switchRoom() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            if store.selectNextGroup() != nil { switchCount += 1 }
        }
    }
}

/// 指が触れている間かどうかを知らせるだけの、見た目を変えないボタン
private struct PressReportingStyle: ButtonStyle {
    let onChange: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in onChange(pressed) }
    }
}
