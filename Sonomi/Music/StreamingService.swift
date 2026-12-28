import Foundation
import SwiftUI

/// Sonos に登録して使う音楽ストリーミングサービス
///
/// Sonos は各サービスを「サービスID（sid）」で区別し、サービスタイプは `sid * 256 + 7` になる。
enum StreamingService: String, CaseIterable, Identifiable, Codable, Sendable {
    case appleMusic
    case spotify

    var id: String { rawValue }

    /// サービスごとに違うこと（名前・色・ID の形・リンク・カタログの調べ方など）
    var adapter: any StreamingServiceAdapter {
        switch self {
        case .appleMusic: return AppleMusicAdapter()
        case .spotify: return SpotifyAdapter()
        }
    }

    var displayName: String { adapter.displayName }

    /// ラベル用の大文字表記
    var label: String { displayName.uppercased() }

    /// Sonos のサービスID
    var sonosServiceID: Int { adapter.sonosServiceID }

    /// Sonos のサービスタイプ（アカウント一覧・desc に出てくる番号）
    var sonosServiceType: Int { sonosServiceID * 256 + 7 }

    /// メタデータの desc に入れる既定値（実際のお気に入りから見つかればそちらを使う）
    var defaultDesc: String { "SA_RINCON\(sonosServiceType)_X_#Svc\(sonosServiceType)-0-Token" }

    /// サービスを見分けるための色（ロゴは使わず、色と名前だけで区別する）
    var tint: Color { adapter.tint }

    // MARK: Detection

    /// URI やメタデータからサービスを判定する
    static func detect(in text: String) -> StreamingService? {
        let lowered = text.lowercased()
        if let service = allCases.first(where: { $0.adapter.recognizes(lowered) }) { return service }
        for service in allCases {
            if lowered.contains("sid=\(service.sonosServiceID)&") || lowered.hasSuffix("sid=\(service.sonosServiceID)")
                || lowered.contains("sa_rincon\(service.sonosServiceType)_") {
                return service
            }
        }
        return nil
    }

    static func detect(_ item: DIDLItem) -> StreamingService? {
        if let uri = item.resURI, let service = detect(in: uri) { return service }
        if let resMD = item.resMD, let service = detect(in: resMD) { return service }
        if let desc = item.desc, let service = detect(in: desc) { return service }
        if let description = item.serviceDescription?.lowercased() {
            return allCases.first { description.contains($0.displayName.lowercased()) }
        }
        return nil
    }

    /// URIやメタデータに含まれるアカウント番号（sn=）
    func serial(in text: String) -> Int? {
        text.firstMatch("sid=\(sonosServiceID)[^\\s\"<]*?sn=(\\d+)").flatMap { Int($0) }
    }

    /// 実際に使われている desc（アカウントごとのトークン名）
    func desc(in text: String) -> String? {
        text.firstMatch("(SA_RINCON\(sonosServiceType)_[^<\"\\s&]*)")
    }
}

/// 再生中の音楽の取得元（ストリーミングサービスに加え、AirPlay のようにアプリの外から送られてくるもの）
enum PlaybackSource: Hashable, Sendable {
    case service(StreamingService)
    case airPlay

    var displayName: String {
        switch self {
        case .service(let service): return service.displayName
        case .airPlay: return "AirPlay"
        }
    }

    var label: String { displayName.uppercased() }

    var tint: Color {
        switch self {
        case .service(let service): return service.tint
        case .airPlay: return Color(white: 0.62)
        }
    }

    /// 丸の代わりに出すアイコン（SF Symbols）。サービスは丸だけで区別する
    var symbol: String? {
        switch self {
        case .service: return nil
        case .airPlay: return "airplay.audio"
        }
    }

    /// Sonos の再生 URI から判定する。
    /// AirPlay は `x-sonos-vli:RINCON_xxx:1,airplay:<id>` のような「仮想ライン入力」として届く
    static func detect(uri: String) -> PlaybackSource? {
        let lowered = uri.lowercased()
        if lowered.hasPrefix("x-sonos-vli:"), lowered.contains(",airplay:") { return .airPlay }
        return nil
    }
}

/// Sonos のアカウント情報（番号と desc）
struct ServiceAccount: Equatable, Sendable {
    var serial: Int
    var desc: String
}

/// サービスのカタログ上の曲・アルバム・プレイリスト
struct ServiceContent: Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case track, album, playlist }

    var service: StreamingService
    var kind: Kind
    /// サービス上のID
    var id: String
    var title: String

    static func song(_ service: StreamingService, id: String, title: String) -> ServiceContent {
        ServiceContent(service: service, kind: .track, id: id, title: title)
    }
    static func album(_ service: StreamingService, id: String, title: String) -> ServiceContent {
        ServiceContent(service: service, kind: .album, id: id, title: title)
    }
    static func playlist(_ service: StreamingService, id: String, title: String) -> ServiceContent {
        ServiceContent(service: service, kind: .playlist, id: id, title: title)
    }
}

/// ServiceContent から Sonos に渡す URI / メタデータの候補を作る（先頭から順に試す）
enum SonosServiceURI {
    typealias Candidate = (uri: String, metadata: String)

    static func candidates(for content: ServiceContent, account: ServiceAccount) -> [Candidate] {
        content.service.adapter.sonosCandidates(for: content, account: account)
    }

    static func metadata(_ id: String, parent: String, _ content: ServiceContent, _ upnpClass: String,
                         _ account: ServiceAccount) -> String {
        DIDL.metadata(id: id, parentID: parent, title: content.title, upnpClass: upnpClass,
                      desc: account.desc, isContainer: false)
    }

    static let trackClass = "object.item.audioItem.musicTrack"
    static let albumClass = "object.container.album.musicAlbum"
    static let playlistClass = "object.container.playlistContainer"
}

// MARK: - Share links

/// 各サービスの共有リンク（「リンクをコピー」で得られるURL）から再生対象を取り出す
enum ServiceLink {
    static func parse(_ text: String) -> ServiceContent? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) ?? firstURL(in: trimmed),
              let host = url.host?.lowercased() else {
            return StreamingService.allCases.lazy.compactMap { $0.adapter.content(inURI: trimmed) }.first
        }
        return StreamingService.allCases.first { $0.adapter.ownsLinks(on: host) }?.adapter.content(in: ServiceLinkParts(url))
    }

    /// 共有テキスト（「〇〇を聴こう https://...」など）の中からURLを探す
    private static func firstURL(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        return detector?.firstMatch(in: text, range: range)?.url
    }
}

/// 共有リンクを読むのに使う部分
struct ServiceLinkParts {
    /// 「/」で区切ったパス
    let path: [String]
    private let query: [URLQueryItem]

    init(_ url: URL) {
        path = url.pathComponents.filter { $0 != "/" }
        query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    }

    func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
}

// MARK: - Link preview

/// 共有リンクの曲・アルバム・プレイリストの名前とジャケット写真（「リンクから再生」の確認表示に使う）
struct LinkPreview: Equatable, Sendable {
    var title: String
    var artworkURL: URL?
    /// Explicit（E マーク）の曲・アルバムか（プレイリストは常に false）
    var explicit = false

    static func load(for url: URL, content: ServiceContent) async -> LinkPreview? {
        let adapter = content.service.adapter
        // Apple Music と同じく、プレイリストには E マークを付けない
        async let explicit = content.kind == .playlist ? false : adapter.isExplicit(content, link: url)
        var preview = await adapter.preview(of: url)
        preview?.explicit = await explicit
        return preview
    }
}
