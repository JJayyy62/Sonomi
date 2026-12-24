import Foundation

/// カタログや歌詞で曲を探すときの手がかり。再生中の曲・キューの曲・次に流れる曲のどれからでも作れる
struct SongQuery: Hashable, Sendable {
    var title: String
    var artist = ""
    /// アルバム名。分からなければ nil か空
    var album: String?
    /// 長さ（秒）。分からなければ 0
    var duration: Double = 0
    /// Apple Music のカタログの曲 ID。分かれば、名前ではなくこれで照合する
    var catalogSongID: String?
}

extension TrackInfo {
    var songQuery: SongQuery {
        SongQuery(title: title, artist: artist, album: album, duration: duration,
                  catalogSongID: AppleMusicSonos.catalogSongID(in: uri))
    }
}

extension DIDLItem {
    var songQuery: SongQuery {
        SongQuery(title: title, artist: artist ?? "", album: album, duration: durationSeconds ?? 0,
                  catalogSongID: resURI.flatMap(AppleMusicSonos.catalogSongID(in:)))
    }
}

extension SonosLiveConnection.Track {
    var songQuery: SongQuery {
        SongQuery(title: name, artist: artist ?? "", album: album, duration: Double(durationMillis ?? 0) / 1000,
                  catalogSongID: appleMusicSongID)
    }
}
