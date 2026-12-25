import SwiftUI
import SwiftData

// SCR-01：本棚一覧画面。アプリのホーム画面（NavigationStackのルート）。
// 対応FR：FR-01（登録導線）, FR-02（登録導線）, FR-03（メモを直接書く）, FR-07（本の削除）
struct BookshelfView: View {
    @State private var viewModel: BookshelfViewModel
    @State private var isShowingRegistrationOptions = false
    @State private var registrationEntryPoint: RegistrationFlowView.EntryPoint?
    // BookCardView自身がドラッグジェスチャー（左スワイプ削除）を持つため、
    // NavigationLinkでラップするとジェスチャー競合でタップ遷移が反応しないことがある。
    // そのためNavigationLinkは使わず、パス配列を直接操作する明示的な画面遷移にする。
    @State private var path: [BookRoute] = []
    /// 画面下部のボタンからSCR-06を直接開く本
    @State private var quickMemoBook: Book?
    @Environment(\.scenePhase) private var scenePhase
    /// ボタンの表示に使う「今日」。日付が変わった後にアプリへ戻ったら更新する
    @State private var today = Date.now
    @AppStorage(MemoEditorViewModel.lastWrittenBookIDKey) private var lastWrittenBookID = ""

    private let columns = [
        GridItem(.flexible(), spacing: BookTheme.screenMargin),
        GridItem(.flexible(), spacing: BookTheme.screenMargin)
    ]

    /// `modelContext`はアプリ起動時（`MyBooksMemoApp`）に`ModelContainer.mainContext`から
    /// 明示的に渡す。`@Environment(\.modelContext)`はView.body評価時点まで解決されないため、
    /// `@State`の初期値式（BookshelfViewModelの生成）内では参照できないことを踏まえた設計。
    init(modelContext: ModelContext) {
        _viewModel = State(initialValue: BookshelfViewModel(context: modelContext))
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if viewModel.isEmpty {
                    emptyState
                } else {
                    bookGrid
                }
            }
            .background(BookTheme.background.ignoresSafeArea())
            .navigationTitle("わたしの本棚")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        isShowingRegistrationOptions = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .foregroundStyle(BookTheme.primary)
                    .accessibilityLabel("本を登録する")
                }
            }
            .confirmationDialog(
                "本を登録する",
                isPresented: $isShowingRegistrationOptions,
                titleVisibility: .visible
            ) {
                Button("バーコードでスキャンする") { registrationEntryPoint = .scan }
                Button("手入力で登録する") { registrationEntryPoint = .manual }
                Button("キャンセル", role: .cancel) {}
            }
            .sheet(item: $registrationEntryPoint) { entryPoint in
                RegistrationFlowView(entryPoint: entryPoint) { newBook in
                    withAnimation(.reduceMotionAware(.easeOut(duration: 0.25))) {
                        viewModel.addBook(newBook)
                    }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { today = .now }
            }
            .sheet(item: $quickMemoBook) { book in
                MemoEditorView(book: book) { outcome in
                    openDetail(of: book, after: outcome)
                }
            }
            .navigationDestination(for: BookRoute.self) { route in
                BookDetailView(book: route.book, editorOutcome: route.editorOutcome)
            }
            .alert(
                Text("『\(viewModel.bookPendingDeletion?.title ?? "")』を削除しますか？"),
                isPresented: $viewModel.isShowingDeleteConfirmation,
                presenting: viewModel.bookPendingDeletion
            ) { _ in
                Button("削除する", role: .destructive) {
                    withAnimation(.reduceMotionAware(.easeOut(duration: 0.25))) {
                        viewModel.confirmDelete()
                    }
                }
                Button("キャンセル", role: .cancel) {
                    viewModel.cancelDelete()
                }
            } message: { _ in
                Text("この本に紐づくメモ・AI対話ログ・要約もすべて削除され、元に戻せません")
            }
        }
    }

    private var bookGrid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 24) {
                ForEach(viewModel.books) { book in
                    BookCardView(
                        book: book,
                        onTap: { path.append(BookRoute(book: book)) },
                        onDeleteRequested: { viewModel.requestDelete(book) }
                    )
                }
            }
            .padding(.horizontal, BookTheme.screenMargin)
            .padding(.top, BookTheme.spacingUnit)
            .padding(.bottom, BookTheme.sectionSpacing)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let book = viewModel.quickMemoBook(lastWrittenBookID: lastWrittenBookID) {
                quickMemoButton(for: book)
            }
        }
    }

    /// 最後にメモを書いた本のSCR-06を1タップで開く（FR-03）
    private func quickMemoButton(for book: Book) -> some View {
        let action = book.memo(on: today) == nil ? "書く" : "続ける"
        return Button {
            quickMemoBook = book
        } label: {
            // 題名が長いときは題名だけを省略し、何をするボタンかは必ず見せる
            HStack(spacing: 0) {
                Text("『\(book.title)")
                    .truncationMode(.tail)
                Text("』のメモを\(action)")
                    .layoutPriority(1)
            }
            .lineLimit(1)
            .padding(.horizontal, BookTheme.spacingUnit * 1.5)
        }
        .buttonStyle(PrimaryButtonStyle())
        .accessibilityLabel("『\(book.title)』のメモを\(action)")
        .padding(.horizontal, BookTheme.screenMargin)
        .padding(.vertical, BookTheme.spacingUnit * 1.5)
        .background(BookTheme.background)
    }

    /// 書いた内容を確かめられるよう、入力画面が閉じる間に本詳細へ切り替えておく
    private func openDetail(of book: Book, after outcome: MemoEditorOutcome) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            path = [BookRoute(book: book, editorOutcome: outcome)]
        }
    }

    private var emptyState: some View {
        // basic_design.md 5.0：空状態への手描き風イラスト追加は行わない方針のため、
        // アイコン等は加えず文章と余白のみで丁寧さを表現する。
        VStack(spacing: BookTheme.spacingUnit * 2) {
            Text("まだ本が登録されていません")
                .font(BookTheme.heading())
                .foregroundStyle(BookTheme.textPrimary)

            Text("右上の＋から最初の1冊を登録しましょう")
                .font(BookTheme.body)
                .foregroundStyle(BookTheme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, BookTheme.screenMargin * 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// SCR-05への1回分の遷移。本棚から直接メモを書いた場合は、その結果もSCR-05へ渡す
struct BookRoute: Hashable {
    let id = UUID()
    let book: Book
    var editorOutcome: MemoEditorOutcome?

    static func == (lhs: BookRoute, rhs: BookRoute) -> Bool { lhs.id == rhs.id }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

#Preview("通常状態") {
    let container = PreviewData.makeContainer()
    return BookshelfView(modelContext: container.mainContext)
        .modelContainer(container)
}

#Preview("空の状態") {
    let container = PreviewData.makeContainer(seeded: false)
    return BookshelfView(modelContext: container.mainContext)
        .modelContainer(container)
}
