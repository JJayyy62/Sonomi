import MusicKit
import SwiftUI

/// タブの中に積むページ。
///
/// タブの中のリンクは必ず `NavigationLink(value: AppRoute…)` で書く。画面を直接渡すリンクは `NavigationPath` に
/// 記録されず、再生画面からページを積んだときに、その画面が「戻る」で飛ばされてしまう
enum AppRoute: Hashable {
    /// その曲が入っているアルバム／その曲のアーティスト（再生画面のアーティスト名から開く）
    case album(of: CatalogSong)
    case artist(of: CatalogSong)
    /// ID が分からない曲（自分のライブラリの曲）が入っているアルバム。曲名などからカタログで探す
    case albumMatching(CatalogTrack)
    /// そのアルバムのアーティスト（アルバムの画面のアーティスト名から開く）
    case albumArtist(service: StreamingService, albumID: String)
    case collection(CatalogCollection)
    case catalogArtist(CatalogArtist)
    case appleAlbum(Album)
    case applePlaylist(Playlist)
    case appleArtist(Artist)
    /// Sonos のフォルダ（お気に入り・Sonos プレイリスト・ミュージックライブラリ）
    case browse(title: String, id: String, container: DIDLItem? = nil)
    /// Apple Music の自分のライブラリ
    case libraryPlaylists
    case libraryAlbums
    /// まだつないでいない音楽サービスの案内
    case connectServices
    /// Sonos に登録したミュージックライブラリ（NAS・共有フォルダ）の入り口
    case musicLibrary
}

extension AppRoute {
    /// 一覧の曲が入っているアルバム。調べる手がかりがない曲と、ログインしないと調べられないサービス（Spotify）でログインしていない曲は nil
    static func album(ofTrack track: CatalogTrack, isConnected: Bool) -> AppRoute? {
        if !track.serviceID.isEmpty {
            guard !track.service.adapter.catalogNeedsConnection || isConnected else { return nil }
            return .album(of: CatalogSong(service: track.service, id: track.serviceID))
        }
        guard track.service == .appleMusic, !track.title.isEmpty, track.album?.isEmpty == false else { return nil }
        return .albumMatching(track)
    }

    /// アルバムのアーティストのページ。ページがないもの（コンピレーション、自分のライブラリにだけあるアルバム）は nil
    static func artist(ofAlbum albumID: String, by name: String, service: StreamingService) -> AppRoute? {
        let compilations = ["", "various artists", "ヴァリアス・アーティスト"]
        guard !compilations.contains(name.lowercased()),
              service.adapter.hasArtistPage(albumID: albumID) else { return nil }
        return .albumArtist(service: service, albumID: albumID)
    }
}

/// `AppRoute` のページの中身
struct AppRouteView: View {
    @Environment(AppleMusicService.self) private var music
    let route: AppRoute

    var body: some View {
        switch route {
        case .album, .artist, .albumMatching, .albumArtist:
            SongPageView(route: route)
        case .collection(let collection):
            CatalogCollectionView(collection: collection)
        case .catalogArtist(let artist):
            CatalogArtistView(artist: artist)
        case .appleAlbum(let album):
            AppleMusicAlbumView(album: album)
        case .applePlaylist(let playlist):
            AppleMusicPlaylistView(playlist: playlist)
        case .appleArtist(let artist):
            AppleMusicArtistView(artist: artist)
        case let .browse(title, id, container):
            BrowseView(title: title, objectID: id, container: container)
        case .libraryPlaylists:
            CatalogListView(title: "プレイリスト", load: { await music.libraryPlaylists() },
                            problem: { music.apiProblem ?? music.libraryProblem })
        case .libraryAlbums:
            CatalogListView(title: "アルバム", load: { await music.libraryAlbums() },
                            problem: { music.apiProblem ?? music.libraryProblem })
        case .connectServices:
            ConnectServicesView()
        case .musicLibrary:
            MusicLibraryView()
        }
    }
}

/// 今のタブと、各タブに積んだ画面。タブの外（再生画面のアーティスト名など）からもページを開けるように、1 か所で持つ
@MainActor @Observable
final class AppNavigator {
    var section: RootView.Section = .home
    var paths: [RootView.Section: NavigationPath] = [:]
    var showNowPlaying = false

    /// 再生画面を閉じ、今のタブにページを積む（Apple Music と同じ）
    func open(_ route: AppRoute) {
        // 積む動きは見せず、再生画面が下がったらもうそのページが出ているようにする
        var transaction = Transaction()
        transaction.disablesAnimations = showNowPlaying
        withTransaction(transaction) { paths[section, default: NavigationPath()].append(route) }
        showNowPlaying = false
    }

    func path(for section: RootView.Section) -> Binding<NavigationPath> {
        Binding(get: { self.paths[section] ?? NavigationPath() }, set: { self.paths[section] = $0 })
    }
}
