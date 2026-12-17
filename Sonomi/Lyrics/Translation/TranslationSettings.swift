import Foundation

/// 歌詞の翻訳の設定（オン・オフ、翻訳先の言語、API キー）
enum TranslationSettings {
    static let enabledKey = "lyricsTranslationEnabled"
    /// 翻訳先の言語。空なら端末の設定言語
    static let languageKey = "lyricsTranslationLanguage"
    private static let apiKeyName = "gemini.apiKey"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// 利用者が Google AI Studio で取得したキー（キーチェーンに保存）
    static var apiKey: String? {
        get { Keychain.read(apiKeyName).flatMap { $0.isEmpty ? nil : $0 } }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty { Keychain.delete(apiKeyName) } else { Keychain.save(trimmed, for: apiKeyName) }
        }
    }

    /// 選べる翻訳先の言語（BCP 47）
    static let languages = ["ja", "en", "ko", "zh-Hans", "zh-Hant", "es", "fr", "de", "it", "pt", "ru",
                            "th", "vi", "id"]

    /// 端末の設定言語（選べる言語のどれか。なければ英語）
    static var deviceLanguage: String {
        let preferred = Locale.Language(identifier: Locale.preferredLanguages.first ?? "en")
        let code = preferred.languageCode?.identifier ?? "en"
        if code == "zh" {
            return preferred.script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans"
        }
        return languages.contains(code) ? code : "en"
    }

    /// いま使う翻訳先の言語
    static var targetLanguage: String {
        let chosen = UserDefaults.standard.string(forKey: languageKey) ?? ""
        return languages.contains(chosen) ? chosen : deviceLanguage
    }

    /// 言語の表示名（端末の言語で）
    static func displayName(_ language: String) -> String {
        Locale.current.localizedString(forIdentifier: language) ?? language
    }

    /// いまの設定で使う翻訳エンジン。翻訳がオフ、または API キーが無ければ nil。
    /// ほかの会社のモデルを足すときは `LanguageModel` に合わせた型を作り、ここで選ぶ
    static var engine: LyricsTranslationEngine? {
        guard isEnabled, let apiKey else { return nil }
        return LyricsTranslationEngine(best: GeminiModel.best(apiKey: apiKey), backups: GeminiModel.fast(apiKey: apiKey))
    }
}
