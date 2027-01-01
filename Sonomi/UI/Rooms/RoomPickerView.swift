import SwiftUI

/// スピーカー選択・グループ編集
struct RoomPickerView: View {
    @Environment(SonosStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isInPopover) private var isInPopover

    var body: some View {
        NavigationStack {
            List {
                if store.isUnreachable { UnreachableSection() }
                if let group = store.selectedGroup {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Image(systemName: group.members.count > 1 ? "hifispeaker.2.fill" : "hifispeaker.fill")
                                    .foregroundStyle(Color.appAccent)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.name).font(.headline)
                                    GroupPlaybackLine(playback: store.groupPlayback[group.coordinator.uuid])
                                }
                                Spacer()
                                Text("\(store.groupVolume)")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { Double(store.groupVolume) },
                                set: { store.setGroupVolume(Int($0.rounded())) }),
                                   in: 0...100,
                                   onEditingChanged: { editing in
                                if editing { store.beginVolumeChange() }
                            })
                            .tint(Color.appAccent)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(group.name)の音量")
                            .accessibilityValue("\(store.groupVolume)%")
                            .accessibilityAdjustableAction { direction in
                                store.beginVolumeChange()
                                store.setGroupVolume(PlayerAccessibility.volumeTarget(from: store.groupVolume, up: direction == .increment))
                            }
                        }
                        .padding(.vertical, 4)
                        NavigationLink {
                            SoundRoomsView(speakers: group.members)
                        } label: {
                            Label("サウンド設定", systemImage: "slider.vertical.3")
                        }
                    } header: {
                        Text("再生中のグループ")
                    }

                    Section {
                        ForEach(store.allSpeakers) { speaker in
                            RoomRow(speaker: speaker, group: group)
                        }
                    } header: {
                        Text("ルーム")
                    } footer: {
                        Text("チェックを付けたルームで同じ音楽を再生します。")
                    }
                }

                let others = store.groups.filter { $0.coordinator.uuid != store.selectedGroup?.coordinator.uuid }
                if !others.isEmpty {
                    Section("ほかのグループを操作") {
                        ForEach(others) { group in
                            Button {
                                store.select(group: group)
                            } label: {
                                OtherGroupRow(group: group, playback: store.groupPlayback[group.coordinator.uuid])
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .sheetBackground()
            .navigationTitle("スピーカー")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isInPopover {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完了") { dismiss() }
                    }
                }
            }
            .task {
                while !Task.isCancelled {
                    async let volumes: Void = store.refreshMemberVolumes()
                    async let playback: Void = store.refreshGroupPlayback()
                    _ = await (volumes, playback)
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            // 充電器につないだ・外したことがすぐ分かるように、音量と同じ間隔で聞く。
            // 返事の遅いスピーカーが音量の更新を待たせないよう、別に回す
            .task {
                while !Task.isCancelled {
                    await store.refreshBatteries()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
        .sonosToast()
    }
}

/// スピーカーが応答しなくなったときの案内と、つなぎ直すボタン
private struct UnreachableSection: View {
    @Environment(SonosStore.self) private var store
    @State private var reconnecting = false

    var body: some View {
        Section {
            Label("スピーカーが応答しません", systemImage: "exclamationmark.triangle")
            Button {
                reconnecting = true
                Task {
                    await store.reconnect()
                    reconnecting = false
                }
            } label: {
                HStack {
                    Text(reconnecting ? "つないでいます…" : "もう一度つなぐ")
                    if reconnecting {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(reconnecting)
        } footer: {
            Text("\(UIDevice.current.model)がSonosと同じWi-Fiにあるか、スピーカーの電源が入っているかを確かめてください。")
        }
    }
}

/// ほかのグループ（タップで操作先を切り替える）。何を再生しているかも出す
private struct OtherGroupRow: View {
    let group: SonosGroup
    let playback: SonosStore.GroupPlayback?

    var body: some View {
        HStack(spacing: 12) {
            if let url = playback?.artworkURL, playback?.title != nil {
                ArtworkView(url: url, cornerRadius: 6)
                    .frame(width: 40, height: 40)
            } else {
                Image(systemName: group.members.count > 1 ? "hifispeaker.2" : "hifispeaker")
                    .font(.title3)
                    .foregroundStyle(Color.appAccent)
                    .frame(width: 40, height: 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(group.name)
                GroupPlaybackLine(playback: playback)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// グループの再生状態と再生中の曲（「⏸ 曲名 — アーティスト」）
private struct GroupPlaybackLine: View {
    let playback: SonosStore.GroupPlayback?
    /// カタログで見つけた日本語表記と、それがどの曲のものか
    @State private var localized: (query: SongQuery, names: TrackNames)?

    var body: some View {
        line.task(id: playback?.localizationQuery) {
            guard let query = playback?.localizationQuery,
                  let names = await TrackNameLocalizer.shared.matchRetrying(query, while: { !Task.isCancelled })?.names(replacing: query)
            else { return }
            localized = (query, names)
        }
    }

    /// 曲が替わったら、前の曲の表記は使わない
    private var names: TrackNames? {
        localized.flatMap { $0.query == playback?.localizationQuery ? $0.names : nil }
    }

    @ViewBuilder
    private var line: some View {
        if let playback, let text = description(playback) {
            HStack(spacing: 4) {
                if let symbol = symbol(playback.state) {
                    Image(systemName: symbol).font(.caption2)
                }
                Text(text).lineLimit(1)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            // 記号は押したときの動きを表すので、そのまま読むと状態と逆になる
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken(playback, text: text))
        }
    }

    private func spoken(_ playback: SonosStore.GroupPlayback, text: String) -> String {
        guard let state = stateText(playback.state), state != text else { return text }
        return "\(state)、\(text)"
    }

    private func description(_ playback: SonosStore.GroupPlayback) -> String? {
        if let title = playback.title, !title.isEmpty {
            return [names?.title ?? title, names?.artist ?? playback.artist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
        }
        return stateText(playback.state)
    }

    private func stateText(_ state: TransportState?) -> String? {
        switch state {
        case .playing, .transitioning: return "再生中"
        case .paused: return "一時停止中"
        case .stopped, .noMedia: return "停止中"
        case nil: return nil
        }
    }

    /// 再生ボタンと同じ見せ方にする（再生中は一時停止の記号、一時停止中は再生の記号）
    private func symbol(_ state: TransportState?) -> String? {
        switch state {
        case .playing, .transitioning: return "pause.fill"
        case .paused: return "play.fill"
        case .stopped, .noMedia: return "stop.fill"
        case nil: return nil
        }
    }
}

/// バッテリーの残量（「🔋 27%」）。ステレオペアは「L 🔋 60%  R 🔋 27%」
private struct BatteryLine: View {
    let batteries: [SpeakerBattery]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(batteries) { battery in
                HStack(spacing: 4) {
                    if let side = battery.side { Text(side.label) }
                    Image(systemName: battery.symbol)
                    Text("\(battery.level)%").monospacedDigit()
                }
                .foregroundStyle(battery.isLow ? Color.red : Color.secondary)
            }
        }
        .font(.caption)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(batteries.map(\.spoken).joined(separator: "、"))
    }
}

private struct RoomRow: View {
    @Environment(SonosStore.self) private var store
    let speaker: SonosSpeaker
    let group: SonosGroup

    private var isMember: Bool { group.contains(speaker.uuid) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(speaker.roomName)
                        if speaker.uuid == group.coordinator.uuid, group.members.count > 1 {
                            Text("代表のルーム")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let batteries = store.batteries[speaker.uuid] {
                        BatteryLine(batteries: batteries)
                    }
                }
                Spacer()
                Button {
                    if isMember {
                        store.remove(speaker)
                    } else {
                        store.add(speaker)
                    }
                } label: {
                    Image(systemName: isMember ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isMember ? Color.appAccent : Color.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -8)
                .padding(.trailing, -10)
                .accessibilityLabel("\(speaker.roomName)で再生")
                .accessibilityAddTraits(isMember ? .isSelected : [])
                .disabled(isMember && group.members.count == 1)
            }
            if isMember, group.members.count > 1 {
                HStack(spacing: 10) {
                    Image(systemName: "speaker.fill").font(.caption).foregroundStyle(.secondary)
                    Slider(value: Binding(
                        get: { Double(store.memberVolumes[speaker.uuid] ?? 0) },
                        set: { store.setMemberVolume(speaker, Int($0.rounded())) }),
                           in: 0...100)
                    .tint(.secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(speaker.roomName)の音量")
                    .accessibilityValue("\(store.memberVolumes[speaker.uuid] ?? 0)%")
                    .accessibilityAdjustableAction { direction in
                        store.setMemberVolume(speaker, PlayerAccessibility.volumeTarget(
                            from: store.memberVolumes[speaker.uuid] ?? 0, up: direction == .increment))
                    }
                    Text("\(store.memberVolumes[speaker.uuid] ?? 0)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 28, alignment: .trailing)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
