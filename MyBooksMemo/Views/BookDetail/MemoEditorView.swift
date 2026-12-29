import SwiftUI

// SCR-06：メモ入力画面。
// 対応FR：FR-03
// 2026-12-26更新：項目ごとのフォーム・保存ボタン・保存後の確認ダイアログ（DLG-04）を廃止し、
// 1枚の紙に書いて閉じたら保存する方式に変更した。「完了」でも、下へ払って閉じても保存する。
// 2026-12-29更新：保存せずに閉じる「キャンセル」を追加した。書き換えた内容があれば確認する（DLG-05）。
// 保存後の通知とアドバイス生成（FR-09）は、`onClose`で結果を受け取ったSCR-05が行う。
@MainActor
struct MemoEditorView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var viewModel: MemoEditorViewModel
    @State private var isConfirmingDiscard = false

    /// 画面を閉じたときに1回だけ呼ばれる。「キャンセル」で閉じたときは呼ばれない
    var onClose: (MemoEditorOutcome) -> Void

    /// `referenceDate`省略時は当日（本棚と本詳細のボタンからの遷移）。
    /// メモカードの編集アイコンからの遷移では、当該メモの`date`を明示的に渡す。
    init(book: Book, referenceDate: Date = .now, onClose: @escaping (MemoEditorOutcome) -> Void = { _ in }) {
        _viewModel = State(initialValue: MemoEditorViewModel(book: book, referenceDate: referenceDate))
        self.onClose = onClose
    }

    var body: some View {
        @Bindable var viewModel = viewModel

        NavigationStack {
            VStack(alignment: .leading, spacing: BookTheme.spacingUnit) {
                Text(viewModel.headerLabel)
                    .font(BookTheme.caption)
                    .foregroundStyle(BookTheme.textSecondary)
                    .lineLimit(2)

                // basic_design.md 5.4.5／5.4.6：方眼罫線・紙テクスチャは文字より下のレイヤーに敷く
                PaperTextEditor(text: $viewModel.text, placeholder: "ひとことだけでも")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .notebookTextFieldBackground(cornerRadius: BookTheme.cardCornerRadius)
                    .bookCardShadow()
            }
            .padding(.horizontal, BookTheme.screenMargin)
            .padding(.top, BookTheme.spacingUnit * 1.5)
            .padding(.bottom, BookTheme.spacingUnit * 1.5)
            .background(BookTheme.background.ignoresSafeArea())
            .navigationTitle(viewModel.screenTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("キャンセル") {
                        if viewModel.hasChanges {
                            isConfirmingDiscard = true
                        } else {
                            discard()
                        }
                    }
                    .foregroundStyle(BookTheme.primary)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完了") {
                        finish()
                        dismiss()
                    }
                    .font(BookTheme.button(.body))
                    .foregroundStyle(BookTheme.primary)
                }
            }
            .alert("書いた内容を破棄しますか？", isPresented: $isConfirmingDiscard) {
                Button("破棄する", role: .destructive) { discard() }
                Button("編集を続ける", role: .cancel) {}
            } message: {
                Text("この画面で書いた内容は保存されず、元に戻せません")
            }
        }
        .presentationDragIndicator(.visible)
        .onChange(of: scenePhase) { _, phase in
            // 背面にいる間にアプリが終了しても、書きかけを失わない
            if phase != .active { viewModel.persistDraft(context: modelContext) }
        }
        // 下へ払って閉じた場合。「完了」で保存済みか、「キャンセル」で破棄済みなら何もしない
        .onDisappear { finish() }
    }

    private func discard() {
        viewModel.cancel(context: modelContext)
        dismiss()
    }

    private func finish() {
        guard let outcome = viewModel.close(context: modelContext) else { return }
        if case .saved = outcome {
            UserDefaults.standard.set(viewModel.book.id.uuidString, forKey: MemoEditorViewModel.lastWrittenBookIDKey)
        }
        onClose(outcome)
    }
}

#Preview("新規メモ") {
    let container = PreviewData.makeContainer(seeded: false)
    let book = PreviewData.makeBooks()[0]
    container.mainContext.insert(book)
    return MemoEditorView(book: book)
        .modelContainer(container)
}

#Preview("書き足し（今日の日付にメモがある想定）") {
    let container = PreviewData.makeContainer(seeded: false)
    let book = PreviewData.makeBooks()[1]
    book.memoEntries.append(
        MemoEntry(date: .now, contentItems: ["プレビュー確認用の既存メモ項目1", "既存メモ項目2"], book: book)
    )
    container.mainContext.insert(book)
    return MemoEditorView(book: book)
        .modelContainer(container)
}
