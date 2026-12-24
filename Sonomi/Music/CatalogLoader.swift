import Foundation

/// サービスごとの「アルバム／プレイリストの曲一覧」「アーティストの曲・アルバム」の取得先を振り分ける
@MainActor
enum CatalogLoader {
    static func tracks(of collection: CatalogCollection) async throws -> [CatalogTrack] {
        switch collection.service {
        case .spotify:
            return try await SpotifyService.shared.tracks(of: collection)
        case .appleMusic:
            switch collection.kind {
            case .album where collection.serviceID.hasPrefix("l."):
                // ライブラリのアルバムは、端末のミュージックライブラリから読む
                return try await AppleMusicService.shared.deviceLibraryAlbumTracks(id: collection.serviceID,
                                                                                   name: collection.title)
            case .album: return try await ITunesCatalog.albumTracks(collection.serviceID)
            case .playlist where collection.serviceID.hasPrefix("p."):
                // Apple Music API（開発者トークンが必要）が使えなければ、端末のライブラリから読む
                if AppleMusicService.shared.apiAvailable != false,
                   let tracks = try? await AppleMusicService.shared.libraryPlaylistTracks(collection.serviceID),
                   !tracks.isEmpty {
                    return tracks
                }
                return try await AppleMusicService.shared.deviceLibraryPlaylistTracks(id: collection.serviceID,
                                                                                      name: collection.title)
            default: return []
            }
        }
    }

    static func album(of song: CatalogSong) async throws -> CatalogCollection {
        switch song.service {
        case .spotify: return try await SpotifyService.shared.album(ofTrack: song.id)
        case .appleMusic: return try await ITunesCatalog.album(ofSong: song.id)
        }
    }

    static func artist(of song: CatalogSong) async throws -> CatalogArtist {
        switch song.service {
        case .spotify: return try await SpotifyService.shared.artist(ofTrack: song.id)
        case .appleMusic: return try await ITunesCatalog.artist(ofSongOrAlbum: song.id)
        }
    }

    static func artist(ofAlbum albumID: String, service: StreamingService) async throws -> CatalogArtist {
        switch service {
        case .spotify: return try await SpotifyService.shared.artist(ofAlbum: albumID)
        case .appleMusic: return try await ITunesCatalog.artist(ofSongOrAlbum: albumID)
        }
    }

    static func artistAlbums(_ artist: CatalogArtist) async throws -> [CatalogCollection] {
        switch artist.service {
        case .spotify: return try await SpotifyService.shared.artistAlbums(artist)
        case .appleMusic: return try await ITunesCatalog.artistAlbums(artist.serviceID)
        }
    }

    static func artistTopTracks(_ artist: CatalogArtist) async -> [CatalogTrack] {
        switch artist.service {
        case .spotify: return await SpotifyService.shared.artistTopTracks(artist)
        case .appleMusic: return await ITunesCatalog.artistSongs(artist.serviceID)
        }
    }
}
