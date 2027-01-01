import Foundation
import SwiftUI

/// 音楽サービスごとに違うことを、サービスごとに 1 つの型にまとめる。
///
/// サービスを足すときは、これに合う型を 1 つ書き、`StreamingService` に case を足して `adapter` で返す。
/// 画面のうち、つなぐカード（`ServiceConnectCard`）・設定（`ServiceSettingsView`）・検索（`SearchView`）は
/// サービスごとに中身が違うので、それぞれの `switch` に足す（足し忘れはコンパイルエラーになる）
protocol StreamingServiceAdapter: Sendable {
    // MARK: 表示

    var displayName: String { get }
    var tint: Color { get }
    /// 「共有 > リンクをコピー」をするアプリの名前
    var appName: String { get }

    // MARK: Sonos

    /// Sonos のサービスID
    var sonosServiceID: Int { get }
    /// サービスID（sid=）が入っていなくても、このサービスのものと分かる URI・メタデータか（`text` は小文字）
    func recognizes(_ text: String) -> Bool
    /// キューに入れるときの URI とメタデータの候補（先頭から順に試す）
    func sonosCandidates(for content: ServiceContent, account: ServiceAccount) -> [SonosServiceURI.Candidate]
    /// Sonos のキューに追加できず、ローカル API（`SonosLocalAPI.loadContent`）で再生するサービスでの、内容の ID。
    /// キューに追加できるサービスは nil
    func localAPIObjectID(of content: ServiceContent) -> String?
    /// Sonos が曲名をローマ字で返すので、日本語表記に置き換えるか
    var hasRomanizedNames: Bool { get }

    // MARK: ID

    /// 再生 URI、またはスピーカーから届く ID に入っている、カタログの曲 ID
    func songID(inURI uri: String, liveObjectID: String?) -> String?
    /// Apple のカタログで照合した曲のページから分かる曲 ID（Apple のカタログの ID を使わないサービスは nil）
    func songID(inCatalogPage url: URL) -> String?
    /// Sonos のお気に入りの URI（%エンコードを戻したもの）が指す、開いて曲を並べられるアルバム・プレイリスト
    func collection(inFavorite uri: String) -> (kind: ServiceContent.Kind, id: String)?

    // MARK: 共有リンク

    func ownsLinks(on host: String) -> Bool
    func content(in link: ServiceLinkParts) -> ServiceContent?
    /// `spotify:track:…` のような、URL ではない形
    func content(inURI text: String) -> ServiceContent?
    /// ID だけから作れる Web のリンク（国ごとにページが違うサービスは nil）
    func webURL(for content: ServiceContent) -> URL?
    /// 再生中の曲を共有するリンク。引数の意味は `TrackShareLink.url` と同じ
    func shareURL(songID: String, uri: String, catalogURL: URL?, region: String?) -> URL?
    /// メニューから共有するページ。`region` は Apple Music の国（"jp" など）。ほかの人が開けるページがなければ nil
    func sharePage(of content: ServiceContent, region: String) -> URL?
    /// リンク先の名前と画像
    func preview(of link: URL) async -> LinkPreview?
    /// Explicit（E マーク）の曲・アルバムか（プレイリストでは呼ばない）
    func isExplicit(_ content: ServiceContent, link: URL) async -> Bool

    // MARK: カタログ

    /// ログイン（連携）しているか
    @MainActor var isConnected: Bool { get }
    /// 設定に出す、ログインの状態
    @MainActor var connectionStatus: String { get }
    /// アルバムやアーティストを調べるのに、ログインがいるか
    var catalogNeedsConnection: Bool { get }
    /// アーティストのページを開けるアルバムか
    func hasArtistPage(albumID: String) -> Bool

    /// ページを開いてから調べ直す、名前・画像・音質。調べられなければ nil
    @MainActor func details(of collection: CatalogCollection) async -> CollectionDetails?
    /// アルバムのページの、曲の下に並べるもの。調べられなければ nil
    @MainActor func extras(ofAlbum album: CatalogCollection) async -> AlbumExtras?
    @MainActor func tracks(of collection: CatalogCollection) async throws -> [CatalogTrack]
    @MainActor func album(ofSong songID: String) async throws -> CatalogCollection
    @MainActor func artist(ofSong songID: String) async throws -> CatalogArtist
    @MainActor func artist(ofAlbum albumID: String) async throws -> CatalogArtist
    @MainActor func albums(of artist: CatalogArtist) async throws -> [CatalogCollection]
    @MainActor func topTracks(of artist: CatalogArtist) async -> [CatalogTrack]
}

/// 多くのサービスに当てはまる既定の動き
extension StreamingServiceAdapter {
    var appName: String { "\(displayName)アプリ" }
    var hasRomanizedNames: Bool { false }
    var catalogNeedsConnection: Bool { true }
    func recognizes(_ text: String) -> Bool { false }
    func localAPIObjectID(of content: ServiceContent) -> String? { nil }
    func songID(inCatalogPage url: URL) -> String? { nil }
    func content(inURI text: String) -> ServiceContent? { nil }
    func webURL(for content: ServiceContent) -> URL? { nil }
    func sharePage(of content: ServiceContent, region: String) -> URL? { content.id.isEmpty ? nil : webURL(for: content) }
    func hasArtistPage(albumID: String) -> Bool { true }
    @MainActor func details(of collection: CatalogCollection) async -> CollectionDetails? { nil }
    @MainActor func extras(ofAlbum album: CatalogCollection) async -> AlbumExtras? { nil }

    /// いま、アルバムやアーティストを調べられるか
    @MainActor var canBrowseCatalog: Bool { !catalogNeedsConnection || isConnected }
}

extension String {
    /// `marker` のあとの ID（「?」「&」「/」の手前まで）。大文字と小文字は区別しない
    func serviceID(after marker: String) -> String? {
        guard let range = range(of: marker, options: .caseInsensitive) else { return nil }
        let value = self[range.upperBound...].prefix { $0 != "?" && $0 != "&" && $0 != "/" }
        return value.isEmpty ? nil : String(value)
    }
}
