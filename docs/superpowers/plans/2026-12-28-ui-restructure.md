# Sonomi UI 再構成 実装計画

> 実行方法: ユーザーの指示により、このセッションで順に実装する（executing-plans 相当）。

**Goal:** 承認済みの設計どおり、重大な問題から順に全画面を再構成する。
**Architecture:** 共通部品（Theme / Controls）を先に直し、各画面はそれを使う。設定はページごとのファイルに分ける。
**Tech Stack:** SwiftUI（iOS 26+）、Swift Testing
**Spec:** `docs/superpowers/specs/2026-12-28-ui-restructure-design.md`

## Global Constraints
- `Sonomi/Lyrics/`・`Sonomi/Music/TrackNameLocalizer.swift`・`SonomiTests/LyricsVerificationTests.swift` は変更しない
- タブ内のリンクは `NavigationLink(value: AppRoute…)` だけを使う
- 検証中に実際のスピーカーの再生・音量・キューを操作しない。コミットはユーザーの依頼があるまでしない

## Review Focus
- 曲の長さが 0・最後の数秒で VoiceOver のシークをしたとき: 範囲内に収まる
- キューの先頭・末尾で上下に移動したとき: 何もしない（アクション自体を出さない）
- 文字サイズ最大: ミニプレイヤーのボタンが重ならない
- お気に入りも連携もない初回: ホームが空にならない
- 入力の途中: 「見つかりません」が一瞬出ない

## Tasks
- [x] **1. 読み上げと調整の計算**
  - Create `Sonomi/UI/Common/PlayerAccessibility.swift`: `enum PlayerAccessibility { static func spokenTime(_ seconds: Double) -> String; static func seekTarget(from: Double, forward: Bool, duration: Double) -> Double; static func volumeTarget(from: Int, up: Bool) -> Int; static func queueMove(index: Int, up: Bool, count: Int) -> Int? }`
  - Test `SonomiTests/PlayerAccessibilityTests.swift`（先に書き、失敗を確かめる）。`queueMove` は `moveQueueItem(from:to:)` にそのまま渡せる移動先
- [x] **2. 共通部品**: `Theme.swift` `Controls.swift` `ServiceViews.swift` `RootView.swift`（文字スタイル、最小の高さ、44pt、選択中の読み上げ、ミニプレイヤーの文字サイズ上限）
- [x] **3. 再生画面とキュー**: `NowPlayingView.swift` `QueuePanel.swift` `QualityBadge.swift` `Artwork.swift`（背景の動きのみ）`RoomPickerView.swift`
- [x] **4. ホームとライブラリ**: `HomeView.swift` `LibraryView.swift` `AppNavigator.swift`（`AppRoute.connectServices` `.musicLibrary` を追加）
- [x] **5. 検索**: `SearchView.swift`
- [x] **6. 設定**: `SettingsView.swift` を目次にし、`SettingsPages.swift` `ServiceSettingsView.swift` に分ける。README の設定の場所も直す
- [x] **7. 検証**: 全テスト、標準と最大の文字サイズの画面、VoiceOver の要素一覧
