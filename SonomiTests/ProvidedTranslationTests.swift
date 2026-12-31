import Foundation
import Testing
@testable import Sonomi

/// LyricsDB に付いている Apple Music の訳（人が訳したもの）を、Gemini に頼まずに使う
struct ProvidedTranslationTests {
    private func line(_ id: Int, _ text: String, _ translation: String? = nil, language: String? = "ja") -> LyricLine {
        LyricLine(id: id, time: Double(id) * 4, text: text, endTime: Double(id) * 4 + 3, translation: translation,
                  translationLanguage: language)
    }

    private func applied(_ lines: [LyricLine], to language: String = "ja", isEnabled: Bool = true,
                         canTranslate: Bool = true) -> [String?] {
        ProvidedTranslation.applying(lines, to: language, isEnabled: isEnabled, canTranslate: canTranslate)
            .map(\.translation)
    }

    private let song = [("If you want to run away with me", "私と一緒に逃げたいなら"), ("I know a galaxy", "いい銀河を知ってる"),
                        ("And I can take you for a ride", "ドライブに連れていってあげる"), ("I had a premonition", "予感がしたの"),
                        ("That we fell into a rhythm", "二人のリズムが合うって")]

    // MARK: 読み取り

    /// LyricsDB の TTML は、訳と読みを行の中の span で返す。本文に混ぜない
    @Test func translationInsideTheLineIsNotPartOfTheLyrics() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><div>
          <p begin="41.679" end="43.923">
            <span begin="41.679" end="41.786">I </span>
            <span begin="41.786" end="41.939">need </span>
            <span begin="41.939" end="42.679">you</span>
            <span ttm:role="x-translation" xml:lang="ja">あなたが必要なの</span>
            <span ttm:role="x-roman" xml:lang="en-Kana">アイ ニード ユー</span>
            <span ttm:role="x-bg" begin="42.259" end="42.622">
              <span begin="42.259" end="42.622">(You)</span>
              <span ttm:role="x-translation" xml:lang="ja">あなたが</span>
            </span>
          </p>
        </div></body></tt>
        """
        guard case .synced(let lines) = LyricsDBClient.state(fromTTML: ttml) else { Issue.record("時刻付きではない"); return }
        let line = try #require(lines.first { !$0.isInterlude })
        #expect(line.text == "I need you")
        #expect(line.words.map(\.text) == ["I ", "need ", "you"])
        #expect(line.backgroundText == "(You)")
        #expect(line.translation == "あなたが必要なの")
        #expect(line.translationLanguage == "ja")
    }

    // MARK: どの訳を使うか

    private func layer(_ language: String = "ja", kind: String = "translation", source: String = "apple-music",
                       authorship: String = "human", preferred: Bool? = true) -> LyricsDBClient.Layer {
        .init(kind: kind, lang: language, source: source, authorship: authorship, preferred: preferred)
    }

    @Test func onlyTheHumanAppleMusicTranslationIsUsed() {
        #expect(LyricsDBClient.hasProvidedTranslation([layer("ko"), layer()], in: "ja"))
        #expect(!LyricsDBClient.hasProvidedTranslation([layer(authorship: "machine")], in: "ja"))
        #expect(!LyricsDBClient.hasProvidedTranslation([layer(source: "netease")], in: "ja"))
        #expect(!LyricsDBClient.hasProvidedTranslation([layer("ko")], in: "ja"))
        #expect(!LyricsDBClient.hasProvidedTranslation([layer(kind: "pronunciation")], in: "ja"))
        // 返ってくるのは preferred の訳なので、ほかの訳が選ばれているときは使わない
        #expect(!LyricsDBClient.hasProvidedTranslation([layer(preferred: false), layer(source: "qqmusic")], in: "ja"))
    }

    // MARK: 表示

    @Test func aCompleteTranslationIsShown() {
        let lines = song.enumerated().map { line($0.offset, $0.element.0, $0.element.1) }
        #expect(applied(lines) == song.map(\.1))
    }

    @Test func nothingIsShownWhenTranslationIsOffOrInAnotherLanguage() {
        let lines = song.enumerated().map { line($0.offset, $0.element.0, $0.element.1) }
        #expect(applied(lines, isEnabled: false).allSatisfy { $0 == nil })
        #expect(applied(lines, to: "ko").allSatisfy { $0 == nil })
    }

    /// 1、2 行だけ抜けているなら、その行は原文だけにする
    @Test func aFewMissingLinesAreLeftUntranslated() {
        var lines = song.enumerated().map { line($0.offset, $0.element.0, $0.element.1) }
        lines[1].translation = nil
        #expect(applied(lines).filter { $0 == nil }.count == 1)
    }

    @Test func aRepeatedLineGetsTheSameTranslation() {
        let lines = song.enumerated().map { line($0.offset, $0.element.0, $0.element.1) } + [line(5, "i know a  galaxy")]
        #expect(applied(lines).last == "いい銀河を知ってる")
    }

    /// 抜けが多ければ、全部を Gemini で訳す。訳せない設定なら、ある分だけでも出す
    @Test func aSparseTranslationIsReplacedWhenItCanBe() {
        let lines = song.enumerated().map { line($0.offset, $0.element.0, $0.offset < 2 ? $0.element.1 : nil) }
        #expect(applied(lines, canTranslate: true).allSatisfy { $0 == nil })
        #expect(applied(lines, canTranslate: false).filter { $0 != nil }.count == 2)
    }

    @Test func aTranslationIdenticalToTheLineIsNotRepeated() {
        let lines = song.enumerated().map { line($0.offset, $0.element.0, $0.element.1) } + [line(5, "La la la", "la la  la")]
        #expect(applied(lines).last == .some(nil))
    }

    /// 日本語の行が混ざる曲は、これまでどおり訳を付けない
    @Test func aSongAlreadyInTheLanguageIsNotTranslated() {
        let lines = [line(0, "愛してるって言って", "愛してるって言って！"), line(1, "Baby come back to me", "戻ってきて")]
        #expect(applied(lines).allSatisfy { $0 == nil })
    }
}

/// 訳の付いた歌詞の表示と、言語を変えたときの取り直し
@MainActor struct ProvidedTranslationStoreTests {
    private func store(_ outcome: @escaping @Sendable () -> LyricsService.Outcome) -> LyricsStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        return LyricsStore(disk: LyricsDiskCache(directory: folder), lookup: { _, _ in outcome() })
    }

    @Test func theProviderOfTheTranslationIsCredited() async throws {
        try #require(TranslationSettings.isEnabled)
        let language = TranslationSettings.targetLanguage
        // 翻訳先の言語で書かれた行は訳さないので、どの言語でも通る本文にする
        let text = language == "en" ? "夜に駆ける" : "I know a galaxy that is far away"
        let lines = [LyricLine(id: 0, time: 1, text: text, translation: "訳", translationLanguage: language)]
        let store = store { (.synced(lines), .lyricsDB, true) }
        store.load(SongQuery(title: "a", artist: "b"))
        for _ in 0..<100 where !store.hasSyncedLyrics { try await Task.sleep(for: .milliseconds(20)) }
        #expect(store.translationStatus == .provided(by: "Apple Music"))
        #expect(!store.canRetranslate)
    }

    /// 訳は言語ごとに取るので、言語が違えば別に保存する
    @Test func lyricsAreSavedForEachLanguage() {
        #expect(LyricsStore.diskKey("a", language: "ja") != LyricsStore.diskKey("a", language: "ko"))
    }
}
