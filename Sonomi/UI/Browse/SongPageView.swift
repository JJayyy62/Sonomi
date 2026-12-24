import SwiftUI

/// 曲のアルバム・アーティスト、アルバムのアーティストのページ。先に画面を開き、どのアルバム・アーティストかを調べてから中身を出す
struct SongPageView: View {
    private enum Page {
        case album(CatalogCollection)
        case artist(CatalogArtist)
    }

    /// `.album(of:)`・`.albumMatching`・`.artist(of:)`・`.albumArtist` のどれか
    let route: AppRoute
    @State private var page: Page?
    @State private var failed = false
    /// 「もう一度試す」を押すたびに増える
    @State private var attempt = 0

    var body: some View {
        Group {
            switch page {
            case .album(let album): CatalogCollectionView(collection: album)
            case .artist(let artist): CatalogArtistView(artist: artist)
            case nil: placeholder
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) { await load() }
    }

    private var placeholder: some View {
        ZStack {
            if failed {
                ContentUnavailableView {
                    Label(failureTitle, systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("もう一度試す") { attempt += 1 }
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .inkBackground()
    }

    private var failureTitle: String {
        switch route {
        case .album, .albumMatching: return "アルバムを開けませんでした"
        default: return "アーティストを開けませんでした"
        }
    }

    private func load() async {
        // 上に積んだ画面から戻ったときにも呼ばれるので、調べ終わっていれば何もしない
        guard page == nil else { return }
        failed = false
        do {
            switch route {
            case .album(let song): page = .album(try await song.service.adapter.album(ofSong: song.id))
            case .albumMatching(let track): page = .album(try await AppleMusicAdapter().album(matching: track))
            case .artist(let song): page = .artist(try await song.service.adapter.artist(ofSong: song.id))
            case let .albumArtist(service, albumID):
                page = .artist(try await service.adapter.artist(ofAlbum: albumID))
            default: failed = true
            }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
