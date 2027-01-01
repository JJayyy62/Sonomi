import Foundation

/// Apple Music のライブラリの 1 件。カタログの ID とは別に、ライブラリの ID と追加日を持つ
struct LibraryEntry<Value: Hashable & Sendable>: Identifiable, Hashable, Sendable {
    /// ライブラリでの ID（l.・p.・r.・i. で始まる）
    let id: String
    var value: Value
    var dateAdded: String?
}

extension CatalogCollection {
    /// ライブラリに入れていない曲もあるときの、カタログのアルバム全体。すべて入れてあるか、曲数が分からなければ nil
    func fullAlbum(shownTracks count: Int) -> CatalogCollection? {
        guard let catalogID, let trackCount, trackCount > count else { return nil }
        var album = self
        album.serviceID = catalogID
        album.catalogID = nil
        return album
    }
}

/// 一覧の並べ替えと検索に使う値
protocol LibraryListable {
    var listTitle: String { get }
    var listArtist: String { get }
    var listAlbum: String { get }
    var listNumber: Int { get }
    var listDate: String { get }
}

extension CatalogCollection: LibraryListable {
    var listTitle: String { title }
    var listArtist: String { subtitle }
    var listAlbum: String { "" }
    var listNumber: Int { 0 }
    var listDate: String { releaseDate ?? "" }
}

extension CatalogArtist: LibraryListable {
    var listTitle: String { name }
    var listArtist: String { "" }
    var listAlbum: String { "" }
    var listNumber: Int { 0 }
    var listDate: String { "" }
}

extension CatalogTrack: LibraryListable {
    var listTitle: String { title }
    var listArtist: String { artist }
    var listAlbum: String { album ?? "" }
    var listNumber: Int { number ?? 0 }
    var listDate: String { releaseDate ?? "" }
}

/// ライブラリの一覧の並び順
enum LibraryOrder: String, Sendable {
    case title, dateAdded, artist, album, year

    var label: String {
        switch self {
        case .title: "タイトル順"
        case .dateAdded: "追加日"
        case .artist: "アーティスト"
        case .album: "アルバム"
        case .year: "年"
        }
    }

    private struct Key {
        var date = ""
        var names: [ReadingKey] = []
        var released = ""
        var number = 0
    }

    func sort<Value: LibraryListable>(_ entries: [LibraryEntry<Value>]) -> [LibraryEntry<Value>] {
        let keyed = entries.map { entry -> (entry: LibraryEntry<Value>, key: Key) in
            let value = entry.value
            let title = ReadingKey(value.listTitle)
            let key = switch self {
            case .title: Key(names: [title, ReadingKey(value.listArtist)])
            case .dateAdded: Key(date: entry.dateAdded ?? "", names: [title])
            case .year: Key(date: value.listDate, names: [title])
            case .artist: Key(names: [ReadingKey(value.listArtist), ReadingKey(value.listAlbum)],
                              // 曲はアルバムの中の順、アルバムは古い順
                              released: value.listAlbum.isEmpty ? value.listDate : "", number: value.listNumber)
            case .album: Key(names: [ReadingKey(value.listAlbum)], number: value.listNumber)
            }
            return (entry, key)
        }
        return keyed.sorted { a, b in
            // 日付は新しい順。分からないもの（空）は最後になる
            if a.key.date != b.key.date { return a.key.date > b.key.date }
            for (x, y) in zip(a.key.names, b.key.names) where x != y { return x < y }
            if a.key.released != b.key.released { return a.key.released < b.key.released }
            return a.key.number < b.key.number
        }.map(\.entry)
    }
}

/// 名前を読みで並べるための値。かな（漢字は読みに直す）→ 英字 → 数字や記号の順にする
struct ReadingKey: Comparable {
    private let group: Int
    private let reading: String

    init(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        guard let first = plain.unicodeScalars.first else {
            group = 3
            reading = ""
            return
        }
        if first.isASCII {
            group = first.properties.isAlphabetic ? 1 : 2
            reading = plain
        } else {
            group = first.properties.isAlphabetic ? 0 : 2
            reading = Self.hiragana(name)
        }
    }

    static func < (a: ReadingKey, b: ReadingKey) -> Bool {
        if a.group != b.group { return a.group < b.group }
        return a.reading.compare(b.reading, options: [.numeric, .caseInsensitive], locale: Locale(identifier: "ja")) == .orderedAscending
    }

    /// 端末の辞書で、漢字を読みに直す
    private static func hiragana(_ name: String) -> String {
        let text = name as CFString
        let tokenizer = CFStringTokenizerCreate(nil, text, CFRange(location: 0, length: CFStringGetLength(text)),
                                                kCFStringTokenizerUnitWordBoundary, Locale(identifier: "ja") as CFLocale)
        var result = ""
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let word = (name as NSString).substring(with: NSRange(location: range.location, length: range.length))
            let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String
            // かなだけの語は、ローマ字を通さずそのまま使う
            let isKana = word.unicodeScalars.allSatisfy { (0x3041...0x30FF).contains($0.value) }
            let read = isKana ? word : latin?.applyingTransform(.latinToHiragana, reverse: false) ?? word
            result += read.applyingTransform(.hiraganaToKatakana, reverse: true) ?? read
        }
        return result.isEmpty ? name : result
    }
}

extension Array {
    /// 題名・アーティスト・アルバムのどれかに `text` を含むもの。空ならすべて
    func matching<Value: LibraryListable>(_ text: String) -> [Element] where Element == LibraryEntry<Value> {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return self }
        return filter { entry in
            [entry.value.listTitle, entry.value.listArtist, entry.value.listAlbum].contains { $0.localizedStandardContains(text) }
        }
    }
}
