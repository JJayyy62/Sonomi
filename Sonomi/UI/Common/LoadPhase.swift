import SwiftUI

/// ページの中身の読み込みの進み具合
enum LoadPhase: Equatable {
    case loading, loaded, failed(LoadFailure)

    /// 失敗を記録する。画面を離れて止めただけなら変えず、戻ってきたときに読み込み直せるようにする
    mutating func fail(_ error: Error) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        self = .failed(LoadFailure(error))
    }
}

/// 読み込めなかった理由
enum LoadFailure: Equatable {
    case offline, timedOut
    /// アプリが用意した説明（なければ nil）
    case other(String?)

    init(_ error: Error) {
        if let code = Self.urlErrorCode(error) {
            switch code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .cannotFindHost, .dnsLookupFailed:
                self = .offline
            case .timedOut:
                self = .timedOut
            default:
                self = .other(nil)
            }
        } else {
            self = .other((error as? LocalizedError)?.errorDescription)
        }
    }

    var message: String {
        switch self {
        case .offline: "インターネットにつながっていません。接続を確かめてください。"
        case .timedOut: "返事に時間がかかりすぎました。"
        case .other(let explanation): explanation ?? "少し待ってから、もう一度試してください。"
        }
    }

    /// 通信の失敗は、MusicKit などの別のエラーに包まれて届くことがある
    private static func urlErrorCode(_ error: Error) -> URLError.Code? {
        var current: NSError? = error as NSError
        while let error = current {
            if error.domain == NSURLErrorDomain { return URLError.Code(rawValue: error.code) }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }
}

/// 読み込めなかったことと、やり直すボタン
struct LoadFailedView: View {
    let title: String
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button(action: retry) {
                Text("もう一度試す").foregroundStyle(.white)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
        }
    }
}

/// 見出しの下に出す、曲の一覧の読み込み中・失敗・空の表示。見出しと再生ボタンは残したままにする
struct TrackListStatus: View {
    let phase: LoadPhase
    let isEmpty: Bool
    let retry: () -> Void

    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView().padding(.vertical, 32)
            case .failed(let failure):
                LoadFailedView(title: "曲の一覧を読み込めませんでした", message: failure.message, retry: retry)
            case .loaded:
                if isEmpty { Text("曲がありません").foregroundStyle(Theme.textSecondary).padding(.vertical, 32) }
            }
        }
        .frame(maxWidth: .infinity)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
}

/// アルバムやプレイリストの一覧の最後に出す、曲数と合計時間。
/// `.plain` の List の footer にすると、システムの黒い背景が敷かれてページの色が途切れるので、ふつうの行として置く
struct TrackListSummary: View {
    let count: Int
    let duration: TimeInterval

    var body: some View {
        Text("\(count)曲、\(TimeFormat.display(duration))")
            .font(.footnote)
            .foregroundStyle(Theme.textSecondary)
            .listRowInsets(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}
