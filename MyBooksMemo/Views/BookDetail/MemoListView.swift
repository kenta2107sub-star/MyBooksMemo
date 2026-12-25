import Accessibility
import SwiftUI
import UIKit

// SCR-05：メモ一覧タブの中身。
// 「今日のメモを書く」ボタン（フローティング・画面下部固定）＋メモカード一覧（日付降順）で構成する。
// Listを使うことでswipeActions（左スワイプ→削除）を標準機能として得つつ、
// 行の背景・区切り線を消してカードが積み重なった見た目に仕立てる。
// @MainActor：`BookDetailViewModel`が`@MainActor`のため、`body`以外の算出プロパティからも
// 安全に参照できるよう、View全体をMainActorに揃える。
@MainActor
struct MemoListView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    /// ボタンの表示に使う「今日」。日付が変わった後にアプリへ戻ったら更新する
    @State private var today = Date.now
    var viewModel: BookDetailViewModel
    var onWriteToday: () -> Void
    var onEditMemo: (MemoEntry) -> Void
    var onTalk: (MemoEntry) -> Void
    var onReflect: (MemoEntry, ConversationLog) -> Void

    /// フローティングボタンの高さ＋余白の目安。Listの下端がボタンに隠れないよう安全領域として確保する
    private let floatingButtonReservedHeight: CGFloat = 76

    var body: some View {
        // basic_design.md Section 4 SCR-05：「今日のメモを書く」はフローティングボタンとして
        // 画面下部に常時固定表示し、メモ一覧のスクロールに追従させない（ZStackでスクロール
        // コンテンツの上に重ねる）。既存のプライマリボタンのスタイル・配色は変更しない。
        ZStack(alignment: .bottom) {
            Group {
                if viewModel.hasMemos {
                    memoList
                } else {
                    emptyState
                }
            }

            VStack(spacing: BookTheme.spacingUnit * 1.5) {
                if let notice = viewModel.notice {
                    MemoNoticeBar(notice: notice) {
                        withAnimation(.reduceMotionAware(.easeOut(duration: 0.2))) {
                            viewModel.undoSave(context: modelContext)
                        }
                    }
                    .transition(.opacity)
                }
                writeTodayButton
            }
            .padding(.horizontal, BookTheme.screenMargin)
            .padding(.bottom, BookTheme.spacingUnit * 2)
        }
        .background(BookTheme.background)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { today = .now }
        }
        .task(id: viewModel.notice?.id) { await hideNoticeLater() }
        .task(id: viewModel.highlight) { await fadeHighlightLater() }
    }

    private var writeTodayButton: some View {
        Button(action: onWriteToday) {
            Text(viewModel.book.memo(on: today) == nil ? "今日のメモを書く" : "今日のメモを続ける")
        }
        .buttonStyle(PrimaryButtonStyle())
    }

    /// 通知を数秒で消す。VoiceOverの使用中は、「元に戻す」へ移動する時間を確保するため消さない
    private func hideNoticeLater() async {
        guard let notice = viewModel.notice else { return }
        AccessibilityNotification.Announcement(notice.message).post()
        try? await Task.sleep(for: .seconds(6))
        guard !Task.isCancelled, !UIAccessibility.isVoiceOverRunning, viewModel.notice?.id == notice.id else { return }
        withAnimation(.reduceMotionAware(.easeOut(duration: 0.3))) { viewModel.notice = nil }
    }

    private func fadeHighlightLater() async {
        guard let highlight = viewModel.highlight else { return }
        try? await Task.sleep(for: .seconds(1.5))
        guard !Task.isCancelled, viewModel.highlight == highlight else { return }
        withAnimation(.reduceMotionAware(.easeOut(duration: 1.2))) { viewModel.highlight = nil }
    }

    private var memoList: some View {
        List {
            // basic_design.md 5.2（2026-08-18更新）：「今日のアドバイス」付箋の背景色は
            // メモ一覧の表示順（日付降順のインデックス）に応じた4色ローテーション。
            // インデックスはenumerated()でMemoCardViewへ渡す
            ForEach(Array(viewModel.sortedMemos.enumerated()), id: \.element.id) { index, memo in
                MemoCardView(
                    memo: memo,
                    conversationLog: viewModel.conversationLog(for: memo),
                    adviceDisplayState: viewModel.adviceDisplayState(for: memo),
                    adviceBackgroundColor: BookTheme.adviceColor(at: index),
                    highlightedItemIndices: viewModel.highlight?.memoID == memo.id
                        ? viewModel.highlight?.itemIndices ?? [] : [],
                    onTalk: { onTalk(memo) },
                    onReflect: { onReflect(memo, $0) },
                    onEdit: { onEditMemo(memo) },
                    onDeleteRequested: { viewModel.requestDelete(memo) },
                    onRetryAdvice: { viewModel.triggerAdviceGeneration(for: memo, context: modelContext) }
                )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 6, leading: BookTheme.screenMargin, bottom: 6, trailing: BookTheme.screenMargin))
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            viewModel.requestDelete(memo)
                        } label: {
                            Label("削除", systemImage: "trash")
                        }
                        .tint(BookTheme.error)
                    }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(BookTheme.background)
        // basic_design.md 5.4：「タブとリストの間」のセクション間余白（24〜32pt）を確保する
        // （フローティングボタン化に伴い、従来ボタンが担っていた上部の間隔がなくなったため）
        .padding(.top, BookTheme.sectionSpacing)
        // フローティングボタンに一覧最下部が隠れないよう、スクロール可能領域の下に余白を確保する
        .safeAreaInset(edge: .bottom) {
            Color.clear.frame(height: floatingButtonReservedHeight)
        }
    }

    private var emptyState: some View {
        // basic_design.md 5.0：空状態への手描き風イラスト追加は行わない方針のため、
        // アイコン等は加えず文章と余白のみで丁寧さを表現する。
        VStack(spacing: BookTheme.spacingUnit) {
            Text("まだメモがありません。今日の気づきを書いてみましょう")
                .font(BookTheme.body)
                .foregroundStyle(BookTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, BookTheme.screenMargin * 2)
        }
        .padding(.top, 56)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// 保存の結果と「元に戻す」（FR-03）
private struct MemoNoticeBar: View {
    let notice: MemoNotice
    var onUndo: () -> Void

    var body: some View {
        HStack(spacing: BookTheme.spacingUnit) {
            Text(notice.message)
                .font(BookTheme.body)
                .foregroundStyle(BookTheme.cardBackground)
                .frame(maxWidth: .infinity, alignment: .leading)

            if notice.undo != nil {
                Button(action: onUndo) {
                    Text("元に戻す")
                        .font(BookTheme.button(.body))
                        .foregroundStyle(BookTheme.noticeAction)
                        .padding(.horizontal, BookTheme.spacingUnit)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, BookTheme.screenMargin)
        .padding(.trailing, BookTheme.spacingUnit)
        .padding(.vertical, 2)
        .frame(minHeight: 48)
        .background(BookTheme.textPrimary)
        .clipShape(RoundedRectangle(cornerRadius: BookTheme.buttonCornerRadius, style: .continuous))
    }
}

#Preview("メモあり") {
    let container = PreviewData.makeContainer(seeded: false)
    let book = PreviewData.makeBooks()[1]
    container.mainContext.insert(book)
    return NavigationStack {
        MemoListView(
            viewModel: BookDetailViewModel(book: book),
            onWriteToday: {},
            onEditMemo: { _ in },
            onTalk: { _ in },
            onReflect: { _, _ in }
        )
    }
    .modelContainer(container)
}

#Preview("空の状態") {
    let container = PreviewData.makeContainer(seeded: false)
    let book = PreviewData.makeBooks()[0]
    container.mainContext.insert(book)
    return NavigationStack {
        MemoListView(
            viewModel: BookDetailViewModel(book: book),
            onWriteToday: {},
            onEditMemo: { _ in },
            onTalk: { _ in },
            onReflect: { _, _ in }
        )
    }
    .modelContainer(container)
}
