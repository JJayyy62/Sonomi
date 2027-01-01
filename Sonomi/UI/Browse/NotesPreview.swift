import SwiftUI

/// アルバムの解説文の、はじめの数行。入りきらないときは、Apple Music と同じく最後の行の右端に「さらに表示」を出し、押すと全文を開く
struct NotesPreview: View {
    let title: String
    let subtitle: String?
    let notes: String
    let lines: Int

    @State private var shownHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0
    @State private var showsAll = false

    private var isCut: Bool { fullHeight > shownHeight + 1 }

    var body: some View {
        Button { showsAll = true } label: {
            text
                .lineLimit(lines)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                // 全文の高さを測るだけで、見せない
                .background(alignment: .top) {
                    text.fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
                .mask { if isCut { fade } else { Rectangle() } }
                .overlay(alignment: .bottomTrailing) { if isCut { more } }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isCut)
        .accessibilityLabel(notes)
        .accessibilityHint(isCut ? "解説文をすべて表示します" : "")
        .sheet(isPresented: $showsAll) { NotesView(title: title, subtitle: subtitle, notes: notes) }
    }

    private var text: some View {
        Text(notes)
            .font(.footnote)
            .foregroundStyle(Theme.playerSecondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var more: some View { Text("さらに表示").font(.footnote.weight(.semibold)).foregroundStyle(.white) }

    /// 「さらに表示」の下になる文字を消す
    private var fade: some View {
        Rectangle().overlay(alignment: .bottomTrailing) {
            more.hidden()
                .padding(.leading, 40)
                .background { LinearGradient(colors: [.clear, .black, .black], startPoint: .leading, endPoint: .trailing) }
                .blendMode(.destinationOut)
        }
        .compositingGroup()
    }
}

/// 解説文の全文
private struct NotesView: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let subtitle: String?
    let notes: String

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    if let subtitle { Text(subtitle).font(.title3).foregroundStyle(Theme.playerSecondary) }
                    Text(notes).lineSpacing(4).textSelection(.enabled).padding(.top, 16)
                }
                // 開いた元のヘッダーの中央寄せを引き継がない
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる", systemImage: "xmark") { dismiss() }.tint(.white)
                }
            }
        }
        .compactDetents([.medium, .large])
    }
}
