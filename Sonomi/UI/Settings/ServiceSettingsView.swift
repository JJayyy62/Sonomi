import AuthenticationServices
import SwiftUI

/// サービスごとの設定（Sonos のアカウント番号、カタログ連携）
struct ServiceSettingsView: View {
    @Environment(SonosStore.self) private var store
    @Environment(AppleMusicService.self) private var music
    @Environment(SpotifyService.self) private var spotify
    @Environment(\.dismiss) private var dismiss
    let service: StreamingService

    @AppStorage private var serialOverride: Int

    init(service: StreamingService) {
        self.service = service
        _serialOverride = AppStorage(wrappedValue: 0, SonosStore.serialOverrideKey(service))
    }

    var body: some View {
        Form {
            catalogSection

            Section {
                LabeledContent("Sonosでの登録", value: store.linkedServices.contains(service) ? "検出済み" : "未検出")
                LabeledContent("アカウント番号", value: store.detectedSerials[service].map { "自動検出: \($0)" } ?? "未検出（1を使用）")
                Stepper(value: $serialOverride, in: 0...20) {
                    Text(serialOverride == 0 ? "手動指定: なし" : "手動指定: \(serialOverride)")
                }
            } header: {
                Text("Sonos")
            } footer: {
                Text("再生すると「アクセスを拒否」などと表示される場合は、アカウント番号を手動で指定してみてください（多くの場合 1〜5 のいずれか）。Sonosのお気に入りに\(service.displayName)の曲を1つ登録しておくと自動検出されます。")
            }
        }
        .sheetBackground()
        .navigationTitle(service.displayName)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var apiStatus: String {
        switch music.apiAvailable {
        case .some(true): return music.libraryProblem == nil ? "利用可能" : "利用可能（ライブラリ不可）"
        case .some(false): return "利用不可"
        case .none: return music.isAuthorized ? "未確認" : "未連携"
        }
    }

    @ViewBuilder
    private var catalogSection: some View {
        switch service {
        case .appleMusic:
            Section {
                LabeledContent("連携", value: music.isAuthorized ? "許可済み" : "未許可")
                if !music.isAuthorized {
                    Button("Apple Musicへのアクセスを許可") { Task { await music.requestAuthorization() } }
                }
                LabeledContent("Apple Music API", value: apiStatus)
                LabeledContent("検索", value: music.usesFallbackSearch ? "簡易検索（曲・アルバム・アーティスト）" : "Apple Music API")
                if let problem = music.apiProblem ?? music.libraryProblem {
                    Text(problem).font(.footnote).foregroundStyle(.orange)
                }
                Button("もう一度確認") {
                    Task {
                        _ = await music.libraryPlaylists()
                    }
                }
                .disabled(!music.isAuthorized)
            } header: {
                Text("検索・ライブラリ・おすすめ")
            } footer: {
                Text("ライブラリ（自分のプレイリスト・アルバム）、おすすめ、音質情報、プレイリストの検索には Apple Music API を使います。Apple Music API が使えないときも、曲・アルバム・アーティストは簡易検索（iTunes Search API）で探せます。")
            }
        case .spotify:
            Section {
                TextField("Client ID", text: Binding(get: { spotify.clientID }, set: { spotify.clientID = $0 }))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                LabeledContent("Redirect URI") {
                    Text(SpotifyService.redirectURI).font(.footnote.monospaced()).textSelection(.enabled)
                }
                Button("Redirect URIをコピー", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = SpotifyService.redirectURI
                }
                if spotify.isConnected {
                    LabeledContent("ログイン中", value: spotify.userName ?? "Spotify")
                    Button("ログアウト", role: .destructive) { spotify.logout() }
                } else {
                    SpotifyLoginRow()
                        .disabled(spotify.clientID.isEmpty)
                }
            } header: {
                Text("検索・ライブラリ（Spotify Web API）")
            } footer: {
                Text("developer.spotify.com のダッシュボードでアプリを作成し、Redirect URI に上の値を登録して、表示された Client ID を入力してください。共有リンクからの再生は Client ID なしで使えますが、最初に1回だけ、純正のSonosアプリでSpotifyの曲を1つお気に入りに追加しておく必要があります（Sonos上のSpotifyアカウントを見分けるために使います）。")
            }
        }
    }
}

private struct SpotifyLoginRow: View {
    @Environment(SpotifyService.self) private var spotify
    @Environment(SonosStore.self) private var store
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    var body: some View {
        Button("Spotifyにログイン", systemImage: "person.crop.circle") {
            Task {
                do { try await spotify.login(using: webAuthenticationSession) } catch { store.show(error) }
            }
        }
    }
}
