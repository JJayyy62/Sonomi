import SwiftUI

/// スピーカーの接続と、スピーカーごとの音の設定
struct SpeakerSettingsPage: View {
    @Environment(SonosStore.self) private var store
    @State private var manualHost = ""

    var body: some View {
        Form {
            Section("接続") {
                LabeledContent("状態", value: store.connectionLabel)
                Button("スピーカーを再検索") { store.rediscover() }
            }
            if !store.allSpeakers.isEmpty {
                Section {
                    ForEach(store.allSpeakers) { speaker in
                        NavigationLink { SoundSettingsView(speaker: speaker) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(speaker.roomName)
                                Text(speaker.host).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("サウンド")
                } footer: {
                    Text("EQ、ステレオバランスなどを、スピーカーごとに設定します。")
                }
            }
            Section {
                HStack {
                    TextField("例: 192.168.1.20", text: $manualHost)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("IPアドレス")
                    Button("追加") {
                        Task {
                            if await store.addManualHost(manualHost) { manualHost = "" }
                        }
                    }
                    .disabled(manualHost.isEmpty)
                }
            } header: {
                Text("IPアドレスで追加")
            } footer: {
                Text("自動で見つからないスピーカーだけ、追加してください。")
            }
        }
        .sheetBackground()
        .navigationTitle("スピーカーとサウンド")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 再生のしかたと、アプリ・ロック画面での操作
struct PlaybackSettingsPage: View {
    @Environment(SonosStore.self) private var store
    @AppStorage(RotationVolumeController.enabledKey) private var rotationEnabled = true
    @AppStorage(RotationVolumeController.sensitivityKey) private var degreesPerStep = RotationVolumeController.standardDegreesPerStep
    @AppStorage(LockScreenPlayback.liveActivityKey) private var lockScreenEnabled = true
    @AppStorage(MotionArtwork.enabledKey) private var motionArtworkEnabled = true

    var body: some View {
        Form {
            Section {
                Toggle("クロスフェード", isOn: Binding(get: { store.crossfade }, set: { store.setCrossfade($0) }))
                if let remaining = store.sleepTimerRemaining {
                    LabeledContent("スリープタイマー", value: "残り \(TimeFormat.display(Double(remaining)))")
                    Button("スリープタイマーを解除") { store.setSleepTimer(minutes: nil) }
                }
            } header: {
                Text("再生（\(store.selectedGroup?.name ?? "未接続")）")
            }

            Section {
                Toggle("2本指の回転で音量を変更", isOn: $rotationEnabled)
                Picker("感度", selection: $degreesPerStep) {
                    Text("ゆっくり").tag(4.0)
                    Text("標準").tag(RotationVolumeController.standardDegreesPerStep)
                    Text("すばやく").tag(1.5)
                }
                .disabled(!rotationEnabled)
            } header: {
                Text("音量")
            } footer: {
                Text("つまみを回すように2本指でひねります。時計回りで音量が上がります。")
            }

            Section {
                Toggle("動くジャケット", isOn: $motionArtworkEnabled)
            } header: {
                Text("再生画面")
            } footer: {
                Text("Apple Music に動くジャケットがある曲で表示します。映像は Wi-Fi で読み込みます。低電力モードや「視差効果を減らす」がオンのときは動きません。")
            }

            Section {
                Toggle("ロック画面に再生中の曲を表示", isOn: $lockScreenEnabled)
            } header: {
                Text("ロック画面")
            } footer: {
                // iPad にはダイナミックアイランドがない
                Text((UIDevice.current.userInterfaceIdiom == .phone ? "ダイナミックアイランドにも表示します。" : "")
                     + "アプリを閉じている間は自動で更新されません。ジャケット画像を押すと、最新の表示になります。")
            }
            .onChange(of: lockScreenEnabled) { LockScreenPlayback.shared.settingsChanged() }
        }
        .sheetBackground()
        .navigationTitle("再生と操作")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.refreshPlaybackOptions() }
    }
}

/// 歌詞の時間補正と翻訳
struct LyricsSettingsPage: View {
    @Environment(SonosStore.self) private var store
    @AppStorage(TranslationSettings.enabledKey) private var translationEnabled = true
    @AppStorage(TranslationSettings.languageKey) private var translationLanguage = ""
    @State private var geminiKeyDraft = TranslationSettings.apiKey ?? ""
    @State private var hasGeminiKey = TranslationSettings.apiKey != nil
    @AppStorage(TranslationSharing.nameKey) private var sharedFolderName = ""
    @State private var choosingFolder = false
    /// 選んだフォルダについての注意。トーストは設定画面の裏に隠れるので、欄の中に出す
    @State private var folderWarning: String?

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("時間補正")
                    Spacer()
                    Text(String(format: "%+.1f秒", store.lyrics.offset)).monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { store.lyrics.offset }, set: { store.lyrics.setOffset($0) }),
                       in: -3...3, step: 0.1)
                    // そのままだと、秒ではなくバーの中の割合が読まれる
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("時間補正")
                    .accessibilityValue(String(format: "%+.1f秒", store.lyrics.offset))
                    .accessibilityAdjustableAction { direction in
                        let step = direction == .increment ? 0.1 : -0.1
                        store.lyrics.setOffset(min(3, max(-3, ((store.lyrics.offset + step) * 10).rounded() / 10)))
                    }
                if store.lyrics.offset != 0 {
                    Button("0.0秒に戻す") { store.lyrics.setOffset(0) }
                }
            } header: {
                Text("歌詞")
            } footer: {
                Text("歌詞が音より遅れるときは、プラスにしてください。歌詞は LyricsDB・lrc.red・LiriQo で探します。")
            }

            Section {
                Toggle("歌詞を翻訳する", isOn: $translationEnabled)
                    .onChange(of: translationEnabled) { _, _ in store.lyrics.refreshTranslation() }
                Picker("翻訳先の言語", selection: $translationLanguage) {
                    Text("端末の言語（\(TranslationSettings.displayName(TranslationSettings.deviceLanguage))）").tag("")
                    ForEach(TranslationSettings.languages, id: \.self) { language in
                        Text(TranslationSettings.displayName(language)).tag(language)
                    }
                }
                .onChange(of: translationLanguage) { _, _ in store.lyrics.refreshTranslation() }
                SecureField("Gemini API キー", text: $geminiKeyDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(saveGeminiKey)
                HStack {
                    Button(hasGeminiKey ? "キーを更新" : "キーを保存", action: saveGeminiKey)
                        .disabled(geminiKeyDraft.trimmingCharacters(in: .whitespaces).isEmpty
                                  || geminiKeyDraft == (TranslationSettings.apiKey ?? ""))
                    Spacer()
                    if hasGeminiKey {
                        Button("キーを削除", role: .destructive) {
                            geminiKeyDraft = ""
                            saveGeminiKey()
                        }
                    }
                }
                .buttonStyle(.borderless)
                Link("API キーを取得（Google AI Studio）",
                     destination: URL(string: "https://aistudio.google.com/apikey")!)
            } header: {
                Text("歌詞の翻訳")
            } footer: {
                Text(hasGeminiKey
                     ? "Apple Music の訳がある曲では、それを表示します。無い曲は Google の Gemini で訳し、各行の下に表示します。曲名・アーティスト名と歌詞の本文が Google に送られます。"
                     : "Apple Music の訳がある曲では、それを表示します。ほかの曲の翻訳には、Google AI Studio の API キー（無料）が必要です。キーは端末のキーチェーンに保存されます。翻訳すると、曲名・アーティスト名と歌詞の本文が Google に送られます。")
            }

            Section {
                if !sharedFolderName.isEmpty {
                    LabeledContent("共有フォルダ", value: sharedFolderName)
                }
                if let folderWarning {
                    Label(folderWarning, systemImage: "exclamationmark.triangle").font(.footnote)
                }
                Button(sharedFolderName.isEmpty ? "フォルダを選ぶ" : "フォルダを変更") { choosingFolder = true }
                if !sharedFolderName.isEmpty {
                    Button("共有をやめる", role: .destructive) {
                        TranslationSharing.stop()
                        folderWarning = nil
                        store.lyrics.refreshTranslation()
                    }
                }
            } header: {
                Text("ほかの端末と翻訳を共有")
            } footer: {
                Text("どの端末でも同じ訳を表示します。それぞれの端末で、iCloud Drive の同じフォルダを選んでください。先に作った訳を使い、「翻訳をやり直す」で作った訳はほかの端末でも入れ替わります。")
            }
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder], onCompletion: shareTranslations)
        }
        .sheetBackground()
        .navigationTitle("歌詞と翻訳")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func shareTranslations(in result: Result<URL, any Error>) {
        do {
            let isInICloud = try TranslationSharing.choose(try result.get())
            folderWarning = isInICloud ? nil : "iCloud Drive の外のフォルダのようです。ほかの端末と共有されない場合があります。"
            Task {
                await LyricsDiskCache.shared.shareSavedTranslations()
                store.lyrics.refreshTranslation()
            }
        } catch {
            folderWarning = "フォルダを開けませんでした（\(error.localizedDescription)）"
        }
    }

    private func saveGeminiKey() {
        TranslationSettings.apiKey = geminiKeyDraft
        geminiKeyDraft = TranslationSettings.apiKey ?? ""
        hasGeminiKey = TranslationSettings.apiKey != nil
        store.lyrics.refreshTranslation()
    }
}

/// 音楽サービスごとの設定への入り口
struct ServicesSettingsPage: View {
    @State private var showLink = false

    var body: some View {
        Form {
            Section {
                ForEach(StreamingService.allCases) { service in
                    NavigationLink {
                        ServiceSettingsView(service: service)
                    } label: {
                        HStack {
                            Circle().fill(service.tint).frame(width: 9, height: 9)
                            Text(service.displayName)
                            Spacer()
                            Text(service.adapter.connectionStatus).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                Button("リンクから再生", systemImage: "link") { showLink = true }
            } footer: {
                Text("再生には、Sonosに登録済みのアカウントを使います。")
            }
        }
        .sheetBackground()
        .navigationTitle("音楽サービス")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showLink) { LinkPlaySheet().compactDetents([.medium, .large]) }
    }
}

/// 端末に保存したものと、このアプリについて
struct AboutSettingsPage: View {
    @Environment(SonosStore.self) private var store
    @State private var lyricsCacheUsage: (count: Int, bytes: Int)?
    @State private var artworkCacheBytes: Int?
    @State private var confirmClearCache = false

    var body: some View {
        Form {
            Section {
                LabeledContent("保存した歌詞", value: lyricsCacheUsage.map {
                    "\($0.count)曲・\(ByteCountFormatter.string(fromByteCount: Int64($0.bytes), countStyle: .file))"
                } ?? "確認中…")
                LabeledContent("保存したアートワーク", value: artworkCacheBytes.map {
                    ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
                } ?? "確認中…")
                Button("キャッシュを削除", role: .destructive) { confirmClearCache = true }
            } header: {
                Text("キャッシュ")
            } footer: {
                Text("歌詞・アートワーク・曲名の日本語表記を30日間、翻訳を90日間保存し、次から通信せずに表示します。")
            }
            .task { await refreshCacheUsage() }

            Section("このアプリについて") {
                LabeledContent("バージョン", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-")
                Text("SonomiはSonos社とは無関係の非公式アプリです。同じネットワーク上のSonosスピーカーをローカルで操作します。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .sheetBackground()
        .navigationTitle("キャッシュと情報")
        .navigationBarTitleDisplayMode(.inline)
        .alert("キャッシュを削除しますか？", isPresented: $confirmClearCache) {
            Button("キャンセル", role: .cancel) {}
            Button("削除", role: .destructive) {
                Task {
                    await ImageLoader.shared.removeAll()
                    await MotionArtwork.shared.removeAll()
                    await TrackNameLocalizer.shared.removeAll()
                    await ArtistPhotos.shared.removeAll()
                    // 歌詞を取り直す前に消す（残っていると、同じ返事が使い回される）
                    URLCache.shared.removeAllCachedResponses()
                    await store.lyrics.clearAllCaches()
                    await refreshCacheUsage()
                    store.show(message: "キャッシュを削除しました")
                }
            }
        } message: {
            Text("保存した歌詞・翻訳・アートワーク・曲名の日本語表記はすべて消え、次に表示するときにインターネットから取り直します。共有フォルダの翻訳は消えません。")
        }
    }

    private func refreshCacheUsage() async {
        // 歌詞と画像のフォルダは別なので、同時に数える（反映する順はこれまでどおり）
        async let lyrics = LyricsDiskCache.shared.usage()
        async let artwork = Task.detached(priority: .utility) { ArtworkDiskCache.usage() }.value
        async let motion = MotionArtwork.shared.usage()
        lyricsCacheUsage = await lyrics
        artworkCacheBytes = await artwork + motion
    }
}
