import Foundation
import Testing
@testable import Sonomi

/// 端末どうしの翻訳の共有。共有フォルダ 1 つと、端末ごとの保存場所で、2 台の端末を再現する
struct SharedTranslationTests {
    private typealias Translation = LyricsTranslationEngine.Translation
    private let day: TimeInterval = 24 * 60 * 60

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func device(_ name: String, shares: Bool = true) -> LyricsDiskCache {
        let folder = shares ? SharedTranslationFolder(chosen: root.appendingPathComponent("iCloud"), device: name) : nil
        return LyricsDiskCache(directory: root.appendingPathComponent(name), sharedTranslations: { folder })
    }

    private func translation(_ text: String, best: Bool = true) -> Translation {
        Translation(lines: [0: text], model: "gemini", isBest: best)
    }

    @Test func anotherDeviceUsesTheSameTranslation() async {
        let phone = device("phone"), pad = device("pad")
        await phone.saveTranslation("song", translation("訳A"))
        #expect(await pad.loadTranslation("song") == translation("訳A"))
        #expect(await pad.loadTranslation("other") == nil)
        // 一度受け取った訳は、共有フォルダが使えないときにも出せる
        #expect(await device("pad", shares: false).loadTranslation("song") == translation("訳A"))
    }

    /// 2 台で別々に訳してしまっても、先に作ったほうにそろう
    @Test func separateTranslationsSettleOnTheEarlierOne() async {
        let phone = device("phone"), pad = device("pad")
        // pad は、共有が届く前に自分で訳した
        await phone.saveTranslation("song", translation("先"))
        let shown = await pad.saveTranslation("song", translation("後"))
        #expect(shown == translation("先"))
        #expect(await phone.loadTranslation("song") == translation("先"))
        #expect(await pad.loadTranslation("song") == translation("先"))
    }

    /// 予備のモデルの訳より、あとから届いた良いモデルの訳を使う
    @Test func betterTranslationWins() async {
        let phone = device("phone"), pad = device("pad")
        await phone.saveTranslation("song", translation("予備", best: false))
        await pad.saveTranslation("song", translation("良い"))
        #expect(await phone.loadTranslation("song") == translation("良い"))
        #expect(await pad.saveTranslation("song", translation("予備2", best: false)) == translation("良い"))
    }

    /// 「翻訳をやり直す」で作った訳は、ほかの端末でも前の訳と入れ替わる
    @Test func redoneTranslationReplacesTheOldOneEverywhere() async {
        let phone = device("phone"), pad = device("pad")
        await phone.saveTranslation("song", translation("前"))
        #expect(await pad.loadTranslation("song") == translation("前"))
        let revision = await pad.nextTranslationRevision("song")
        await pad.saveTranslation("song", translation("やり直し"), revision: revision)
        #expect(await phone.loadTranslation("song") == translation("やり直し"))
    }

    /// 共有を始める前に作った訳も、その曲を開かなくても共有される
    @Test func existingTranslationsAreSharedWhenSharingStarts() async {
        await device("phone", shares: false).saveTranslation("song", translation("前から"))
        await device("phone").shareSavedTranslations()
        #expect(await device("pad").loadTranslation("song") == translation("前から"))
    }

    /// 2 台目で、1 台目が作った中のフォルダのほうを選んでも、同じ場所を使う
    @Test func choosingTheInnerFolderMeansTheSamePlace() {
        let outer = SharedTranslationFolder(chosen: root, device: "a")
        #expect(SharedTranslationFolder(chosen: outer.directory, device: "b").directory.path == outer.directory.path)
    }

    /// 良いモデルの訳は 90 日使う。無料枠の回数を使って訳し直さないため
    @Test func bestTranslationsLastNinetyDays() {
        func isExpired(_ days: Double, best: Bool = true) -> Bool {
            SavedTranslation(translation: translation("訳", best: best), savedAt: Date() - days * day).isExpired
        }
        #expect(!isExpired(89))
        #expect(isExpired(91))
        #expect(!isExpired(2, best: false))
        #expect(isExpired(4, best: false))
    }

    /// 古いファイルの掃除で、まだ期限内の訳を消さない
    @Test func cleaningUpKeepsTranslationsThatHaveNotExpired() async throws {
        await device("phone", shares: false).saveTranslation("song", translation("訳"))
        let folder = root.appendingPathComponent("phone/TranslationsByLine")
        let file = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        func age(_ days: Double) throws {
            try FileManager.default.setAttributes([.modificationDate: Date() - days * day], ofItemAtPath: file.path)
        }
        // 掃除は、開き直してから最初に保存するときに行う
        try age(89)
        await device("phone", shares: false).saveTranslation("other", translation("別"))
        #expect(FileManager.default.fileExists(atPath: file.path))
        try age(91)
        await device("phone", shares: false).saveTranslation("other", translation("別"))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    /// 壊れたファイルや期限切れの訳は使わない
    @Test func brokenAndExpiredFilesAreIgnored() async throws {
        let folder = SharedTranslationFolder(chosen: root.appendingPathComponent("iCloud"), device: "phone")
        folder.publish(SavedTranslation(translation: translation("古い"), savedAt: Date() - 91 * day), id: "x")
        #expect(folder.load("x") == nil)
        try Data("壊れている".utf8).write(to: folder.directory.appendingPathComponent("y.phone.json"))
        #expect(folder.load("y") == nil)
        folder.removeExpired()
        #expect(!FileManager.default.fileExists(atPath: folder.directory.appendingPathComponent("x.phone.json").path))
    }
}
