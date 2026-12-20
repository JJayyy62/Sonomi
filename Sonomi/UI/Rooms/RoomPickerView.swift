import SwiftUI

/// スピーカー選択・グループ編集
struct RoomPickerView: View {
    @Environment(SonosStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let group = store.selectedGroup {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Image(systemName: group.members.count > 1 ? "hifispeaker.2.fill" : "hifispeaker.fill")
                                    .foregroundStyle(Color.appAccent)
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
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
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

    var body: some View {
        if let playback, let text = description(playback) {
            HStack(spacing: 4) {
                if let symbol = symbol(playback.state) {
                    Image(systemName: symbol).font(.caption2)
                }
                Text(text).lineLimit(1)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func description(_ playback: SonosStore.GroupPlayback) -> String? {
        if let title = playback.title, !title.isEmpty {
            return [title, playback.artist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
        }
        switch playback.state {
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

private struct RoomRow: View {
    @Environment(SonosStore.self) private var store
    let speaker: SonosSpeaker
    let group: SonosGroup

    private var isMember: Bool { group.contains(speaker.uuid) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(speaker.roomName)
                if speaker.uuid == group.coordinator.uuid, group.members.count > 1 {
                    Text("コーディネーター")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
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
                }
                .buttonStyle(.plain)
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

/// ツールバー用の現在のスピーカー表示
struct RoomChip: View {
    @Environment(SonosStore.self) private var store
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: (store.selectedGroup?.members.count ?? 1) > 1 ? "hifispeaker.2.fill" : "hifispeaker.fill")
                Text(store.selectedGroup?.name ?? "未接続")
                    .lineLimit(1)
            }
            .font(.subheadline.weight(.semibold))
        }
    }
}
