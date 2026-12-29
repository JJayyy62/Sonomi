import AppIntents
import SwiftUI
import WidgetKit

// コントロールセンター・ロック画面・アクションボタンに置けるボタン。
// `LiveActivityIntent` なのでアプリの中で実行され、Sonomi で選んでいるルームに届く。
// 拡張からは Sonos の状態を知れないので、オン・オフの表示はせず、押すだけのボタンにする

struct PlayPauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.aria.sonos.control.playPause") {
            ControlWidgetButton(action: TogglePlaybackIntent()) {
                Label("再生／一時停止", systemImage: "playpause.fill")
            }
        }
        .displayName("再生／一時停止")
        .description("Sonomiで選んでいるルームを再生または一時停止します。")
    }
}

struct NextTrackControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.aria.sonos.control.next") {
            ControlWidgetButton(action: NextTrackIntent()) {
                Label("次の曲", systemImage: "forward.fill")
            }
        }
        .displayName("次の曲")
        .description("Sonomiで選んでいるルームの次の曲へ進みます。")
    }
}
