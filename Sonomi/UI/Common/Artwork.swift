import CryptoKit
import SwiftUI
import UIKit

// MARK: - Image loading

actor ImageLoader {
    static let shared = ImageLoader()

    private let cache = NSCache<NSURL, UIImage>()
    private var inflight: [URL: Task<UIImage?, Never>] = [:]

    init() {
        cache.countLimit = 300
        // 高解像度のアートワーク（1200×1200 で約 5.8MB）も扱うので、枚数だけでなくメモリ量でも上限を設ける
        cache.totalCostLimit = 150 * 1024 * 1024
    }

    func removeAll() {
        cache.removeAllObjects()
        ArtworkDiskCache.removeAll()
    }

    func image(for url: URL) async -> UIImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        if let task = inflight[url] { return await task.value }
        // ファイルの読み書きと画像の展開で ImageLoader を止めないよう、別のタスクで行う
        let task = Task<UIImage?, Never>.detached(priority: .userInitiated) {
            if let data = ArtworkDiskCache.load(url), let image = UIImage(data: data) {
                return await image.byPreparingForDisplay() ?? image
            }
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode ?? 200 == 200,
                  let image = UIImage(data: data) else { return nil }
            ArtworkDiskCache.save(data, for: url)
            return await image.byPreparingForDisplay() ?? image
        }
        inflight[url] = task
        let image = await task.value
        inflight[url] = nil
        if let image {
            let pixels = (image.size.width * image.scale) * (image.size.height * image.scale)
            cache.setObject(image, forKey: url as NSURL, cost: Int(pixels) * 4)
        }
        return image
    }
}

// MARK: - Disk cache

/// アートワークを端末（Library/Caches/Artwork）に保存して、アプリを開き直しても通信せずに表示する。
///
/// - 保存するのは https の画像だけ。Sonos スピーカーが返す http の画像（/getaa）は、
///   同じ URL でも曲によって中身が変わることがあるので保存しない
/// - 30 日で期限切れにする（URL が同じまま画像が差し替わることへの備え）
/// - 合計 200MB を超えたら、最後に使った日時が古いものから 150MB まで消す
/// - Caches フォルダなので、端末の空きが少ないときは iOS が消すことがある
enum ArtworkDiskCache {
    private static let lifetime: TimeInterval = 30 * 24 * 60 * 60
    private static let maxBytes = 200 * 1024 * 1024
    private static let trimmedBytes = 150 * 1024 * 1024
    /// 何回保存するごとに合計サイズを確かめるか
    private static let trimInterval = 25
    nonisolated(unsafe) private static var savesSinceTrim = 0
    private static let lock = NSLock()

    static let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Artwork", isDirectory: true)
    }()

    private static func fileURL(for url: URL) -> URL? {
        guard url.scheme == "https" else { return nil }
        let hash = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hash)
    }

    static func load(_ url: URL) -> Data? {
        guard let file = fileURL(for: url),
              let created = (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate else { return nil }
        guard Date().timeIntervalSince(created) < lifetime else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        guard let data = try? Data(contentsOf: file) else { return nil }
        // 最後に使った日時（古いものから消すときの順番に使う）
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    static func save(_ data: Data, for url: URL) {
        guard let file = fileURL(for: url) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        lock.lock()
        savesSinceTrim += 1
        let shouldTrim = savesSinceTrim >= trimInterval
        if shouldTrim { savesSinceTrim = 0 }
        lock.unlock()
        if shouldTrim { trim() }
    }

    /// 合計が上限を超えていたら、最後に使った日時が古いものから消す
    static func trim() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
        else { return }
        var entries = files.compactMap { file -> (url: URL, size: Int, used: Date)? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
            return (file, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > maxBytes else { return }
        entries.sort { $0.used < $1.used }
        for entry in entries where total > trimmedBytes {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    /// 保存してある画像の合計サイズ（バイト）
    static func usage() -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}

// MARK: - Artwork view

struct ArtworkView: View {
    let url: URL?
    var cornerRadius: CGFloat = 8
    var placeholderSymbol = "music.note"
    /// アートワークがないときの生成カバーの元になる文字列（曲名・お気に入り名など）
    var seed: String?
    /// 丸く切り抜くとき（レコードのレーベルなど）は頭文字を中央に置く
    var circular = false

    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    GeneratedCover(seed: seed, symbol: placeholderSymbol, centered: circular)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.5)
            }
            .task(id: url) {
                guard let url else {
                    image = nil
                    return
                }
                let loaded = await ImageLoader.shared.image(for: url)
                withAnimation(.easeOut(duration: 0.25)) { image = loaded }
            }
    }
}

/// アートワークがない項目用のカバー。名前から色と模様を決めるので、同じ項目はいつも同じ見た目になる
struct GeneratedCover: View {
    let seed: String?
    let symbol: String
    var centered = false

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let hash = Self.stableHash(seed ?? "")
            let hue = Double(hash % 360) / 360
            let hue2 = (hue + 0.08 + Double((hash >> 9) % 18) / 100).truncatingRemainder(dividingBy: 1)
            ZStack {
                LinearGradient(
                    colors: [Color(hue: hue, saturation: 0.55, brightness: 0.42),
                             Color(hue: hue2, saturation: 0.65, brightness: 0.16)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay {
                        // 同心円の模様。枠からはみ出す分は切り取り、レイアウトの大きさに影響させない
                        ZStack {
                            ForEach(0..<5, id: \.self) { ring in
                                Circle()
                                    .stroke(.white.opacity(0.07), lineWidth: max(0.5, side * 0.006))
                                    .frame(width: side * (0.5 + CGFloat(ring) * 0.28), height: side * (0.5 + CGFloat(ring) * 0.28))
                                    .offset(x: side * 0.32, y: side * 0.32)
                            }
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                    }
                if let initial = Self.initial(of: seed) {
                    Text(initial)
                        .font(.system(size: side * 0.42, weight: .heavy))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(centered ? 0 : side * 0.1)
                        .frame(width: geometry.size.width, height: geometry.size.height,
                               alignment: centered ? .center : .topLeading)
                } else {
                    Image(systemName: symbol)
                        .resizable()
                        .scaledToFit()
                        .frame(width: side * 0.32)
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    private static func initial(of seed: String?) -> String? {
        guard let first = seed?.trimmingCharacters(in: .whitespaces).first else { return nil }
        return String(first).uppercased()
    }

    /// 起動ごとに変わらないハッシュ（FNV-1a）
    private static func stableHash(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }
}

// MARK: - Palette for the animated background

struct ArtworkPalette: Equatable {
    var colors: [Color]

    static let fallback = ArtworkPalette(colors: [
        Color(white: 0.22), Color(white: 0.18), Color(white: 0.24),
        Color(white: 0.16), Color(white: 0.20), Color(white: 0.14),
        Color(white: 0.12), Color(white: 0.17), Color(white: 0.11),
    ])

    static func load(from url: URL?) async -> ArtworkPalette {
        guard let url, let image = await ImageLoader.shared.image(for: url) else { return .fallback }
        return extract(from: image) ?? .fallback
    }

    /// 画像を3×3ブロックの平均色に縮約して、背景の灯りに使う9色にする
    static func extract(from image: UIImage) -> ArtworkPalette? {
        guard let cgImage = image.cgImage else { return nil }
        let size = 24
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        guard drawn else { return nil }

        let block = size / 3
        var colors: [Color] = []
        for row in 0..<3 {
            for column in 0..<3 {
                var r = 0.0, g = 0.0, b = 0.0
                for y in (row * block)..<((row + 1) * block) {
                    for x in (column * block)..<((column + 1) * block) {
                        let i = (y * size + x) * 4
                        r += Double(pixels[i]); g += Double(pixels[i + 1]); b += Double(pixels[i + 2])
                    }
                }
                let count = Double(block * block) * 255
                colors.append(adjusted(red: r / count, green: g / count, blue: b / count))
            }
        }
        return ArtworkPalette(colors: colors)
    }

    /// 白い文字が読めるように明るさを抑え、少し彩度を上げる
    private static func adjusted(red: Double, green: Double, blue: Double) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: red, green: green, blue: blue, alpha: 1).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        let s = min(1, saturation * 1.2)
        let v = min(0.62, max(0.16, brightness * 0.85))
        return Color(hue: hue, saturation: s, brightness: v)
    }
}

/// 再生画面の背景。アートワークの色でゆっくり動くメッシュグラデーション
struct AnimatedMeshBackground: View {
    let palette: ArtworkPalette
    var animate: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animate)) { context in
            let t = Float(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000))
            MeshGradient(width: 3, height: 3, points: Self.points(t), colors: palette.colors)
        }
        .overlay(Color.black.opacity(0.22))
        .animation(.easeInOut(duration: 1.2), value: palette)
    }

    private static func points(_ t: Float) -> [SIMD2<Float>] {
        let a = sin(t * 0.35) * 0.14
        let b = cos(t * 0.27) * 0.14
        let c = sin(t * 0.21 + 1.3) * 0.12
        let d = cos(t * 0.31 + 0.7) * 0.10
        return [
            SIMD2(0, 0), SIMD2(0.5 + a, 0), SIMD2(1, 0),
            SIMD2(0, 0.5 + b), SIMD2(0.5 + c, 0.5 + d), SIMD2(1, 0.5 - c),
            SIMD2(0, 1), SIMD2(0.5 - b, 1), SIMD2(1, 1),
        ]
    }
}
