import SwiftUI

// 曲・アルバム・プレイリストのメニュー。どの画面でも、次の並びにする（Apple Music に合わせる）
//   1. ライブラリに追加 / お気に入り / 共有（横並び）
//   2. プレイリストに追加
//   3. 再生 / 次に再生 / 最後に追加
//   4. アルバムへ移動 / アーティストへ移動

/// 音楽サービスの曲・アルバム・プレイリストのメニュー
struct CatalogMenu: View {
    let content: ServiceContent
    /// 曲のとき、アルバムとアーティストへ移動するのに使う
    var track: CatalogTrack?
    /// いま開いているページへの移動は出さない
    var current: PageMenuItems.Page?
    /// 「再生」を出すか（ページの上に再生ボタンがあるときは出さない）
    var showsPlay = true
    var onPlay: () -> Void = {}

    var body: some View {
        LibraryMenuItems(content: content)
        Section { EnqueueMenu(content: content, showsPlay: showsPlay, onPlay: onPlay) }
        if let track { PageMenuItems(track: track, current: current) }
    }
}

extension View {
    /// 長押しのメニュー
    func catalogMenu(_ content: ServiceContent, track: CatalogTrack? = nil, current: PageMenuItems.Page? = nil,
                     onPlay: @escaping () -> Void = {}) -> some View {
        contextMenu { CatalogMenu(content: content, track: track, current: current, onPlay: onPlay) }
            .checksLibraryState(of: content)
    }

    /// 長押しと、行の右端の「…」のメニュー
    func trackRowMenu(_ track: CatalogTrack, current: PageMenuItems.Page? = nil,
                      onPlay: @escaping () -> Void = {}) -> some View {
        rowMenu { CatalogMenu(content: track.content, track: track, current: current, onPlay: onPlay) }
            .checksLibraryState(of: track.content)
    }

    /// メニューを開いたときに「追加済み」と出せるよう、画面に出たら調べておく
    func checksLibraryState(of content: ServiceContent?) -> some View {
        let item = content.flatMap(CatalogItem.init)
        return task(id: item) {
            guard let item, AppleMusicService.shared.isAuthorized else { return }
            await AppleMusicLibrary.shared.refresh(item)
        }
    }
}

/// 「ライブラリに追加」「お気に入り」「共有」「プレイリストに追加」。使えないものは出さない
struct LibraryMenuItems: View {
    @Environment(AppNavigator.self) private var navigator: AppNavigator?
    let content: ServiceContent?
    /// 共有するページ。nil なら `content` から作る
    var shareURL: URL?
    var sharePreview: SharePreview<Image, Never>?

    private var music: AppleMusicService { .shared }
    private var canWrite: Bool { music.isAuthorized && music.apiAvailable != false }
    private var item: CatalogItem? { canWrite ? content.flatMap(CatalogItem.init) : nil }
    private var page: URL? {
        shareURL ?? content.flatMap { $0.service.adapter.sharePage(of: $0, region: AppleMusicCatalog.storefront) }
    }

    var body: some View {
        if let item {
            let state = AppleMusicLibrary.shared.state(of: item)
            ControlGroup {
                if state.inLibrary == true {
                    Button("追加済み", systemImage: "checkmark.circle.fill") {}.disabled(true)
                } else {
                    Button("追加", systemImage: "plus.circle.fill") { LibraryActions.addToLibrary(item) }
                }
                if state.isFavorite == true {
                    // 「お気に入り済み」は 2 行に折れるので、塗った★と、押せない見た目で示す
                    Button("お気に入り", systemImage: "star.fill") {}.disabled(true)
                } else {
                    Button("お気に入り", systemImage: "star") { LibraryActions.favorite(item) }
                }
                share
            }
        } else {
            share
        }
        if let navigator, canWrite, let content, PlaylistAddition.canAdd(content) {
            Section {
                Button("プレイリストに追加", systemImage: "text.badge.plus") {
                    navigator.playlistAddition = PlaylistAddition(content: content)
                }
            }
        }
    }

    @ViewBuilder
    private var share: some View {
        if let page {
            if let sharePreview {
                ShareLink(item: page, preview: sharePreview) { Label("共有", systemImage: "square.and.arrow.up") }
            } else {
                ShareLink(item: page) { Label("共有", systemImage: "square.and.arrow.up") }
            }
        }
    }
}

/// Apple Music への追加をして、結果を短く知らせる
@MainActor
enum LibraryActions {
    static func addToLibrary(_ item: CatalogItem) {
        run(done: "ライブラリに追加しました", symbol: "checkmark.circle.fill") { try await AppleMusicLibrary.shared.addToLibrary(item) }
    }

    static func favorite(_ item: CatalogItem) {
        run(done: "お気に入りに追加しました", symbol: "star.fill") { try await AppleMusicLibrary.shared.favorite(item) }
    }

    private static func run(done: String, symbol: String, _ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await action()
                SonosStore.shared.show(message: done, symbol: symbol)
            } catch {
                SonosStore.shared.show(message: message(for: error))
            }
        }
    }

    /// 追加できなかった理由
    static func message(for error: Error) -> String {
        if case AppleMusicAPI.Failure.status(401) = error { return signIn }
        if case AppleMusicAPI.Failure.status(403) = error { return signIn }
        return "追加できませんでした。" + LoadFailure(error).message
    }

    private static let signIn = "追加できませんでした。Apple Musicにサインインし、ミュージックアプリの設定で「ライブラリを同期」がオンか確かめてください。"
}

/// 「再生」「次に再生」「最後に追加」
struct EnqueueMenu: View {
    @Environment(SonosStore.self) private var store
    let content: ServiceContent
    var showsPlay = true
    var onPlay: () -> Void = {}

    var body: some View {
        if showsPlay {
            Button("再生", systemImage: "play.fill") {
                onPlay()
                store.play(content)
            }
        }
        Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") { store.enqueue(content, mode: .next) }
        Button("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward") { store.enqueue(content, mode: .end) }
    }
}

/// 曲の「アルバムへ移動」「アーティストへ移動」。調べられない曲では何も出さない
struct PageMenuItems: View {
    enum Page { case album, artist }

    @Environment(AppNavigator.self) private var navigator: AppNavigator?
    private let album: AppRoute?
    private let artist: AppRoute?
    private let albumName: String?
    private let artistName: String?

    @MainActor
    init(track: CatalogTrack?, current: Page? = nil) {
        let connected = track?.service.adapter.isConnected == true
        album = current == .album ? nil : track.flatMap { AppRoute.album(ofTrack: $0, isConnected: connected) }
        artist = current == .artist ? nil : track.flatMap { AppRoute.artist(ofTrack: $0, isConnected: connected) }
        albumName = track?.album
        artistName = track?.artist
    }

    init(song: CatalogSong, albumName: String?, artistName: String?) {
        album = .album(of: song)
        artist = .artist(of: song)
        self.albumName = albumName
        self.artistName = artistName
    }

    var body: some View {
        if let navigator, album != nil || artist != nil {
            Section {
                if let album { button("アルバムへ移動", "square.stack", albumName) { navigator.open(album) } }
                if let artist { button("アーティストへ移動", "music.mic", artistName) { navigator.open(artist) } }
            }
        }
    }

    private func button(_ title: String, _ symbol: String, _ name: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // 2 つ目の文字は、メニューでは題名の下の小さい文字になる
            Text(title)
            if let name = name?.nilIfEmpty { Text(name) }
            Image(systemName: symbol)
        }
    }
}
