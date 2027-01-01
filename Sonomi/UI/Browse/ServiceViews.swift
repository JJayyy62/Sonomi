import AuthenticationServices
import SwiftUI

// MARK: - Service tag & chips

/// 「● SPOTIFY」のような小さなサービス表示。大文字で、サービスのイメージカラーにする
struct ServiceTag: View {
    let source: PlaybackSource
    /// 標準の文字サイズのときの大きさ。文字サイズの設定に合わせて大きくなる
    @ScaledMetric private var size: CGFloat

    init(service: StreamingService, size: CGFloat = 10) {
        self.init(source: .service(service), size: size)
    }

    init(source: PlaybackSource, size: CGFloat = 10) {
        self.source = source
        _size = ScaledMetric(wrappedValue: size, relativeTo: .caption2)
    }

    var body: some View {
        HStack(spacing: 5) {
            if let symbol = source.symbol {
                Image(systemName: symbol)
                    .font(.system(size: size * 1.1, weight: .semibold))
                    .foregroundStyle(source.tint)
            } else {
                Circle().fill(source.tint).frame(width: size * 0.55, height: size * 0.55)
            }
            Text(source.displayName.uppercased())
                .font(.system(size: size, weight: .semibold))
                .tracking(1)
                .foregroundStyle(source.tint.opacity(0.9))
        }
        .lineLimit(1)
        // 大文字のままだと 1 文字ずつ読まれることがあるので、ふつうの表記で読む
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(source.displayName)
    }
}

/// 横並びの切り替えチップ（ホームの絞り込み・検索対象）
struct ChipBar<Value: Hashable>: View {
    struct Item: Identifiable {
        let value: Value
        let title: String
        let tint: Color
        var id: Value { value }
    }

    @Environment(\.layoutSizes) private var sizes
    let items: [Item]
    @Binding var selection: Value

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            // GlassEffectContainer には入れない（押してふくらんだり幅が変わったりした瞬間に、隣とつながって見えるため）
            HStack(spacing: 8) {
                ForEach(items) { item in
                    let selected = item.value == selection
                    Button {
                        selection = item.value
                    } label: {
                        HStack(spacing: 6) {
                            // 選択中は点が背景と同じ色で見えないので外し、枠を文字の幅に合わせる
                            if !selected {
                                Circle().fill(item.tint).frame(width: 7, height: 7)
                                    .transition(.opacity)
                            }
                            Text(item.title).font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(selected ? Theme.onAccent : .white.opacity(0.85))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .frame(minHeight: 36)
                        // どのサービスを選んでも、選択中の色は同じ（色の意味を 1 つにする）
                        .glassCapsule(selected ? Theme.accent : nil)
                        // 見た目は 36pt のまま、押せる範囲を 44pt に広げる
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            // 選択は AppStorage に保存され、withAnimation では動かないので、値の変化を見て枠の幅と色を動かす
            .animation(.smooth(duration: 0.4), value: selection)
            .padding(.horizontal, sizes.pageMargin)
        }
        .sensoryFeedback(.selection, trigger: selection)
    }
}

extension ChipBar where Value == StreamingService? {
    /// 「すべて / Apple Music / Spotify」
    static func services(selection: Binding<StreamingService?>) -> ChipBar {
        ChipBar(items: [Item(value: nil, title: "すべて", tint: Theme.accent)]
                + StreamingService.allCases.map { Item(value: $0, title: $0.displayName, tint: $0.tint) },
                selection: selection)
    }
}

// MARK: - Tiles & rows

/// Spotify などのアルバム／プレイリストのタイル
struct CatalogTile: View {
    @Environment(\.layoutSizes) private var sizes
    let collection: CatalogCollection
    /// `CoverGrid` の中で、列の幅いっぱいにするか
    var fillsColumn = false

    var body: some View {
        NavigationLink(value: AppRoute.collection(collection)) {
            VStack(alignment: .leading, spacing: sizes.coverTextTop) {
                ArtworkView(url: collection.artworkURL, cornerRadius: 10, seed: collection.title)
                    .modifier(CoverSize(side: fillsColumn ? nil : sizes.tile))
                VStack(alignment: .leading, spacing: sizes.coverTextSpacing) {
                    TileText(text: collection.title)
                    TileText(text: collection.subtitle, secondary: true)
                }
            }
            .frame(width: fillsColumn ? nil : sizes.tile, alignment: .leading)
        }
        .buttonStyle(PressableStyle())
    }
}

struct CatalogTrackButton: View {
    @Environment(SonosStore.self) private var store
    let track: CatalogTrack
    var showsArtwork = true
    /// タップして再生したときに呼ぶ（検索の履歴に残すため）
    var onPlay: () -> Void = {}

    var body: some View {
        Button {
            onPlay()
            store.play(track.content)
        } label: {
            TrackRow(title: track.title,
                     subtitle: [track.artist, track.album].compactMap { $0?.nilIfEmpty }.joined(separator: " · "),
                     artworkURL: showsArtwork ? track.artworkURL : nil,
                     trailing: track.duration.map(TimeFormat.display),
                     explicit: track.explicit)
        }
        .buttonStyle(.plain)
        .contextMenu {
            EnqueueMenu(content: track.content, onPlay: onPlay)
            AlbumMenuItem(track: track)
        }
    }
}

/// 「次に再生」「最後に追加」
struct EnqueueMenu: View {
    @Environment(SonosStore.self) private var store
    let content: ServiceContent
    var onPlay: () -> Void = {}

    var body: some View {
        Button("再生", systemImage: "play.fill") {
            onPlay()
            store.play(content)
        }
        Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") { store.enqueue(content, mode: .next) }
        Button("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward") { store.enqueue(content, mode: .end) }
    }
}

/// 曲の長押しメニューの「アルバムへ移動」。アルバムを調べられない曲では何も出さない
struct AlbumMenuItem: View {
    @Environment(AppNavigator.self) private var navigator: AppNavigator?
    let track: CatalogTrack?

    var body: some View {
        if let navigator, let track, let route = AppRoute.album(ofTrack: track, isConnected: track.service.adapter.isConnected) {
            Button("アルバムへ移動", systemImage: "square.stack") { navigator.open(route) }
        }
    }
}

// MARK: - Detail screens

/// Spotify・Apple Musicのアルバム／プレイリスト
struct CatalogCollectionView: View {
    @Environment(SonosStore.self) private var store
    let collection: CatalogCollection

    /// サービスに聞き直した名前・画像・音質（お気に入りから開いたときなど、持っている情報が足りないことがあるため）
    @State private var details: CollectionDetails?
    @State private var tracks: [CatalogTrack] = []
    /// 調べたジャケット（鍵は曲の位置。ライブラリの曲には ID がないため）
    @State private var artworks: [Int: URL] = [:]
    /// 表紙を読めないプレイリストの、代わりの表紙（4 枚なら並べる）
    @State private var fallbackCovers: [URL] = []
    @State private var phase = LoadPhase.loading
    /// 「もう一度試す」を押すたびに増える
    @State private var attempt = 0

    private var shown: CatalogCollection { details?.collection ?? collection }
    private var artworkURL: URL? { shown.artworkURL ?? collection.artworkURL }

    var body: some View {
        List {
            Section {
                AlbumHeader(
                    artworkURL: artworkURL,
                    fallbackCovers: fallbackCovers,
                    title: shown.title,
                    subtitle: shown.subtitle,
                    artist: collection.kind == .album
                        ? .artist(ofAlbum: collection.serviceID, by: shown.subtitle, service: collection.service) : nil,
                    detail: [collection.service.displayName, shown.detail].compactMap { $0 }.joined(separator: " · "),
                    badges: details?.badges ?? [],
                    play: { store.play(collection.content, shuffle: false) },
                    shuffle: { store.play(collection.content, shuffle: true) })
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            Section {
                ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
                    Button {
                        store.play(collection.content, startIndex: index)
                    } label: {
                        TrackRow(title: track.title,
                                 subtitle: collection.kind == .album && track.artist == shown.subtitle ? nil : track.artist,
                                 artworkURL: collection.kind == .album ? nil : artworks[index],
                                 leadingNumber: collection.kind == .album ? (track.number ?? index + 1) : nil,
                                 trailing: track.duration.map(TimeFormat.display), explicit: track.explicit, dense: true)
                    }
                    .buttonStyle(.plain)
                    .rowMenu {
                        EnqueueMenu(content: track.content)
                        // アルバムの画面では、もうそのアルバムを開いている
                        if collection.kind != .album { AlbumMenuItem(track: track) }
                    }
                    .trackListRow(numbered: collection.kind == .album)
                    .task(id: track) {
                        guard collection.kind != .album, artworks[index] == nil else { return }
                        artworks[index] = await TrackArtwork.url(for: track)
                    }
                }
                if phase != .loaded || tracks.isEmpty {
                    TrackListStatus(phase: phase, isEmpty: tracks.isEmpty) { attempt += 1 }
                }
                if !tracks.isEmpty {
                    TrackListSummary(count: tracks.count, duration: tracks.compactMap(\.duration).reduce(0, +))
                }
            }
        }
        .listStyle(.plain)
        .inkBackground(artwork: fallbackCovers.first ?? artworkURL)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") { store.enqueue(collection.content, mode: .next) }
                    Button("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward") { store.enqueue(collection.content, mode: .end) }
                } label: {
                    Label("その他", systemImage: "ellipsis")
                }
                .tint(.white)
            }
        }
        .task(id: attempt) {
            // 上に積んだ画面から戻ったときにも呼ばれるので、読み込み終わっていれば何もしない
            guard phase != .loaded else { return }
            phase = .loading
            do {
                tracks = try await collection.service.adapter.tracks(of: collection)
                phase = .loaded
            } catch {
                phase.fail(error)
            }
        }
        .task {
            guard details == nil else { return }
            details = await collection.service.adapter.details(of: collection)
        }
        .task(id: tracks) {
            guard collection.kind == .playlist, !tracks.isEmpty, fallbackCovers.isEmpty else { return }
            let covers = await TrackArtwork.fallbackCovers(for: collection, tracks: tracks)
            guard !Task.isCancelled else { return }
            fallbackCovers = covers
        }
    }
}

/// アーティストの丸い写真。写真が分からない間（と、ないとき）は頭文字を出す
struct ArtistPhoto: View {
    let artist: CatalogArtist
    let size: CGFloat
    @State private var url: URL?

    var body: some View {
        ArtworkView(url: url ?? artist.artworkURL, cornerRadius: size / 2, placeholderSymbol: "music.mic", seed: artist.name)
            .frame(width: size, height: size)
            .task(id: artist.id) { url = await ArtistPhotos.shared.url(for: artist) }
            // 名前はいつもそばに文字で出ている
            .accessibilityHidden(true)
    }
}

struct CatalogArtistView: View {
    let artist: CatalogArtist

    @State private var topTracks: [CatalogTrack] = []
    @State private var albums: [CatalogCollection] = []
    @State private var phase = LoadPhase.loading
    @State private var attempt = 0

    var body: some View {
        ArtistPage(artist: artist, songs: topTracks,
                   albums: albums.map { .init(album: $0, route: .collection($0)) },
                   phase: phase, retry: { attempt += 1 })
        .task(id: attempt) {
            guard phase != .loaded else { return }
            phase = .loading
            async let top = artist.service.adapter.topTracks(of: artist)
            var failure: Error?
            do { albums = try await artist.service.adapter.albums(of: artist) } catch { failure = error }
            topTracks = await top
            if let failure { phase.fail(failure) } else { phase = .loaded }
        }
    }
}

// MARK: - Connect cards

/// サービスごとの「つなぐ」カード。ホームと検索で使う
struct ServiceConnectCard: View {
    @Environment(AppleMusicService.self) private var music
    @Environment(SpotifyService.self) private var spotify
    @Environment(\.openURL) private var openURL
    let service: StreamingService
    @State private var showLink = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ServiceTag(service: service)
            Text(title).font(.system(.title3, weight: .bold))
            Text(message).font(.subheadline).foregroundStyle(Theme.textSecondary)
            // 文字が大きくて横に並ばないときは縦に並べる
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons }
                VStack(alignment: .leading, spacing: 10) { buttons }
            }
            .padding(.top, 2)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .sheet(isPresented: $showLink) {
            LinkPlaySheet(preferred: service).compactDetents([.medium, .large])
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch service {
        case .appleMusic:
            CardButton(title: "連携する", symbol: "link", tint: Theme.accent) {
                // 一度断ると確認は二度と出ないので、iPhone の設定を開く
                if music.status == .denied, let settings = URL(string: UIApplication.openSettingsURLString) {
                    openURL(settings)
                } else {
                    Task { await music.requestAuthorization() }
                }
            }
        case .spotify:
            SpotifyLoginButton()
            CardButton(title: "リンクから再生", symbol: "link", tint: nil) { showLink = true }
        }
    }

    private var title: String {
        switch service {
        case .appleMusic: return "Apple Musicと連携"
        case .spotify: return spotify.clientID.isEmpty ? "Spotifyを設定" : "Spotifyにログイン"
        }
    }

    private var message: String {
        switch service {
        case .appleMusic:
            return "検索や、おすすめ、自分のライブラリ、曲名の日本語表記が使えます。再生には、Sonosに登録済みのアカウントを使います。"
        case .spotify:
            return spotify.clientID.isEmpty
                ? "検索やプレイリストの表示には、Client ID の登録が必要です。共有リンクからの再生は、登録なしで使えます（先にSonosアプリで、Spotifyの曲を1つお気に入りに追加してください）。"
                : "検索や、保存したアルバム・プレイリストが表示されます。再生には、Sonosに登録済みのアカウントを使います。"
        }
    }
}

private struct CardButton: View {
    let title: String
    let symbol: String
    let tint: Color?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.bold))
                .minimumScaleFactor(0.8)
                .foregroundStyle(tint == nil ? .white : Theme.onAccent)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                .glassCapsule(tint)
        }
        .buttonStyle(.plain)
    }
}

/// Spotify のログイン（Client ID 未設定なら設定画面へ案内）
struct SpotifyLoginButton: View {
    @Environment(SpotifyService.self) private var spotify
    @Environment(SonosStore.self) private var store
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var showSettings = false

    var body: some View {
        CardButton(title: spotify.clientID.isEmpty ? "設定する" : "ログイン",
                   symbol: spotify.clientID.isEmpty ? "gearshape" : "person.crop.circle",
                   tint: Theme.accent) {
            if spotify.clientID.isEmpty {
                showSettings = true
            } else {
                Task {
                    do { try await spotify.login(using: webAuthenticationSession) } catch { store.show(error) }
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack { ServiceSettingsView(service: .spotify) }.sonosToast()
        }
    }
}

// MARK: - Link playback

/// 共有リンク（Apple Music / Spotify）を貼り付けて再生する
struct LinkPlaySheet: View {
    @Environment(SonosStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var preferred: StreamingService?
    /// 最初から入れておくリンク
    var initialText = ""

    @State private var text = ""
    @State private var preview: LinkPreview?
    @State private var loadingPreview = false

    private var parsed: ServiceContent? { ServiceLink.parse(text) }

    /// リンクの URL（spotify:track:… の形式は open.spotify.com の URL に直す）
    private var linkURL: URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), url.host != nil { return url }
        if let parsed, let url = parsed.service.adapter.webURL(for: parsed) { return url }
        return trimmed.components(separatedBy: .whitespacesAndNewlines)
            .first { $0.hasPrefix("http") }.flatMap(URL.init(string:))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://…", text: $text, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .lineLimit(1...4)
                    Button("クリップボードから貼り付け", systemImage: "doc.on.clipboard") {
                        if let string = UIPasteboard.general.string { text = string }
                    }
                } header: {
                    Text("共有リンク")
                } footer: {
                    Text(hint)
                }

                if let parsed, store.detectedSerials[parsed.service] == nil {
                    // Sonos 上のアカウント番号とトークンはお気に入りなどからしか分からない。
                    // 分からないまま再生すると Sonos に「アクセスを拒否しました」と断られるので、先に案内する
                    Section {
                        Label {
                            Text("Sonos上の\(parsed.service.displayName)のアカウントがまだ分かりません。このまま再生すると「アクセスを拒否しました」になることがあります。純正のSonosアプリで\(parsed.service.displayName)の曲を1つお気に入りに追加してから、Sonomiを開き直してください。")
                                .font(.footnote)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    }
                }
                if let parsed {
                    Section("再生する内容") {
                        // ジャケット写真と名前
                        VStack(spacing: 10) {
                            ArtworkView(url: preview?.artworkURL, cornerRadius: 12, seed: preview?.title ?? parsed.id)
                                .frame(width: 180, height: 180)
                                .overlay { if loadingPreview && preview == nil { ProgressView() } }
                                .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(preview?.title ?? (loadingPreview ? "読み込み中…" : "名前を取得できませんでした"))
                                    .font(.headline)
                                    .multilineTextAlignment(.center)
                                    .foregroundStyle(preview == nil ? Theme.textSecondary : .white)
                                if preview?.explicit == true { ExplicitBadge(font: .subheadline, color: Theme.textSecondary) }
                            }
                            HStack(spacing: 8) {
                                ServiceTag(service: parsed.service, size: 11)
                                Text(kindLabel(parsed.kind)).font(.caption).foregroundStyle(Theme.textSecondary)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        Button {
                            store.play(content(parsed))
                            dismiss()
                        } label: {
                            Label("再生", systemImage: "play.fill").font(.headline)
                        }
                        Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") {
                            store.enqueue(content(parsed), mode: .next)
                            dismiss()
                        }
                        Button("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward") {
                            store.enqueue(content(parsed), mode: .end)
                            dismiss()
                        }
                    }
                } else if !text.isEmpty {
                    Section {
                        Label("このリンクは読み取れませんでした", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
            .sheetBackground()
            .navigationTitle("リンクから再生")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
            }
            .onAppear {
                if text.isEmpty, !initialText.isEmpty { text = initialText }
                if text.isEmpty, let string = UIPasteboard.general.string, ServiceLink.parse(string) != nil {
                    text = string
                }
            }
            .task(id: parsed.map { "\($0.service.rawValue)|\($0.kind.rawValue)|\($0.id)" }) { await loadPreview() }
        }
        .sonosToast()
    }

    private var hint: String {
        if let service = parsed?.service ?? preferred {
            return "\(service.adapter.appName)で「共有 > リンクをコピー」を選び、ここに貼り付けてください。"
        }
        let names = StreamingService.allCases.map(\.displayName).joined(separator: "・")
        return "\(names) の共有リンクに対応しています。再生はSonosに登録済みの各サービスのアカウントで行われます。"
    }

    private func kindLabel(_ kind: ServiceContent.Kind) -> String {
        switch kind {
        case .track: return "曲"
        case .album: return "アルバム"
        case .playlist: return "プレイリスト"
        }
    }

    private func loadPreview() async {
        preview = nil
        guard let parsed, let url = linkURL else { return }
        loadingPreview = true
        let loaded = await LinkPreview.load(for: url, content: parsed)
        guard !Task.isCancelled else { return }
        loadingPreview = false
        preview = loaded
    }

    /// 再生する内容。名前が取れていれば、それを項目の名前として Sonos に渡す（取れなければサービス名のまま）
    private func content(_ parsed: ServiceContent) -> ServiceContent {
        var content = parsed
        if let name = preview?.title, !name.isEmpty { content.title = name }
        return content
    }
}

// MARK: - Library lists

/// ライブラリのプレイリスト／アルバムの一覧
struct CatalogListView: View {
    @Environment(\.layoutSizes) private var sizes
    let title: String
    let load: @MainActor () async -> [CatalogCollection]
    var problem: () -> String? = { nil }

    @State private var items: [CatalogCollection] = []
    @State private var loading = true
    @State private var attempt = 0

    var body: some View {
        // Group だと、行と格子が切り替わったときに下の .task がもう一度走る
        ZStack {
            if sizes.isWide {
                CoverGrid {
                    ForEach(items) { item in
                        CatalogTile(collection: item, fillsColumn: true)
                            .contextMenu { EnqueueMenu(content: item.content) }
                    }
                }
            } else {
                list
            }
        }
        .navigationTitle(title)
        .overlay {
            if loading {
                ProgressView()
            } else if items.isEmpty, let problem = problem() {
                LoadFailedView(title: "読み込めませんでした", message: problem) {
                    loading = true
                    attempt += 1
                }
            } else if items.isEmpty {
                ContentUnavailableView("項目がありません", systemImage: "music.note.list",
                                       description: Text("Apple Musicのライブラリに項目がないか、まだ同期されていません。"))
            }
        }
        .task(id: attempt) {
            items = await load()
            loading = false
        }
        .refreshable { items = await load() }
    }

    private var list: some View {
        List {
            ForEach(items) { item in
                NavigationLink(value: AppRoute.collection(item)) {
                    TrackRow(title: item.title, subtitle: item.subtitle, artworkURL: item.artworkURL)
                }
                .contextMenu { EnqueueMenu(content: item.content) }
            }
        }
        .listStyle(.plain)
        .inkBackground()
    }
}
