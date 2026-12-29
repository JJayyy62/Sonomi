import SwiftUI

/// 設定の目次。項目は種類ごとのページ（SettingsPages.swift）に分ける
struct SettingsView: View {
    @Environment(SonosStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    row("スピーカーとサウンド", symbol: "hifispeaker", value: store.connectionLabel) { SpeakerSettingsPage() }
                    row("再生と操作", symbol: "playpause") { PlaybackSettingsPage() }
                    row("歌詞と翻訳", symbol: "quote.bubble") { LyricsSettingsPage() }
                    row("音楽サービス", symbol: "music.note") { ServicesSettingsPage() }
                    row("キャッシュと情報", symbol: "info.circle") { AboutSettingsPage() }
                } footer: {
                    Text("Sonosの初期設定、アップデート、音楽サービスの追加は、純正のSonosアプリで行ってください。")
                }
            }
            .sheetBackground()
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
        }
        .sonosToast()
    }

    private func row(_ title: String, symbol: String, value: String? = nil,
                     @ViewBuilder destination: () -> some View) -> some View {
        NavigationLink(destination: destination()) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let value { Text(value).font(.subheadline).foregroundStyle(.secondary) }
                }
            } icon: {
                Image(systemName: symbol).foregroundStyle(.white)
            }
            .padding(.vertical, 4)
        }
    }
}

extension SonosStore {
    var connectionLabel: String {
        switch connection {
        case .connected: return "接続済み（\(allSpeakers.count)ルーム）"
        case .searching: return "検索中…"
        case .unreachable: return "応答なし"
        }
    }
}
