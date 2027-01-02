import SwiftUI

/// 曲のアルバム・アーティスト、アルバムのアーティスト、共有リンクのページ。先に画面を開き、どのアルバム・アーティストかを調べてから中身を出す
struct SongPageView: View {
    private enum Page {
        case album(CatalogCollection)
        case artist(CatalogArtist)
    }

    /// `.album(of:)`・`.albumMatching`・`.artist(of:)`・`.albumArtist`・`.linked`・`.linkedArtist` のどれか
    let route: AppRoute
    @State private var page: Page?
    @State private var failure: LoadFailure?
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
            if let failure {
                LoadFailedView(title: failureTitle, message: failure.message) { attempt += 1 }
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
        case .linked(let content): return content.kind == .playlist ? "プレイリストを開けませんでした" : "アルバムを開けませんでした"
        default: return "アーティストを開けませんでした"
        }
    }

    private func load() async {
        // 上に積んだ画面から戻ったときにも呼ばれるので、調べ終わっていれば何もしない
        guard page == nil else { return }
        failure = nil
        do {
            switch route {
            case .album(let song): page = .album(try await song.service.adapter.album(ofSong: song.id))
            case .albumMatching(let track): page = .album(try await AppleMusicAdapter().album(matching: track))
            case .artist(let song): page = .artist(try await song.service.adapter.artist(ofSong: song.id))
            case let .albumArtist(service, albumID):
                page = .artist(try await service.adapter.artist(ofAlbum: albumID))
            case .linked(let content):
                let plain = CatalogCollection(service: content.service, kind: content.kind, serviceID: content.id,
                                              title: content.title, subtitle: "")
                if let found = await content.service.adapter.details(of: plain) {
                    page = .album(found.collection)
                } else {
                    // 調べられなかった理由（許可がない、など）は、曲を読んでみると分かる
                    _ = try await content.service.adapter.tracks(of: plain)
                    page = .album(plain)
                }
            case .linkedArtist(let id): page = .artist(try await AppleMusicCatalog.shared.artist(id))
            default: failure = .other(nil)
            }
        } catch {
            if !Task.isCancelled { failure = LoadFailure(error) }
        }
    }
}
