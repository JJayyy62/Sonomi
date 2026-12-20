import ActivityKit
import Foundation

/// ロック画面・ダイナミックアイランドの表示をタップしてアプリを開くときのリンク。アプリは再生画面を出す
enum NowPlayingLink {
    static let url = URL(string: "sonomi://now-playing")!
}

/// ロック画面・ダイナミックアイランドの「再生中」の表示（Live Activity）
struct NowPlayingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        /// Explicit（E マーク）の曲か。曲名の横にマークを出す
        var isExplicit: Bool?
        /// ジャケット画像を押して、今の曲を読み直している途中（ジャケット画像に「更新中」を出す）
        var isRefreshing: Bool?
        var artist: String
        /// 再生しているルーム（グループ）の名前
        var roomName: String
        /// ルーム（グループ）の数。2 つ以上あれば、ロック画面からルームを切り替えられる
        var roomCount: Int?
        var isPlaying: Bool
        /// `positionDate` の時点の再生位置（秒）。再生中はそこから時計どおりに進める
        var position: Double
        var positionDate: Date
        /// 曲の長さ（秒）。ラジオなど長さがないものは 0
        var duration: Double
        /// きれいな大きさのアートワークの、共有フォルダ（App Group）の中のファイル名。
        /// 表示する内容は全体で 4KB までで画像は入りきらないので、画像そのものは共有フォルダに置いて名前だけ渡す
        var artworkFile: String?
        /// 小さく縮めたアートワーク（JPEG。4KB に収めるので粗い）。
        /// ダイナミックアイランドの左端と Mac のメニューバーの小さい表示に使い、共有フォルダの画像が読めないときの代わりにもする
        var artwork: Data?

        /// 再生中のときの、曲の始まりと終わりの時刻（進み具合の表示を端末に任せるため）
        var playbackInterval: ClosedRange<Date>? {
            guard duration > 0 else { return nil }
            let start = positionDate.addingTimeInterval(-position)
            return start...start.addingTimeInterval(duration)
        }
    }
}
