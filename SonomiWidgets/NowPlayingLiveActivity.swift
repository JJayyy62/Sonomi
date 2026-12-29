import ActivityKit
import AppIntents
import SwiftUI
import UIKit
import WidgetKit

@main
struct SonomiWidgetsBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingLiveActivity()
        PlayPauseControl()
        NextTrackControl()
    }
}

/// ロック画面とダイナミックアイランドに出す「再生中」の表示。
/// iOS 純正の再生コントロール（ロック画面・ダイナミックアイランドの「再生中」）に見た目を合わせている：
/// 白い文字とボタン、Liquid Glass の背景、右上の波形、時間を左右に置いた太めのバー
struct NowPlayingLiveActivity: Widget {
    /// 広げた表示で、左右の領域を真ん中の領域（カメラの下から始まる）と同じ高さに下げる量
    private static let titleRowTop: CGFloat = 13
    /// 広げた表示のアートワークの大きさ
    private static let islandArtwork: CGFloat = 52
    /// 表示が古くなった（アプリが裏で止まっていて、曲が変わったかもしれない）ときの曲名の濃さ
    /// 波形と、ダイナミックアイランドの縁の色。アプリの基本色のラベンダー（#B4A7F5。アプリの `Theme` と同じ）で統一する
    fileprivate static let lavender = Color(red: 0.706, green: 0.655, blue: 0.961)
    fileprivate static let staleOpacity = 0.45

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NowPlayingAttributes.self) { context in
            LockScreenNowPlaying(state: context.state, isStale: context.isStale)
                .widgetURL(NowPlayingLink.url)
                // 背景は塗らず、システムの Liquid Glass（壁紙が透けるガラス）をそのまま見せる（純正と同じ）
                .activityBackgroundTint(.clear)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                // 上の段：アートワーク・曲名・波形。真ん中の領域はカメラの下から始まるので、
                // 左右も同じ高さの枠に入れ、3 つの縦の中心をそろえる
                DynamicIslandExpandedRegion(.leading) {
                    RefreshArtworkButton(state: state, isStale: context.isStale, cornerRadius: 12, iconSize: 20)
                        .frame(width: Self.islandArtwork, height: Self.islandArtwork)
                        .padding(.leading, 6)
                        .padding(.top, Self.titleRowTop)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    PlayingIndicator(isPlaying: state.isPlaying, color: Self.lavender, size: 22)
                        .frame(height: Self.islandArtwork)
                        .padding(.trailing, 8)
                        .padding(.top, Self.titleRowTop)
                }
                DynamicIslandExpandedRegion(.center) {
                    TrackTitles(state: state, size: 15)
                        .opacity(context.isStale ? Self.staleOpacity : 1)
                        .frame(maxWidth: .infinity, minHeight: Self.islandArtwork, alignment: .leading)
                        .padding(.leading, 4)
                        // 真ん中の領域はカメラから少し離れて始まるので、カメラにかからない範囲で上に詰める
                        .padding(.top, -8)
                }
                // 下の段：バーと時間、ボタン。島の下の丸みにかからないよう、下に余白をとる
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 4) {
                        PlaybackProgress(state: state, style: .island)
                        TransportButtons(isPlaying: state.isPlaying, style: .island)
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                }
            } compactLeading: {
                ActivityArtwork(state: state, cornerRadius: 6, small: true)
                    .frame(width: 24, height: 24)
            } compactTrailing: {
                PlayingIndicator(isPlaying: state.isPlaying, color: Self.lavender, size: 15)
                    // 左のジャケット画像と同じ幅以上にする（狭いと Mac のメニューバーで省かれるため）
                    .frame(minWidth: 24, alignment: .trailing)
            } minimal: {
                ActivityArtwork(state: state, cornerRadius: 6, small: true)
                    .frame(width: 24, height: 24)
            }
            .keylineTint(Self.lavender)
            // タップしてアプリを開いたら、再生画面を出す
            .widgetURL(NowPlayingLink.url)
        }
    }
}

/// ロック画面の表示。純正のロック画面の再生コントロールと同じ並び：
/// 上の段にアートワーク・曲名とアーティスト名・右上に操作しているルーム、その下に「経過時間・バー・残り時間」、
/// いちばん下に 5 つの枠のボタン（純正の星と AirPlay の位置に、音量を下げる・上げるボタン）
/// （ロック画面のライブアクティビティは高さが 160pt までなので、余白はその中に収まるように決めている）
private struct LockScreenNowPlaying: View {
    let state: NowPlayingAttributes.ContentState
    /// 表示が古くなった（曲名とアートワークを薄くする）
    let isStale: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                RefreshArtworkButton(state: state, isStale: isStale, cornerRadius: 9, iconSize: 20)
                    .frame(width: 54, height: 54)
                TrackTitles(state: state, size: 17)
                    .opacity(isStale ? NowPlayingLiveActivity.staleOpacity : 1)
                Spacer(minLength: 8)
                RoomButton(name: state.roomName, canSwitch: (state.roomCount ?? 0) > 1)
            }
            PlaybackProgress(state: state, style: .lockScreen)
                .padding(.top, 12)
            TransportButtons(isPlaying: state.isPlaying, style: .lockScreen)
                .padding(.top, 10)
        }
        .padding(.horizontal, 14)
        .padding(.top, 13)
        .padding(.bottom, 10)
        .foregroundStyle(.white)
    }
}

/// 曲名（太字）とアーティスト名の 2 行。純正と同じく、取得元のラベルは出さない
private struct TrackTitles: View {
    let state: NowPlayingAttributes.ContentState
    let size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            // E マークは曲名の後ろに付ける。曲名が長いときは曲名の方を省略して、マークは残す
            HStack(spacing: 5) {
                Text(state.title.isEmpty ? "再生停止中" : state.title)
                    .font(.system(size: size, weight: .semibold))
                    .lineLimit(1)
                if state.isExplicit == true {
                    Image(systemName: "e.square.fill")
                        .font(.system(size: size * 0.8))
                        .foregroundStyle(.white.opacity(0.55))
                        .fixedSize()
                        .accessibilityLabel("Explicit")
                }
            }
            if !state.artist.isEmpty {
                Text(state.artist)
                    .font(.system(size: size))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
        }
    }
}

/// 進み具合のバーと時間。再生中は端末が時計どおりに進める（アプリが毎秒書き換えなくてよい）。
/// 純正と同じく、経過時間・バー・残り時間を 1 行に並べる
private struct PlaybackProgress: View {
    enum Style {
        case lockScreen, island

        var fontSize: CGFloat { self == .lockScreen ? 13 : 11 }
        var barHeight: CGFloat { self == .lockScreen ? 7 : 6 }
        /// 純正のロック画面のバーは、白ではなく明るい灰色
        var barFill: Color { .white.opacity(self == .lockScreen ? 0.6 : 0.9) }
        var timeWidth: CGFloat { self == .lockScreen ? 46 : 42 }
    }

    let state: NowPlayingAttributes.ContentState
    let style: Style

    var body: some View {
        HStack(spacing: 8) {
            elapsed.frame(width: style.timeWidth, alignment: .leading)
            bar
            remaining.frame(width: style.timeWidth, alignment: .trailing)
        }
        .font(.system(size: style.fontSize, weight: .medium).monospacedDigit())
        .foregroundStyle(.white.opacity(0.55))
    }

    @ViewBuilder private var bar: some View {
        if let interval = state.playbackInterval {
            Group {
                if state.isPlaying {
                    ProgressView(timerInterval: interval, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                } else {
                    ProgressView(value: min(state.position, state.duration), total: state.duration)
                }
            }
            .progressViewStyle(.linear)
            .labelsHidden()
            .tint(style.barFill)
            .scaleEffect(x: 1, y: style.barHeight / 4, anchor: .center)
            // 時計どおりに進むバーは、止まったバーより余白を多く取るので、高さを決めて再生中と停止中でそろえる
            .frame(height: style.barHeight)
            .clipShape(Capsule())
        } else {
            // ラジオなど長さのない曲：バーの場所だけ空けておく
            Spacer(minLength: 0).frame(height: style.barHeight)
        }
    }

    @ViewBuilder private var elapsed: some View {
        if let interval = state.playbackInterval {
            if state.isPlaying {
                Text(timerInterval: interval, countsDown: false)
            } else {
                Text(Self.format(state.position))
            }
        } else {
            Text(state.isPlaying ? "LIVE" : "")
        }
    }

    @ViewBuilder private var remaining: some View {
        if let interval = state.playbackInterval {
            // 時計どおりに進む Text は、表示する文字より広い幅を取って左に寄る。
            // 「-」と 1 つの Text にまとめて右揃えにし、停止中と同じ位置に出す
            if state.isPlaying {
                Text("-\(Text(timerInterval: interval, countsDown: true))")
                    .multilineTextAlignment(.trailing)
            } else {
                Text("-\(Self.format(max(0, state.duration - state.position)))")
            }
        }
    }

    private static func format(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }
}

/// 音量を下げる・前の曲・再生／一時停止・次の曲・音量を上げる。純正と同じく白く大きく並べる。
/// 純正と同じ 5 つの枠に置き、両端（純正の星と AirPlay の位置）に、少し控えめな色で音量のボタンを置く
private struct TransportButtons: View {
    enum Style {
        case lockScreen, island

        var skipSize: CGFloat { self == .lockScreen ? 30 : 22 }
        var playSize: CGFloat { self == .lockScreen ? 38 : 29 }
        var volumeSize: CGFloat { self == .lockScreen ? 19 : 16 }
        var height: CGFloat { self == .lockScreen ? 46 : 40 }
    }

    let isPlaying: Bool
    let style: Style

    var body: some View {
        HStack(spacing: 0) {
            volume(down: true).frame(maxWidth: .infinity)
            previous.frame(maxWidth: .infinity)
            playPause.frame(maxWidth: .infinity)
            next.frame(maxWidth: .infinity)
            volume(down: false).frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    @ViewBuilder private func volume(down: Bool) -> some View {
        let label = Image(systemName: down ? "speaker.wave.1.fill" : "speaker.wave.3.fill")
            .font(.system(size: style.volumeSize, weight: .medium))
            .foregroundStyle(.white.opacity(0.7))
            .frame(width: 52, height: style.height)
            .contentShape(Rectangle())
        if down {
            Button(intent: VolumeDownIntent()) { label }
                .accessibilityLabel("音量を下げる")
        } else {
            Button(intent: VolumeUpIntent()) { label }
                .accessibilityLabel("音量を上げる")
        }
    }

    private var previous: some View {
        Button(intent: PreviousTrackIntent()) {
            Image(systemName: "backward.fill").font(.system(size: style.skipSize))
                .frame(width: 64, height: style.height)
        }
    }

    private var playPause: some View {
        Toggle(isOn: isPlaying, intent: TogglePlaybackIntent()) {
            Text(isPlaying ? "一時停止" : "再生")
        }
        .toggleStyle(PlayPauseToggleStyle(size: style.playSize, height: style.height))
    }

    private var next: some View {
        Button(intent: NextTrackIntent()) {
            Image(systemName: "forward.fill").font(.system(size: style.skipSize))
                .frame(width: 64, height: style.height)
        }
    }
}

/// 操作しているルーム。右上（純正の波形の位置）に、スピーカーのアイコンとルーム名を出す。
/// ルームが 2 つ以上あれば、押すたびに次のルームに切り替わる
private struct RoomButton: View {
    let name: String
    let canSwitch: Bool

    var body: some View {
        if canSwitch {
            Button(intent: NextRoomIntent()) { label }
                .buttonStyle(.plain)
                .accessibilityLabel("ルームを切り替える。いまは\(name)")
        } else {
            label
        }
    }

    private var label: some View {
        VStack(spacing: 3) {
            Image(systemName: "hifispeaker.fill")
                .font(.system(size: 18, weight: .medium))
            Text(name)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(.white.opacity(canSwitch ? 0.8 : 0.55))
        .frame(maxWidth: 76, minHeight: 54)
        .contentShape(Rectangle())
    }
}

/// 再生／一時停止のボタンの絵。押した瞬間に端末が `isOn` を切り替えるので、絵もすぐ変わる
private struct PlayPauseToggleStyle: ToggleStyle {
    let size: CGFloat
    let height: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            Image(systemName: configuration.isOn ? "pause.fill" : "play.fill")
                .font(.system(size: size))
                .frame(width: 64, height: height)
                .contentTransition(.symbolEffect(.replace))
        }
        .accessibilityLabel(configuration.isOn ? "一時停止" : "再生")
    }
}

/// 純正のダイナミックアイランドの波形。再生中は波の形でアートワークの色、一時停止中は点の並びで薄く
private struct PlayingIndicator: View {
    let isPlaying: Bool
    let color: Color
    let size: CGFloat

    /// 再生中の棒の高さ（`size` に対する割合）。Live Activity では動かせないので、波の形で止めておく
    private static let playingLevels: [CGFloat] = [0.32, 0.68, 1.0, 0.52, 0.82, 0.38]

    var body: some View {
        // 棒の絵を、文字の中に差し込んで出す。Mac のメニューバー（iPhone のライブアクティビティを映す所）は、
        // 右側が図形や画像だけで幅も狭いと空とみなして出さない（文字を並べたときは出た）ため
        // 再生中と一時停止中を別の部品にする。
        // Mac のメニューバーは中身が同じ形だと描き直さないことがあり、止めても再生中の波形が残ったため
        if isPlaying {
            waveform.id("playing")
        } else {
            waveform.id("paused")
        }
    }

    private var waveform: some View {
        Text(Image(uiImage: Self.render(isPlaying: isPlaying, size: size)).renderingMode(.template))
            // 文字の行には下に余白（g や y の下の部分）があり、絵が上にずれるので、文字をごく小さくして余白をなくす
            .font(.system(size: 1))
            .foregroundStyle(color.opacity(isPlaying ? 1 : 0.5))
            .accessibilityLabel(isPlaying ? "再生中" : "一時停止中")
    }

    /// 棒を並べた絵。一時停止中は、純正と同じく棒を点まで縮めて、止まっているように見せる
    private static func render(isPlaying: Bool, size: CGFloat) -> UIImage {
        let barWidth = size * 0.12
        let spacing = size * 0.08
        let count = CGFloat(playingLevels.count)
        let canvas = CGSize(width: barWidth * count + spacing * (count - 1), height: size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let image = UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
            UIColor.white.setFill()
            for (index, level) in playingLevels.enumerated() {
                let height = isPlaying ? size * level : barWidth
                let rect = CGRect(x: CGFloat(index) * (barWidth + spacing), y: (size - height) / 2,
                                  width: barWidth, height: height)
                UIBezierPath(roundedRect: rect, cornerRadius: barWidth / 2).fill()
            }
        }
        return image.withRenderingMode(.alwaysTemplate)
    }
}

/// ジャケット画像。押すと、アプリを開かずに今の曲を読み直して表示を新しくする
/// （アプリは裏では動いていないので、閉じている間に曲が変わると表示が古いまま残るため）。
/// - 表示が古くなったら：ジャケット画像を暗くして、真ん中に更新の印を出す（押せば新しくなると分かるように）
/// - 押したあと：読み直し終わるまで、ジャケット画像を暗くして、くるくる回る印（の止まった絵）を出す
private struct RefreshArtworkButton: View {
    let state: NowPlayingAttributes.ContentState
    let isStale: Bool
    let cornerRadius: CGFloat
    let iconSize: CGFloat

    var body: some View {
        // Toggle にすると、押した瞬間に端末が「更新中」の絵に切り替える（アプリに届くまで待たない）。
        // 読み直し終わると、アプリが isRefreshing を外した内容を送るので、元の絵に戻る
        Toggle(isOn: state.isRefreshing == true, intent: RefreshNowPlayingIntent()) {
            Text("表示を新しくする")
        }
        .toggleStyle(RefreshArtworkStyle(state: state, isStale: isStale,
                                         cornerRadius: cornerRadius, iconSize: iconSize))
    }
}

private struct RefreshArtworkStyle: ToggleStyle {
    let state: NowPlayingAttributes.ContentState
    let isStale: Bool
    let cornerRadius: CGFloat
    let iconSize: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn = true
        } label: {
            ActivityArtwork(state: state, cornerRadius: cornerRadius)
                .overlay {
                    if configuration.isOn || isStale {
                        ZStack {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(.black.opacity(0.55))
                            if configuration.isOn {
                                // 更新中：読み込み中のくるくるの絵（Live Activity では ProgressView が描かれず、
                                // 回すこともできないので、止まった絵の記号を使う）
                                Image(systemName: "progress.indicator")
                                    .font(.system(size: iconSize, weight: .semibold))
                                    .foregroundStyle(.white)
                            } else {
                                // 古い表示：押せば新しくなる印
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: iconSize, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(configuration.isOn ? "更新中" : "表示を新しくする")
    }
}

/// アプリが渡したアートワーク。なければ音符の入った灰色の四角（純正と同じ）
private struct ActivityArtwork: View {
    let state: NowPlayingAttributes.ContentState
    let cornerRadius: CGFloat
    /// 小さい表示（ダイナミックアイランドの左端、Mac のメニューバー）。
    /// Mac のメニューバーでは共有フォルダの画像が読めず空になるので、表示する内容に入っている小さな画像を使う
    /// （この大きさなら小さな画像でも粗さは目立たない）
    var small = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Color(white: 0.28)
                    Image(systemName: "music.note")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// 共有フォルダのきれいな画像。なければ、表示する内容に入っている小さな画像
    private var image: UIImage? {
        if !small, let name = state.artworkFile, let url = SharedArtwork.url(for: name),
           let image = UIImage(contentsOfFile: url.path) {
            return image
        }
        return state.artwork.flatMap(UIImage.init(data:))
    }
}
