import MusicKit
import SwiftUI

struct AppleMusicAlbumView: View {
    @Environment(SonosStore.self) private var store
    @Environment(AppleMusicService.self) private var music
    let album: Album

    @State private var tracks: [Track] = []
    @State private var phase = LoadPhase.loading
    @State private var attempt = 0
    @State private var badges: [AudioQuality.Badge] = []

    private var content: AppleMusicSonos.Content { .album(id: album.id.rawValue, title: album.title) }

    var body: some View {
        List {
            Section {
                AlbumHeader(
                    artworkURL: album.artwork?.url(width: 600, height: 600),
                    title: album.title,
                    subtitle: album.artistName,
                    artist: .artist(ofAlbum: album.id.rawValue, by: album.artistName, service: .appleMusic),
                    detail: [album.genreNames.first, album.releaseDate.map { "\(Calendar.current.component(.year, from: $0))年" }]
                        .compactMap { $0 }.joined(separator: " · ").nilIfEmpty,
                    badges: badges,
                    play: { store.playAppleMusic(content, shuffle: false) },
                    shuffle: { store.playAppleMusic(content, shuffle: true) })
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            Section {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    Button {
                        store.playAppleMusic(content, startIndex: index)
                    } label: {
                        TrackRow(title: track.title,
                                 subtitle: track.artistName == album.artistName ? nil : track.artistName,
                                 leadingNumber: track.trackNumber ?? index + 1,
                                 trailing: track.duration.map(TimeFormat.display))
                    }
                    .buttonStyle(.plain)
                    .rowMenu { songMenu(id: track.id.rawValue, title: track.title) }
                    .trackListRow(numbered: true)
                }
                if phase != .loaded || tracks.isEmpty {
                    TrackListStatus(phase: phase, isEmpty: tracks.isEmpty) { attempt += 1 }
                }
            } footer: {
                if !tracks.isEmpty {
                    Text("\(tracks.count)曲、\(TimeFormat.display(tracks.compactMap(\.duration).reduce(0, +)))")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.plain)
        .inkBackground(artwork: album.artwork?.url(width: 600, height: 600))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") { store.enqueueAppleMusic(content, mode: .next) }
                    Button("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward") { store.enqueueAppleMusic(content, mode: .end) }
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
            // 音質の問い合わせは曲の一覧と関係しないので、一覧を待つ間に送っておく（表示する順はこれまでどおり）
            async let traitsRequest = music.audioTraits(type: .albums, id: album.id.rawValue)
            do {
                tracks = try await album.with([.tracks]).tracks.map { Array($0) } ?? []
                phase = .loaded
            } catch {
                phase.fail(error)
            }
            let traits = Set(await traitsRequest)
            var found: [AudioQuality.Badge] = []
            if traits.contains("atmos") || traits.contains("dolby-atmos") { found.append(.dolbyAtmos) }
            if traits.contains("hi-res-lossless") { found.append(.hiResLossless) }
            else if traits.contains("lossless") { found.append(.lossless) }
            badges = found
        }
    }

    @ViewBuilder
    private func songMenu(id: String, title: String) -> some View {
        Button("この曲だけ再生", systemImage: "play") { store.playAppleMusic(.song(id: id, title: title)) }
        Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") { store.enqueueAppleMusic(.song(id: id, title: title), mode: .next) }
        Button("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward") { store.enqueueAppleMusic(.song(id: id, title: title), mode: .end) }
    }
}

struct AppleMusicPlaylistView: View {
    @Environment(SonosStore.self) private var store
    let playlist: Playlist

    @State private var tracks: [Track] = []
    @State private var phase = LoadPhase.loading
    @State private var attempt = 0

    private var content: AppleMusicSonos.Content { .playlist(id: playlist.id.rawValue, title: playlist.name) }
    private var playable: Bool { AppleMusicSonos.isCatalogPlaylistID(playlist.id.rawValue) }

    var body: some View {
        List {
            Section {
                AlbumHeader(
                    artworkURL: playlist.artwork?.url(width: 600, height: 600),
                    title: playlist.name,
                    subtitle: playlist.curatorName,
                    detail: playable ? nil : "このプレイリストはSonosから再生できません",
                    badges: [],
                    play: { store.playAppleMusic(content, shuffle: false) },
                    shuffle: { store.playAppleMusic(content, shuffle: true) })
                .disabled(!playable)
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            Section {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    Button {
                        if playable {
                            store.playAppleMusic(content, startIndex: index)
                        } else {
                            store.playAppleMusic(.song(id: track.id.rawValue, title: track.title))
                        }
                    } label: {
                        TrackRow(title: track.title, subtitle: track.artistName,
                                 artworkURL: track.artwork?.url(width: 120, height: 120),
                                 trailing: track.duration.map(TimeFormat.display), dense: true)
                    }
                    .buttonStyle(.plain)
                    .rowMenu {
                        Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") {
                            store.enqueueAppleMusic(.song(id: track.id.rawValue, title: track.title), mode: .next)
                        }
                        Button("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward") {
                            store.enqueueAppleMusic(.song(id: track.id.rawValue, title: track.title), mode: .end)
                        }
                        AlbumMenuItem(track: .appleMusic(id: track.id.rawValue, title: track.title, artist: track.artistName,
                                                         album: track.albumTitle, duration: track.duration))
                    }
                    .trackListRow(numbered: false)
                }
                if phase != .loaded || tracks.isEmpty {
                    TrackListStatus(phase: phase, isEmpty: tracks.isEmpty) { attempt += 1 }
                }
            }
        }
        .listStyle(.plain)
        .inkBackground(artwork: playlist.artwork?.url(width: 600, height: 600))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) {
            guard phase != .loaded else { return }
            phase = .loading
            do {
                tracks = try await playlist.with([.tracks]).tracks.map { Array($0) } ?? []
                phase = .loaded
            } catch {
                phase.fail(error)
            }
        }
    }
}

struct AppleMusicArtistView: View {
    let artist: Artist

    @State private var topSongs: [Song] = []
    @State private var albums: [Album] = []
    @State private var phase = LoadPhase.loading
    @State private var attempt = 0

    var body: some View {
        ArtistPage(artist: CatalogArtist(artist), songs: topSongs.map { CatalogTrack($0) },
                   albums: albums.map { .init(album: CatalogCollection($0), route: .appleAlbum($0)) },
                   phase: phase, retry: { attempt += 1 })
        .task(id: attempt) {
            guard phase != .loaded else { return }
            phase = .loading
            do {
                let detailed = try await artist.with([.topSongs, .albums])
                topSongs = detailed.topSongs.map { Array($0) } ?? []
                albums = detailed.albums.map { Array($0) } ?? []
                phase = .loaded
            } catch {
                phase.fail(error)
            }
        }
    }
}
