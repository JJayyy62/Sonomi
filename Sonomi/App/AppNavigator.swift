import SwiftUI

/// タブの中に積むページ。
///
/// タブの中のリンクは必ず `NavigationLink(value: AppRoute…)` で書く。画面を直接渡すリンクは `AppNavigator.paths` に
/// 記録されず、再生画面からページを積んだときに、その画面が「戻る」で飛ばされてしまう
enum AppRoute: Hashable {
    /// その曲が入っているアルバム／その曲のアーティスト（再生画面のアーティスト名から開く）
    case album(of: CatalogSong)
    case artist(of: CatalogSong)
    /// ID が分からない曲（自分のライブラリの曲）が入っているアルバム。曲名などからカタログで探す
    case albumMatching(CatalogTrack)
    /// そのアルバムのアーティスト（アルバムの画面のアーティスト名から開く）
    case albumArtist(service: StreamingService, albumID: String)
    /// 共有リンクのアルバム・プレイリストと、Apple Music のアーティスト。名前などは開いてから調べる
    case linked(ServiceContent)
    case linkedArtist(id: String)
    case collection(CatalogCollection)
    case catalogArtist(CatalogArtist)
    /// Sonos のフォルダ（お気に入り・Sonos プレイリスト・ミュージックライブラリ）
    case browse(title: String, id: String, container: DIDLItem? = nil)
    /// Apple Music の自分のライブラリ
    case libraryPlaylists
    case libraryAlbums
    case libraryArtists
    case librarySongs
    case libraryRecent
    case libraryArtist(LibraryEntry<CatalogArtist>)
    /// Spotify の自分のライブラリ
    case spotifyPlaylists
    case spotifyAlbums
    /// まだつないでいない音楽サービスの案内
    case connectServices
    /// Sonos に登録したミュージックライブラリ（NAS・共有フォルダ）の入り口
    case musicLibrary
    /// アーティストのページの見出しから開く、すべてのトップソング・アルバム
    case topSongs([CatalogTrack])
    case releases(title: String, [ArtistPage.Release])
}

extension AppRoute {
    /// 一覧の曲が入っているアルバム。調べる手がかりがない曲と、つないでいないサービスの曲は nil
    static func album(ofTrack track: CatalogTrack, isConnected: Bool) -> AppRoute? {
        guard !track.service.adapter.catalogNeedsConnection || isConnected else { return nil }
        if hasPage(track) {
            return .album(of: CatalogSong(service: track.service, id: track.serviceID))
        }
        guard track.service == .appleMusic, !track.title.isEmpty, track.album?.isEmpty == false else { return nil }
        return .albumMatching(track)
    }

    /// 一覧の曲のアーティスト。曲の ID が分からない曲と、つないでいないサービスの曲は nil
    static func artist(ofTrack track: CatalogTrack, isConnected: Bool) -> AppRoute? {
        guard hasPage(track), !track.service.adapter.catalogNeedsConnection || isConnected else { return nil }
        return .artist(of: CatalogSong(service: track.service, id: track.serviceID))
    }

    /// サービスに、その曲のページがあるか。自分で取り込んだ Apple Music の曲（ライブラリの ID）にはない
    private static func hasPage(_ track: CatalogTrack) -> Bool {
        !track.serviceID.isEmpty && !(track.service == .appleMusic && track.serviceID.hasPrefix("i."))
    }

    static func artist(ofAlbum album: CatalogCollection) -> AppRoute? {
        artist(ofAlbum: album.catalogID ?? album.serviceID, by: album.subtitle, service: album.service)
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
    let route: AppRoute

    var body: some View {
        switch route {
        case .album, .artist, .albumMatching, .albumArtist, .linked, .linkedArtist:
            SongPageView(route: route)
        case .collection(let collection):
            CatalogCollectionView(collection: collection)
        case .catalogArtist(let artist):
            CatalogArtistView(artist: artist)
        case let .browse(title, id, container):
            BrowseView(title: title, objectID: id, container: container)
        case .libraryPlaylists:
            LibraryCollectionsView(kind: .playlists)
        case .spotifyPlaylists:
            SpotifyLibraryView(kind: .playlists)
        case .spotifyAlbums:
            SpotifyLibraryView(kind: .albums)
        case .libraryAlbums:
            LibraryCollectionsView(kind: .albums)
        case .libraryArtists:
            LibraryArtistsView()
        case .librarySongs:
            LibrarySongsView()
        case .libraryRecent:
            LibraryRecentView()
        case .libraryArtist(let artist):
            LibraryArtistView(artist: artist)
        case .connectServices:
            ConnectServicesView()
        case .musicLibrary:
            MusicLibraryView()
        case .topSongs(let songs):
            TopSongsView(songs: songs)
        case let .releases(title, releases):
            ReleasesView(title: title, releases: releases)
        }
    }
}

/// 今のタブと、各タブに積んだ画面。タブの外（再生画面のアーティスト名など）からもページを開けるように、1 か所で持つ
@MainActor @Observable
final class AppNavigator {
    var section: RootView.Section = .home
    var paths: [RootView.Section: [AppRoute]] = [:]
    var showNowPlaying = false
    /// 再生画面で最後に開いていた欄（歌詞・キュー）。最小化してもう一度開いたときにその画面を出す
    var panel: NowPlayingView.Panel = .none
    var showSettings = false
    /// 「プレイリストに追加」のシートで足すもの
    var playlistAddition: PlaylistAddition?
    /// 検索の画面が出たら、検索欄に入力できるようにする
    var wantsSearchFocus = false

    /// メニューやショートカットで開く画面
    enum Command: Equatable { case player, panel(NowPlayingView.Panel), search, settings }

    /// ほかのシートが出ている間は、その下で画面を切り替えない
    func perform(_ command: Command) {
        guard !coveredBySheet else { return }
        apply(command)
    }

    func apply(_ command: Command) {
        switch command {
        case .player:
            showNowPlaying.toggle()
        case .panel(let target):
            // もう開いている欄なら閉じる（再生画面のボタンと同じ）
            withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) {
                panel = showNowPlaying && panel == target ? .none : target
            }
            showNowPlaying = true
        case .search:
            showNowPlaying = false
            paths[.search] = []
            section = .search
            wantsSearchFocus = true
        case .settings:
            showSettings = true
        }
    }

    /// 再生画面のほかに、シートや確認の表示が出ているか
    private var coveredBySheet: Bool {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        var count = 0
        var shown = window?.rootViewController?.presentedViewController
        while let controller = shown {
            count += 1
            shown = controller.presentedViewController
        }
        return count > (showNowPlaying ? 1 : 0)
    }

    /// 再生画面を閉じ、今のタブにページを積む（Apple Music と同じ）
    func open(_ route: AppRoute) {
        // 積む動きは見せず、再生画面が下がったらもうそのページが出ているようにする
        var transaction = Transaction()
        transaction.disablesAnimations = showNowPlaying
        withTransaction(transaction) { paths[section, default: []].append(route) }
        showNowPlaying = false
    }

    /// ほかのアプリから共有されたもののページを、見えるところに出す。今そのページなら、重ねない
    func openLinked(_ route: AppRoute) {
        showSettings = false
        playlistAddition = nil
        if paths[section]?.last == route { showNowPlaying = false } else { open(route) }
    }

    func path(for section: RootView.Section) -> Binding<[AppRoute]> {
        Binding(get: { self.paths[section] ?? [] }, set: { self.paths[section] = $0 })
    }

    /// ライブラリの中身は、広い画面ではサイドバーの項目、狭い画面では「ライブラリ」のタブの中のページになる。
    /// 切り替わっても、見ていたページを開いたままにする
    func adapt(isWide: Bool) {
        if isWide, section == .library {
            var path = paths.removeValue(forKey: .library) ?? []
            let item = RootView.Section.allCases.first { $0.route != nil && $0.route == path.first }
            if item != nil { path.removeFirst() }
            section = item ?? .favorites
            paths[section] = path
        } else if !isWide, let route = section.route {
            paths[.library] = [route] + (paths.removeValue(forKey: section) ?? [])
            section = .library
        }
    }
}
