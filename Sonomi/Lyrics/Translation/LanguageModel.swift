import Foundation

/// 決まった形の JSON を書かせる依頼（どの会社のモデルにも共通する形）
struct ModelRequest: Sendable {
    /// 役割と決まりごと（曲によらず同じ）
    var instructions: String
    /// 曲ごとの内容
    var input: String
    /// 返事の形
    var output: OutputShape
    /// 返事の長さの上限（トークン。考える分も含む）。同じ文を繰り返して終わらなくなっても止まるように付ける
    var maxOutputTokens: Int

    /// 返事の JSON の形。`fields` は書かせる順（先に書いたものを踏まえて、あとのものを書く）
    indirect enum OutputShape: Sendable, Hashable {
        case string(String)
        case integer(String)
        case array(OutputShape, String)
        case object([Field], String)

        struct Field: Sendable, Hashable {
            let name: String
            let shape: OutputShape
        }
    }
}

struct ModelReply: Sendable {
    var text: String
    /// 実際に答えたモデルの名前
    var model: String
}

/// 文章を書くモデル。翻訳エンジンはこれだけを通してモデルを使い、どの会社の API かは知らない
protocol LanguageModel: Sendable {
    func reply(to request: ModelRequest) async throws -> ModelReply
}

enum TranslationError: LocalizedError, Equatable {
    case invalidKey
    /// 1 日の上限に達した
    case quota
    /// 短い間に頼みすぎた（1 分あたりの上限）。少し待てば通る
    case rateLimited
    case busy
    case timedOut
    /// モデルが廃止された、またはこのキーでは使えない
    case modelUnavailable
    /// モデルが内容を理由に答えなかった
    case declined
    case badResponse
    case offline
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .invalidKey: "Gemini の API キーが正しくありません"
        case .quota:
            "Gemini の無料枠の 1 日の上限に達しました。\(GeminiQuota.nextReset(after: Date()).formatted(date: .omitted, time: .shortened)) ごろに回復します"
        case .rateLimited: "Gemini への依頼が続きすぎました。少し待ってからもう一度試します"
        case .timedOut: "Gemini の返事が遅すぎました。歌詞を開き直すともう一度試します"
        case .busy: "Gemini が混み合っています。歌詞を開き直すともう一度試します"
        case .modelUnavailable: "使える Gemini のモデルが見つかりませんでした。API キーを確認してください"
        case .declined: "Gemini がこの歌詞の翻訳を断りました"
        case .badResponse: "翻訳を読み取れませんでした"
        case .offline: "通信できませんでした"
        case .server(let status): "Gemini からエラーが返りました（\(status)）"
        }
    }

    /// 少し待てば通りそうか
    var isTemporary: Bool { self == .busy || self == .timedOut || self == .rateLimited }

    /// 別のモデルなら答えられるかもしれないか（キーの誤りや通信の問題は、モデルを替えても変わらない）
    var isWorthAnotherModel: Bool {
        switch self {
        case .invalidKey, .offline: false
        default: true
        }
    }
}
