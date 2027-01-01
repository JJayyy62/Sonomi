import SwiftUI

/// アーティストのページ。Apple Music（iPhone と iPad の画面写真、2026-12-29）に合わせる。
///
/// - iPhone: 写真を画面の上いっぱいに出して背景の色に溶かし、名前、最新リリース、トップソングを縦に並べる
/// - iPad の広い画面: 丸い写真の下に、最新リリースと、横に流れるトップソングを並べる
struct ArtistPage: View {
    struct Release: Identifiable, Hashable {
        let album: CatalogCollection
        let route: AppRoute
        var id: String { album.id }
    }

    @Environment(\.layoutSizes) private var sizes
    let artist: CatalogArtist
    let songs: [CatalogTrack]
    let albums: [Release]
    let phase: LoadPhase
    let retry: () -> Void

    @State private var palette = ArtworkPalette.fallback
    @State private var photo: URL?
    /// Apple Music が決めた、写真の背景色
    @State private var photoColor: String?

    private var latest: Release? {
        let newest = albums.map(\.album).latestRelease
        return albums.first { $0.id == newest?.id }
    }

    /// 写真を出せないときは、名前から作ったカバーと同じ色にする
    private var color: Color {
        ArtworkPalette.pageColor(hex: photoColor)
            ?? (palette == .fallback ? GeneratedCover.color(for: artist.name) : palette.pageColor)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if sizes.isWide { wideTop } else { compactTop }
                status
                shelf("アルバム", releases(where: { !$0.isSingleOrEP }))
                shelf("シングル＆EP", releases(where: \.isSingleOrEP))
            }
            .padding(.bottom, 24)
        }
        .ignoresSafeArea(edges: sizes.isWide ? [] : .top)
        .background {
            if sizes.isWide {
                AnimatedMeshBackground(palette: palette, animate: false).ignoresSafeArea()
            } else {
                color.ignoresSafeArea()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task(id: artist.id) {
            let found = await ArtistPhotos.shared.photo(for: artist)
            photo = found?.url
            photoColor = found?.color
            palette = await ArtworkPalette.load(from: photo)
        }
    }

    /// 名前の下に出す、曲とアルバムの読み込み中・失敗・空の表示。先に曲だけ分かっていれば、曲は残す
    @ViewBuilder
    private var status: some View {
        switch phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 32)
        case .failed(let failure):
            LoadFailedView(title: songs.isEmpty ? "曲とアルバムを読み込めませんでした" : "アルバムを読み込めませんでした",
                           message: failure.message, retry: retry)
        case .loaded:
            if songs.isEmpty, albums.isEmpty {
                Text("曲とアルバムがありません")
                    .foregroundStyle(Theme.playerSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
            }
        }
    }

    private var name: some View {
        Text(artist.name)
            .font(.largeTitle.bold())
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: iPhone

    @ViewBuilder
    private var compactTop: some View {
        ArtworkView(url: photo?.appleArtwork(side: 1200), cornerRadius: 0, placeholderSymbol: "music.mic",
                    seed: artist.name, circular: true)
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity)
            // 下へ引っぱったとき、上に隙間を作らず写真を伸ばす
            .visualEffect { photo, proxy in
                let pulled = max(0, proxy.frame(in: .scrollView).minY)
                return photo.scaleEffect(1 + pulled / max(1, proxy.size.height), anchor: .bottom)
            }
            .overlay {
                LinearGradient(stops: [.init(color: color.opacity(0), location: 0.5),
                                       .init(color: color.opacity(0.75), location: 0.85),
                                       .init(color: color, location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) { name.padding(.horizontal, 48).padding(.bottom, 8) }
            .accessibilityElement(children: .contain)

        if let latest {
            NavigationLink(value: latest.route) {
                releaseLabel(latest.album, side: 96)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
            }
            .buttonStyle(PressableStyle())
            .catalogMenu(latest.album.content)
            .accessibilityHint("最新リリース")
            .padding(.horizontal, sizes.pageMargin)
        }

        if !songs.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                songsTitle
                VStack(spacing: 8) {
                    ForEach(Array(songs.prefix(5).enumerated()), id: \.element.id) { index, song in
                        songRow(song, separated: index < min(songs.count, 5) - 1)
                    }
                }
            }
            .padding(.horizontal, sizes.pageMargin)
        }
    }

    // MARK: iPad

    @ViewBuilder
    private var wideTop: some View {
        VStack(spacing: 24) {
            ArtistPhoto(artist: artist, size: sizes.artistPhoto)
                .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
            name
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, sizes.pageMargin)
        .padding(.top, 32)
        .padding(.bottom, 16)

        if latest != nil || !songs.isEmpty {
            HStack(alignment: .top, spacing: 0) {
                if let latest { wideLatestRelease(latest) }
                if !songs.isEmpty { wideTopSongs }
            }
        }
    }

    private func wideLatestRelease(_ release: Release) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfTitle(title: "最新リリース")
            NavigationLink(value: release.route) {
                releaseLabel(release.album, side: 160).frame(width: 304, alignment: .leading)
            }
            .buttonStyle(PressableStyle())
            .catalogMenu(release.album.content)
        }
        .padding(.leading, sizes.pageMargin)
        .padding(.trailing, 20)
    }

    private var wideTopSongs: some View {
        let shelf = songs.prefix(15)
        return VStack(alignment: .leading, spacing: 12) {
            songsTitle.padding(.leading, latest == nil ? sizes.pageMargin : 12)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: Array(repeating: GridItem(.fixed(48), spacing: 8), count: 3), spacing: 20) {
                    ForEach(Array(shelf.enumerated()), id: \.element.id) { index, song in
                        // 列のいちばん下の曲には線を引かない
                        songRow(song, separated: index % 3 < 2 && index < shelf.count - 1).frame(width: 317)
                    }
                }
                .padding(.leading, latest == nil ? sizes.pageMargin : 12)
                .padding(.trailing, sizes.pageMargin)
            }
            .frame(height: 160)
        }
    }

    // MARK: 共通

    /// 並べた 5 曲より多くあるときは、見出しからすべての曲を開ける
    private var songsTitle: some View {
        ShelfTitle(title: "トップソング", route: songs.count > 5 ? .topSongs(songs) : nil)
    }

    private func releaseLabel(_ album: CatalogCollection, side: CGFloat) -> some View {
        HStack(spacing: sizes.isWide ? 16 : 12) {
            ArtworkView(url: album.artworkURL, cornerRadius: 10, seed: album.title)
                .frame(width: side, height: side)
            VStack(alignment: .leading, spacing: 3) {
                if let date = album.releaseDate {
                    Text(date.releaseDateText).font(.caption).foregroundStyle(Theme.playerSecondary)
                }
                Text(album.title)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .lineLimit(sizes.isWide ? 4 : 2)
                if let count = album.trackCount {
                    Text("\(count)曲").font(.caption).foregroundStyle(Theme.playerSecondary)
                }
            }
        }
        .contentShape(Rectangle())
    }

    private func songRow(_ song: CatalogTrack, separated: Bool) -> some View {
        TopSongRow(song: song)
            .overlay(alignment: .bottom) {
                if separated {
                    Rectangle().fill(.white.opacity(0.2)).frame(height: 0.5).padding(.leading, 60).offset(y: 4)
                }
            }
    }

    private func releases(where matches: (CatalogCollection) -> Bool) -> [Release] {
        albums.filter { matches($0.album) }.sorted { CatalogCollection.newestFirst($0.album, $1.album) }
    }

    @ViewBuilder
    private func shelf(_ title: String, _ releases: [Release]) -> some View {
        if !releases.isEmpty { ReleaseShelf(title: title, releases: releases) }
    }
}

/// アルバムの横に流れる棚。アーティストとアルバムのページで使う。10 枚より多ければ、見出しからすべての一覧を開ける
struct ReleaseShelf: View {
    @Environment(\.layoutSizes) private var sizes
    let title: String
    let releases: [ArtistPage.Release]

    var body: some View {
        Shelf(title: title, route: releases.count > 10 ? .releases(title: title, releases) : nil) {
            ForEach(releases) { ReleaseTile(release: $0, side: sizes.artistShelf.tile) }
        }
        .environment(\.layoutSizes, sizes.artistShelf)
    }
}

/// アーティストのページのアルバム。`side` が nil なら `CoverGrid` の列の幅いっぱいにする
private struct ReleaseTile: View {
    let release: ArtistPage.Release
    var side: CGFloat?

    var body: some View {
        NavigationLink(value: release.route) {
            CoverLabel(title: release.album.title,
                       subtitle: release.album.releaseDate?.releaseYearText ?? release.album.detail,
                       artworkURL: release.album.artworkURL, side: side)
        }
        .buttonStyle(PressableStyle())
        .catalogMenu(release.album.content)
    }
}

/// 「アルバム」「シングル＆EP」の見出しから開く、すべての一覧
struct ReleasesView: View {
    @Environment(\.layoutSizes) private var sizes
    let title: String
    let releases: [ArtistPage.Release]

    var body: some View {
        CoverGrid { ForEach(releases) { ReleaseTile(release: $0) } }
        .environment(\.layoutSizes, sizes.artistShelf)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 「トップソング」の見出しから開く、すべての一覧
struct TopSongsView: View {
    let songs: [CatalogTrack]

    var body: some View {
        List(songs) { TopSongRow(song: $0).trackListRow(numbered: false) }
            .listStyle(.plain)
            .inkBackground()
            .navigationTitle("トップソング")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// トップソングの行
private struct TopSongRow: View {
    @Environment(SonosStore.self) private var store
    let song: CatalogTrack

    var body: some View {
        Button { store.play(song.content) } label: {
            TrackRow(title: song.title,
                     subtitle: [song.album, song.releaseDate?.releaseYearText].compactMap { $0 }.joined(separator: " · "),
                     artworkURL: song.artworkURL, explicit: song.explicit, dense: true)
        }
        .buttonStyle(.plain)
        .trackRowMenu(song, current: .artist)
    }
}
