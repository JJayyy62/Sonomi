import UIKit

/// 共有メニューのショートカット「Sonomiで開く」から届くリンク（`sonomi://open?link=共有されたリンク`）
enum OpenLink {
    static func isOpenLink(_ url: URL) -> Bool { url.scheme == "sonomi" && url.host() == "open" }

    /// 共有されたもののページ。曲のページはないので、その曲が入っているアルバムにする。開けないリンクは nil
    static func route(for url: URL) -> AppRoute? {
        guard isOpenLink(url),
              let link = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "link" })?.value
        else { return nil }
        if let content = ServiceLink.parse(link) {
            return content.kind == .track ? .album(of: CatalogSong(service: content.service, id: content.id)) : .linked(content)
        }
        return AppleMusicAdapter().artistID(inLink: link).map { .linkedArtist(id: $0) }
    }
}

/// 共有メニューに「Sonomiで開く」を出すショートカット。作り方は docs/open-in-sonomi/make-shortcut.py
enum OpenLinkShortcut {
    /// ファイルの名前が、ショートカットの名前になる
    private static let name = "Sonomiで開く"

    /// ショートカット App に渡すファイル
    static func prepareFile() throws -> URL {
        guard let source = Bundle.main.url(forResource: "OpenInSonomi", withExtension: "shortcut") else {
            throw CocoaError(.fileNoSuchFile)
        }
        // appending(path:) は「で」を「て」と濁点に分けてしまい、名前で呼び出せないショートカットになる
        let folder = FileManager.default.temporaryDirectory
        guard let encoded = "\(name).shortcut".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let file = URL(string: encoded, relativeTo: folder)?.absoluteURL else { throw CocoaError(.fileNoSuchFile) }
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.copyItem(at: source, to: file)
        return file
    }

    /// ショートカット App の「ショートカットを追加」の画面を開く
    @MainActor static func add() async -> Bool {
        guard let file = try? prepareFile() else { return false }
        return await UIApplication.shared.open(file)
    }
}
