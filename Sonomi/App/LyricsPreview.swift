#if DEBUG
import SwiftUI

/// 開発用：スピーカーなしで歌詞の画面（取得・翻訳）を確かめる。
/// 起動引数 `-SonomiLyricsPreview "曲名|アーティスト|アルバム|秒数"` を付けて起動すると、その曲の歌詞を表示する。
/// リリースビルドには含まれない
struct LyricsPreviewRequest: Identifiable {
    let title: String
    let artist: String
    let album: String
    let duration: Double
    var id: String { "\(title)|\(artist)" }

    /// 歌詞を時間どおりに進める時計の起点（-SonomiLyricsPreviewStart <秒> で、その位置から進める）
    @MainActor static var clockStart: Date?

    static var fromLaunchArguments: LyricsPreviewRequest? {
        guard let value = UserDefaults.standard.string(forKey: "SonomiLyricsPreview") else { return nil }
        let parts = value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }
        return LyricsPreviewRequest(title: parts[0], artist: parts[1], album: parts.count > 2 ? parts[2] : "",
                                    duration: parts.count > 3 ? Double(parts[3]) ?? 0 : 0)
    }
}

struct LyricsPreviewView: View {
    let request: LyricsPreviewRequest
    @Environment(SonosStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(request.title) — \(request.artist)")
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.horizontal, 24)
                .padding(.top, 12)
            if request.title == "demo" {
                // 単語単位の表示を確かめるための、作り物の歌詞（実在の曲ではない）
                SyncedLyricsView(lines: Self.demoLines)
                    .padding(.horizontal, 24)
            } else {
                LyricsPanel()
                    .padding(.horizontal, 24)
            }
        }
        .background(Theme.ink.ignoresSafeArea())
        .task {
            if request.title == "demo" { LyricsPreviewRequest.clockStart = Date() }
            if UserDefaults.standard.object(forKey: "SonomiLyricsPreviewStart") != nil {
                let offset = UserDefaults.standard.double(forKey: "SonomiLyricsPreviewStart")
                LyricsPreviewRequest.clockStart = Date().addingTimeInterval(-offset)
            }
            if UserDefaults.standard.bool(forKey: "SonomiCompareTranslation") { compareTranslation() }
            if UserDefaults.standard.bool(forKey: "SonomiPrintLyrics") { printLookup() }
            store.lyrics.load(title: request.title, artist: request.artist, album: request.album,
                              duration: request.duration)
        }
    }
}
extension LyricsPreviewView {
    /// 開発用：-SonomiCompareTranslation YES で、歌詞を以前の頼み方（Flash-Lite のみ）と今の頼み方の両方で訳し、並べてコンソールに出す
    /// （端末に保存した訳は使わず、保存もしない）
    func compareTranslation() {
        Task { @MainActor in
            // 再生中の曲の歌詞に置き換わらないよう、歌詞は直接取る
            let (state, _) = await LyricsService.lookup(title: request.title, artist: request.artist,
                                                        album: request.album, duration: request.duration)
            guard case .synced(let lines) = state, let key = LyricsTranslator.apiKey else {
                print("[Compare] lyrics or API key unavailable"); return
            }
            let texts = lines.filter { !$0.isInterlude && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.map(\.text)
            let language = LyricsTranslator.targetLanguage
            let song = "\"\(request.title)\" by \(request.artist)"
            do {
                let old = try await LyricsTranslator.translate(
                    texts, to: language, apiKey: key,
                    options: .init(lineFlow: false, models: ["gemini-flash-lite-latest"]))
                let new = try await LyricsTranslator.translate(texts, to: language, apiKey: key, options: .init())
                print("[Compare] \(song) old=\(old.model) new=\(new.model)")
                for (index, text) in texts.enumerated() {
                    print("[Compare] \(index + 1). \(text)")
                    print("[Compare]    前: \(old.lines[index])")
                    print("[Compare]    新: \(new.lines[index])")
                }
                print("[Compare] done")
            } catch {
                print("[Compare] failed: \(error.localizedDescription)")
            }
        }
    }

    /// 開発用：-SonomiPrintLyrics YES で、保存した歌詞を使わずに歌詞を探し、取得元と最初・最後の行をコンソールに出す
    func printLookup() {
        Task { @MainActor in
            let (state, source) = await LyricsService.lookup(title: request.title, artist: request.artist,
                                                             album: request.album, duration: request.duration)
            guard case .synced(let lines) = state, let first = lines.first(where: { !$0.isInterlude }),
                  let last = lines.last else {
                print("[Lookup] \(request.title): \(state) \(source?.rawValue ?? "-")"); return
            }
            print(String(format: "[Lookup] %@: %@ first %.2f last %.2f %@", request.title, source?.rawValue ?? "-",
                         first.time, last.time, last.text))
        }
    }

    /// 単語ごとに時間を割り振った、確認用の歌詞（2 行目のあとに長い間奏を入れ、「•••」の出入りも確かめられるようにする）
    static var demoLines: [LyricLine] {
        let phrases: [[String]] = [
            ["Testing ", "the ", "karaoke ", "sweep ", "across ", "every ", "word"],
            ["こ", "れ", "は", "歌", "詞", "の", "表", "示", "の", "テ", "ス", "ト"],
            ["Slow ", "words ", "glide ", "smoothly"],
            ["ゆっくり ", "なめらかに ", "塗られて ", "いく"],
        ]
        var lines: [LyricLine] = []
        var time = 1.0
        for (index, phrase) in phrases.enumerated() {
            let step = index >= 2 ? 1.2 : 0.45
            let start = time
            let words = phrase.map { text -> LyricWord in
                defer { time += step }
                return LyricWord(start: time, end: time + step * 0.9, text: text)
            }
            lines.append(LyricLine(id: index, time: start, text: phrase.joined(), endTime: time, words: words))
            time += index == 1 ? 6 : 0.8
        }
        return LyricLine.finalize(lines)
    }
}
#endif
