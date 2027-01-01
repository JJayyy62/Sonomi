import SwiftUI

struct HomeView: View {
    @Environment(SonosStore.self) private var store
    @Environment(AppleMusicService.self) private var music
    @Environment(SpotifyService.self) private var spotify
    @Environment(\.layoutSizes) private var sizes
    @State private var appleShelves: [CatalogShelf] = []
    /// Apple Music の「最近再生した項目」。Sonomi から流すと、その場で先頭に入る
    private var recentShelf: [CatalogShelf] {
        let items = music.isAuthorized ? RecentPlays.shared.items : []
        return items.isEmpty ? [] : [CatalogShelf(service: .appleMusic, title: "最近再生した項目", items: items)]
    }
    @State private var spotifyShelves: [CatalogShelf] = []
    @State private var appleLibraryShelves: [CatalogShelf] = []
    @Environment(AppNavigator.self) private var navigator
    @State private var showRooms = false
    /// お気に入りとサービスの棚を一度読み終えたか（読み込み中に「何もない」ときの案内を出さないため）
    @State private var favoritesLoaded = false
    @State private var appleLoaded = false
    @State private var spotifyLoaded = false
    @AppStorage("homeServiceFilter") private var filterRaw = ""

    private var filter: StreamingService? { StreamingService(rawValue: filterRaw) }
    private var filterBinding: Binding<StreamingService?> {
        Binding(get: { filter }, set: { filterRaw = $0?.rawValue ?? "" })
    }

    private var loaded: Bool { favoritesLoaded && appleLoaded && spotifyLoaded }

    private func shows(_ service: StreamingService) -> Bool { filter == nil || filter == service }

    /// まだつないでいないサービス（「すべて」のときに案内カードを出す）
    private var unconnected: [StreamingService] { StreamingService.allCases.filter(needsCard) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if !store.groups.isEmpty {
                    ChipBar.services(selection: filterBinding)
                }

                if store.groups.isEmpty {
                    ConnectView()
                        .padding(.top, 12)
                } else {
                    shelves
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(Theme.ink.ignoresSafeArea())
        // Apple Music と同じく大きな「ホーム」の見出し。スピーカーと設定のボタンはバーのガラスに載せる
        .navigationTitle("ホーム")
        // 広い画面でもほかのページのような `.inlineLarge` にしない。見出しがバーの左端を使い、左上の部屋のボタンが右へ押し出されるため
        .toolbarTitleDisplayMode(.large)
        .toolbar {
            if let group = store.selectedGroup {
                ToolbarItem(placement: .topBarLeading) {
                    RoomToolbarButton(group: group) { showRooms = true }
                        .popoverOrSheet(isPresented: $showRooms, detents: [.medium, .large]) { RoomPickerView() }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("設定", systemImage: "gearshape") { navigator.showSettings = true }
                    .tint(.white)
            }
        }
        .refreshable { await reload() }
        .task(id: store.selectedGroup?.coordinator.uuid) {
            guard store.selectedGroup != nil else { return }
            await store.loadFavorites()
            favoritesLoaded = true
        }
        .task(id: music.isAuthorized) {
            await loadApple()
            appleLoaded = true
        }
        .task(id: spotify.isConnected) {
            spotifyShelves = await spotify.homeShelves()
            spotifyLoaded = true
        }
    }

    @ViewBuilder
    private var shelves: some View {
        let favorites = store.favorites(for: filter)
        let appleVisible = shows(.appleMusic) ? recentShelf + appleShelves : []
        let spotifyVisible = shows(.spotify) ? spotifyShelves : []
        let appleLibraryVisible = shows(.appleMusic) ? appleLibraryShelves : []
        let isEmpty = favorites.isEmpty && appleVisible.isEmpty && appleLibraryVisible.isEmpty && spotifyVisible.isEmpty

        if !favorites.isEmpty {
            // いちばんよく使う棚なので、ほかの棚より大きく見せる
            Shelf(title: "Sonosお気に入り") {
                ForEach(favorites) { favorite in
                    FavoriteTile(favorite: favorite)
                }
            }
        }

        // 続きを聴きやすいよう、最近再生した項目とおすすめを、自分のライブラリより先に出す
        ForEach(appleVisible) { shelf in
            Shelf(title: shelf.title, service: shelfService(.appleMusic)) {
                ForEach(shelf.items) { item in CatalogTile(collection: item) }
            }
        }

        ForEach(appleLibraryVisible) { shelf in
            Shelf(title: shelf.title, service: shelfService(.appleMusic)) {
                ForEach(shelf.items) { item in CatalogTile(collection: item) }
            }
        }

        // Apple Music で絞り込んだときだけ、使えない機能を一行で案内する（「すべて」では出さない）
        if filter == .appleMusic, music.isAuthorized, music.apiProblem != nil || music.libraryProblem != nil {
            AppleMusicLimitedNote()
                .padding(.horizontal, sizes.pageMargin)
        }

        ForEach(spotifyVisible) { shelf in
            Shelf(title: shelf.title, service: shelfService(.spotify)) {
                ForEach(shelf.items) { item in CatalogTile(collection: item) }
            }
        }

        if let filter {
            if needsCard(filter) {
                ServiceConnectCard(service: filter)
                    .padding(.horizontal, sizes.pageMargin)
            }
            if isEmpty && !needsCard(filter) && music.apiProblem == nil && music.libraryProblem == nil {
                ContentUnavailableView("\(filter.displayName)の項目がありません",
                                       systemImage: "music.note.house",
                                       description: Text("Sonosアプリで\(filter.displayName)の曲をお気に入りに登録すると、ここに表示されます。"))
            }
        } else if isEmpty, loaded {
            // 出せる音楽が何もないときは、始め方をそのまま見せる
            VStack(alignment: .leading, spacing: 16) {
                Text("Sonosアプリで曲やプレイリストをお気に入りに登録すると、ここから再生できます。")
                    .foregroundStyle(Theme.textSecondary)
                ForEach(unconnected) { ServiceConnectCard(service: $0) }
            }
            .padding(.horizontal, sizes.pageMargin)
        } else if !isEmpty, !unconnected.isEmpty {
            NavigationLink(value: AppRoute.connectServices) {
                HStack(spacing: 12) {
                    Image(systemName: "plus.circle").foregroundStyle(Theme.textSecondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("音楽サービスをつなぐ")
                        Text(unconnected.map(\.displayName).joined(separator: "・"))
                            .font(.subheadline)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(16)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .padding(.horizontal, sizes.pageMargin)
        }
    }

    /// 棚の見出しに付けるサービス。1 つに絞り込んでいるときは分かりきっているので付けない
    private func shelfService(_ service: StreamingService) -> StreamingService? {
        filter == nil ? service : nil
    }

    private func needsCard(_ service: StreamingService) -> Bool {
        !service.adapter.isConnected
    }

    private func reload() async {
        await store.loadFavorites()
        async let spotifyItems = spotify.homeShelves()
        await loadApple()
        spotifyShelves = await spotifyItems
    }

    /// Apple Music のライブラリ（自分のプレイリスト・アルバム）と、最近再生・おすすめ
    private func loadApple() async {
        guard music.isAuthorized else { return }
        let playlists = await music.libraryPlaylists()
        let albums = await music.libraryAlbums()
        var library: [CatalogShelf] = []
        if !playlists.isEmpty { library.append(CatalogShelf(service: .appleMusic, title: "ライブラリのプレイリスト", items: playlists)) }
        if !albums.isEmpty { library.append(CatalogShelf(service: .appleMusic, title: "ライブラリのアルバム", items: albums)) }
        appleLibraryShelves = library
        appleShelves = await music.homeShelves()
    }
}

/// ホームのナビゲーションバーの左に置く、いまのスピーカーのボタン（ガラスの枠はバーが付ける）
private struct RoomToolbarButton: View {
    @Environment(SonosStore.self) private var store
    @Environment(\.layoutSizes) private var sizes
    let group: SonosGroup
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: group.members.count > 1 ? "hifispeaker.2.fill" : "hifispeaker.fill")
                    .font(.footnote.weight(.semibold))
                if sizes.roomNameWidth > 0 {
                    Text(group.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: sizes.roomNameWidth)
                }
                // 一時停止中も、止まった波形（低くそろえたバー）を出す。停止中や曲がないときは出さない
                if store.isPlaying || store.transportState == .paused {
                    PlayingBars(isAnimating: store.isPlaying, height: 11)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
        }
        .accessibilityLabel("スピーカー: \(group.name)")
    }
}

/// 見出しと、横にスクロールする棚
struct Shelf<Content: View>: View {
    @Environment(\.layoutSizes) private var sizes
    let title: String
    /// どのサービスの棚か（見出しの下に小さく出す）
    var service: StreamingService?
    /// 見出しを押すと開く、すべての一覧
    var route: AppRoute?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                ShelfTitle(title: title, route: route)
                if let service { ServiceTag(service: service) }
            }
            .padding(.horizontal, sizes.pageMargin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: sizes.coverSpacing) {
                    content
                }
                .padding(.horizontal, sizes.pageMargin)
            }
        }
    }
}

/// 棚の見出し。すべての一覧があるときは「>」を付け、押すと開く
struct ShelfTitle: View {
    @Environment(\.layoutSizes) private var sizes
    let title: String
    var route: AppRoute?

    var body: some View {
        let text = Text(title).font(sizes.isWide ? .title3.bold() : .title2.bold())
        if let route {
            NavigationLink(value: route) {
                HStack(spacing: 6) {
                    text
                    Image(systemName: "chevron.forward")
                        .font(.headline)
                        .foregroundStyle(Theme.playerSecondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityAddTraits(.isHeader)
        } else {
            text.accessibilityAddTraits(.isHeader)
        }
    }
}

/// タイルの下の文字。文字を大きくしているときは 2 行まで見せる
struct TileText: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutSizes) private var sizes
    let text: String
    var secondary = false

    var body: some View {
        Text(text)
            .font(sizes.smallCoverText ? (secondary ? .caption : .footnote) : .subheadline)
            .foregroundStyle(secondary ? Theme.textSecondary : .white)
            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
    }
}

/// まだつないでいない音楽サービスの案内（ホームとライブラリの「つなぐ」から開く）
struct ConnectServicesView: View {
    @Environment(AppleMusicService.self) private var music
    @Environment(SpotifyService.self) private var spotify

    var body: some View {
        let unconnected = StreamingService.allCases.filter { !$0.adapter.isConnected }
        ScrollView {
            VStack(spacing: 16) {
                ForEach(unconnected) { ServiceConnectCard(service: $0) }
            }
            .padding(20)
        }
        .background(Theme.ink.ignoresSafeArea())
        .overlay {
            if unconnected.isEmpty {
                ContentUnavailableView("すべてつながっています", systemImage: "checkmark.circle",
                                       description: Text("ホームや検索から、音楽を探せます。"))
            }
        }
        .navigationTitle("音楽サービス")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Sonosのお気に入り。プレイリスト・アルバムは押すと開き（曲を選んで再生できる）、曲やラジオは押すと再生する
struct FavoriteTile: View {
    @Environment(SonosStore.self) private var store
    @Environment(\.layoutSizes) private var sizes
    let favorite: DIDLItem
    /// `CoverGrid` の中で、列の幅いっぱいにするか
    var fillsColumn = false
    /// 表紙を読めないプレイリストの、代わりの表紙
    @State private var fallbackCovers: [URL] = []
    /// カタログで調べた日本語表記
    @State private var names: TrackNames?
    /// カタログで見つけた、大きい画像（読み込めたものだけ）
    @State private var catalogArtwork: URL?
    /// `catalogArtwork` の背景色
    @State private var catalogColor: String?

    private var title: String { names?.title ?? favorite.title }
    private var artworkURL: URL? { catalogArtwork ?? favorite.artworkURL(host: store.artworkHost) }

    var body: some View {
        content.checksLibraryState(of: content(of: favorite)).task(id: favorite.resURI) {
            guard let details = await SonosItemDetails.find(for: favorite) else { return }
            names = details.names
            if let url = details.artworkURL?.appleArtwork(side: 800), await ImageLoader.shared.image(for: url) != nil {
                catalogArtwork = url
                catalogColor = details.artworkColor
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let collection = openableCollection {
            NavigationLink(value: AppRoute.collection(collection)) { tile }
                .buttonStyle(PressableStyle())
                .contextMenu { menu }
                .task(id: collection) {
                    guard collection.kind == .playlist else { return }
                    let covers = await TrackArtwork.fallbackCovers(for: collection)
                    guard !Task.isCancelled else { return }
                    fallbackCovers = covers
                }
        } else {
            Button { store.playFavorite(favorite) } label: { tile }
                .buttonStyle(PressableStyle())
                .contextMenu { menu }
        }
    }

    /// 開いて曲の一覧を出せるお気に入り（Apple Music のプレイリスト・アルバム、Spotify にログイン済みならそのプレイリスト・アルバム）
    private var openableCollection: CatalogCollection? {
        guard let uri = favorite.resURI?.removingPercentEncoding, uri.hasPrefix("x-rincon-cpcontainer:"),
              let service = StreamingService.detect(favorite), service.adapter.canBrowseCatalog,
              let found = service.adapter.collection(inFavorite: uri) else { return nil }
        return CatalogCollection(service: service, kind: found.kind, serviceID: found.id, title: favorite.title,
                                 subtitle: "Sonosお気に入り", artworkURL: favorite.artworkURL(host: store.artworkHost))
    }

    @ViewBuilder
    private var tile: some View {
        if sizes.isWide, !fillsColumn {
            FeaturedCard(title: title, artworkURL: artworkURL, artworkColor: catalogColor,
                         fallbackCovers: fallbackCovers, width: sizes.featuredTile) { caption }
                .overlay(alignment: .topTrailing) { playingMark.padding(16) }
        } else {
            VStack(alignment: .leading, spacing: sizes.coverTextTop) {
                CoverArtwork(url: artworkURL, fallbacks: fallbackCovers,
                             cornerRadius: 10, seed: favorite.title)
                    .modifier(CoverSize(side: fillsColumn ? nil : sizes.featuredTile))
                    .overlay(alignment: .bottomTrailing) { playingMark }
                TileText(text: title)
                caption
            }
            .frame(width: fillsColumn ? nil : sizes.featuredTile, alignment: .leading)
        }
    }

    @ViewBuilder
    private var caption: some View {
        if let service = StreamingService.detect(favorite) {
            ServiceTag(service: service)
        } else if let description = favorite.serviceDescription, !description.isEmpty {
            Text(description)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var playingMark: some View {
        if isCurrent && store.isPlaying {
            PlayingBars(isAnimating: true, height: 12)
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(.black.opacity(0.55), in: Circle())
                .padding(8)
        }
    }

    @ViewBuilder
    private var menu: some View {
        LibraryMenuItems(content: content(of: favorite))
        Section {
            Button("再生", systemImage: "play.fill") { store.playFavorite(favorite) }
            if let uri = favorite.resURI, !SonosStore.isStreamURI(uri) {
                Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    store.enqueue(favorite, mode: .next)
                }
                Button("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward") {
                    store.enqueue(favorite, mode: .end)
                }
            }
        }
        PageMenuItems(track: CatalogTrack(favorite))
    }

    /// お気に入りが指す、音楽サービスの曲・アルバム・プレイリスト
    private func content(of favorite: DIDLItem) -> ServiceContent? {
        openableCollection?.content ?? CatalogTrack(favorite)?.content
    }

    private var isCurrent: Bool {
        guard let title = store.track?.title, !title.isEmpty else { return false }
        return title == favorite.title || store.track?.stationName == favorite.title
    }
}

struct ConnectView: View {
    @Environment(SonosStore.self) private var store
    @State private var manualHost = ""
    @State private var adding = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "hifispeaker.2")
                .font(.system(size: 54))
                .foregroundStyle(Theme.textSecondary)
                .accessibilityHidden(true)
                .symbolEffect(.pulse, isActive: store.connection == .searching)
            Text(store.connection == .unreachable ? "スピーカーに接続できません" : "Sonosスピーカーを探しています…")
                .font(.title3.bold())
            Text("\(UIDevice.current.model)をSonosと同じWi-Fiに接続してください。見つからないときは、設定アプリ > プライバシーとセキュリティ > ローカルネットワーク で、Sonomiを許可してください。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 8) {
                Text("IPアドレスを直接入力").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                HStack {
                    TextField("例: 192.168.1.20", text: $manualHost)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    Button {
                        adding = true
                        Task {
                            _ = await store.addManualHost(manualHost)
                            adding = false
                        }
                    } label: {
                        if adding { ProgressView() } else { Text("接続") }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(manualHost.isEmpty || adding)
                }
            }
            .padding(.top, 8)

            Button("もう一度探す") { store.rediscover() }
                .padding(.top, 4)
        }
        .padding(.horizontal, 28)
    }
}

/// Apple Music API が使えないときの控えめな案内
struct AppleMusicLimitedNote: View {
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle")
                .font(.subheadline)
                .foregroundStyle(Theme.textTertiary)
            Text("自分のプレイリストは、純正のSonosアプリで「お気に入り」に追加すると、ここに表示されて再生できます。")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
