import Foundation

/// アプリとロック画面の表示（ウィジェット）で共有するフォルダ（App Group）に置く、ジャケット画像
enum SharedArtwork {
    /// App Group の ID。Config/Identifiers.xcconfig の値が、アプリとウィジェットの Info.plist に入る
    static let groupID = Bundle.main.object(forInfoDictionaryKey: "SonomiAppGroup") as? String ?? ""

    private static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)?
            .appendingPathComponent("Artwork", isDirectory: true)
    }

    /// ファイル名から、共有フォルダの中の場所
    static func url(for name: String) -> URL? {
        // 名前に「/」などが入っていたら読まない（フォルダの外を指さないように）
        guard !name.isEmpty, name == (name as NSString).lastPathComponent else { return nil }
        return folder?.appendingPathComponent(name)
    }

    /// 画像を保存して、そのファイル名を返す。古い画像は、新しいほうから `keep` 枚を残して消す
    static func save(_ data: Data, name: String, keep: Int = 4) -> String? {
        guard let folder, let url = url(for: name) else { return nil }
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            if !manager.fileExists(atPath: url.path) {
                try data.write(to: url, options: .atomic)
            }
            // 同じ画像を使い直したときも新しい扱いにする
            try? manager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        } catch {
            return nil
        }
        let files = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for old in sorted.dropFirst(keep) { try? manager.removeItem(at: old) }
        return name
    }
}
