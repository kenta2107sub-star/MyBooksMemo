import XCTest
import SwiftData
import SwiftUI
@testable import MyBooksMemo

// 2026-12-23のバグ洗い出しで直した不具合の再発防止テスト。
// 通信はURLProtocolStubで遮断し、実ネットワークへは到達させない。
final class BugfixRegressionTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        URLProtocol.registerClass(URLProtocolStub.self)
    }

    override class func tearDown() {
        URLProtocol.unregisterClass(URLProtocolStub.self)
        super.tearDown()
    }

    override func setUp() {
        super.setUp()
        URLProtocolStub.reset()
    }

    // MARK: - AI対話：画面に出ないViewModelが通信しない

    @MainActor
    func test_AIChatViewModel_生成しただけでは通信せず開始は1回だけ() async throws {
        stub("/chat", json: #"{"question":"Q1"}"#)
        let context = try makeContext()
        let (book, memo) = try insertBook(in: context)

        // SwiftUIは親の再評価のたびにViewを作り直すため、使われないViewModelも生成される
        let unused = (0..<3).map { _ in
            AIChatViewModel(book: book, memo: memo, context: context, onAdviceNeeded: { _ in })
        }
        let shown = AIChatViewModel(book: book, memo: memo, context: context, onAdviceNeeded: { _ in })
        shown.startIfNeeded()
        shown.startIfNeeded()
        await waitUntil { shown.messages.count == 1 }
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(URLProtocolStub.requestedPaths, ["/chat"])
        XCTAssertTrue(unused.allSatisfy { $0.messages.isEmpty })
    }

    // MARK: - ISBN：スキャンから登録まで引き継ぐ

    @MainActor
    func test_スキャンしたISBNが修正画面を経ても登録する本に入る() async throws {
        stubBookInfo(isbn: "9784478025819", creator: "岸見一郎著")
        let scanner = BookRegistrationViewModel()

        let detected = await scanner.handleDetectedCode("9784478025819")
        let draft = try XCTUnwrap(detected)
        XCTAssertEqual(draft.makeBook().isbn, "9784478025819")

        let form = ManualEntryFormViewModel(initialDraft: draft)
        form.title = "修正した題名"
        let book = form.draft.makeBook()
        XCTAssertEqual(book.title, "修正した題名")
        XCTAssertEqual(book.isbn, "9784478025819")
    }

    func test_手入力だけの本はISBNなしで著者未入力なら著者不明になる() {
        let book = BookDraft(title: "手入力の本", author: "  ").makeBook()

        XCTAssertNil(book.isbn)
        XCTAssertEqual(book.author, "著者不明")
    }

    // MARK: - スキャン画面

    @MainActor
    func test_別の画面が重なっている間は検出を処理しない() async {
        stubBookInfo(isbn: "9784478025819", creator: "著者")
        let scanner = BookRegistrationViewModel()
        scanner.isPaused = true

        let draft = await scanner.handleDetectedCode("9784478025819")

        XCTAssertNil(draft)
        XCTAssertTrue(URLProtocolStub.requestedPaths.isEmpty)
    }

    @MainActor
    func test_取得中に別の画面へ進んだ場合は結果を捨てる() async {
        stubBookInfo(isbn: "9784478025819", creator: "著者", delay: 0.2)
        let scanner = BookRegistrationViewModel()

        let task = Task { await scanner.handleDetectedCode("9784478025819") }
        await waitUntil { !URLProtocolStub.requestedPaths.isEmpty }
        scanner.isPaused = true
        let draft = await task.value

        XCTAssertNil(draft)
        XCTAssertFalse(scanner.isProcessing)
    }

    @MainActor
    func test_次の検出を処理し始めたら前回のエラー表示を消す() async {
        stubBookInfo(isbn: "9784478025819", creator: "著者", delay: 0.2)
        let scanner = BookRegistrationViewModel()
        scanner.state = .notFound

        let task = Task { await scanner.handleDetectedCode("9784478025819") }
        await waitUntil { scanner.isProcessing }

        XCTAssertEqual(scanner.state, .scanning)
        _ = await task.value
    }

    @MainActor
    func test_確認画面から戻るとスキャナーを作り直して読み取りを始める() async throws {
        let log = ScannerLog()
        let model = ScannerNavigationModel()
        try show(ScannerNavigationView(model: model) { FakeScannerContainer(log: log) })
        await waitUntil { log.started.count == 1 }
        XCTAssertNotNil(log.started[0].parent)

        model.path = [1]
        await waitUntil { log.started[0].parent == nil }
        model.path = []
        await waitUntil { log.started.count == 2 }

        XCTAssertFalse(log.started[0] === log.started[1])
        XCTAssertNotNil(log.started[1].view.window)
    }

    // MARK: - 著者名の役割表記

    func test_著者名の末尾の役割表記と空白を取り除く() async throws {
        let cases = [
            ("スティーブン・R・コヴィー 著", "スティーブン・R・コヴィー"),
            ("山田太郎編著", "山田太郎"),
            ("山田太郎, 鈴木花子 共著", "山田太郎, 鈴木花子"),
            ("岸見一郎, 古賀史健著", "岸見一郎, 古賀史健"),
            ("Kent Beck", "Kent Beck"),
        ]
        for (raw, expected) in cases {
            stubBookInfo(isbn: "9784478025819", creator: raw)
            let info = try await NDLSearchService.fetchBookInfo(isbn: "9784478025819")
            XCTAssertEqual(info?.author, expected, "元の表記：\(raw)")
        }
    }

    // MARK: - メモの保存

    @MainActor
    func test_保存が続けて呼ばれても同じ日のメモは1件のまま() throws {
        let context = try makeContext()
        let book = Book(title: "本", author: "著者")
        context.insert(book)
        try context.save()
        let editor = MemoEditorViewModel(book: book)

        editor.items = [MemoFormItem(text: "1回目")]
        _ = editor.save(context: context)
        editor.items = [MemoFormItem(text: "2回目")]
        _ = editor.save(context: context)

        let memos = try context.fetch(FetchDescriptor<MemoEntry>())
        XCTAssertEqual(memos.map(\.contentItems), [["2回目"]])
        XCTAssertEqual(book.memoEntries.count, 1)
    }

    @MainActor
    func test_過去のメモの編集では今日と表示しない() throws {
        let context = try makeContext()
        let (book, todayMemo) = try insertBook(in: context)
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: todayMemo.date))
        let pastMemo = MemoEntry(date: yesterday, contentItems: ["昨日のメモ"])
        context.insert(pastMemo)
        pastMemo.book = book
        book.memoEntries.append(pastMemo)
        try context.save()

        let today = MemoEditorViewModel(book: book)
        XCTAssertEqual(today.screenTitle, "今日のメモ")
        XCTAssertEqual(today.editingLabel, "本日分を編集しています")

        let past = MemoEditorViewModel(book: book, referenceDate: pastMemo.date)
        XCTAssertEqual(past.screenTitle, "メモの編集")
        XCTAssertEqual(past.editingLabel, "この日のメモを編集しています")

        let newMemo = MemoEditorViewModel(book: Book(title: "別の本", author: "著者"))
        XCTAssertEqual(newMemo.screenTitle, "今日のメモ")
        XCTAssertNil(newMemo.editingLabel)
    }

    // MARK: - 今日のアドバイス

    @MainActor
    func test_作り直しの間と失敗時は前のアドバイスより状態を優先する() async throws {
        let context = try makeContext()
        let (book, memo) = try insertBook(in: context)
        memo.dailyAdvice = "前の助言"
        let viewModel = BookDetailViewModel(book: book, adviceStore: AdviceGenerationStore())
        XCTAssertEqual(viewModel.adviceDisplayState(for: memo), .success("前の助言"))

        stub("/advice", json: "{}", statusCode: 500, delay: 0.2)
        viewModel.triggerAdviceGeneration(for: memo, context: context)
        XCTAssertEqual(viewModel.adviceDisplayState(for: memo), .generating)
        await waitUntil { viewModel.adviceDisplayState(for: memo) == .failed(.apiFailure) }
        XCTAssertEqual(memo.dailyAdvice, "前の助言")

        stub("/advice", json: #"{"advice":"新しい助言"}"#)
        viewModel.triggerAdviceGeneration(for: memo, context: context)
        await waitUntil { viewModel.adviceDisplayState(for: memo) == .success("新しい助言") }
    }

    @MainActor
    func test_生成中にメモを直した場合は新しい内容のアドバイスが残る() async throws {
        let context = try makeContext()
        let (book, memo) = try insertBook(in: context)
        let store = AdviceGenerationStore()
        let viewModel = BookDetailViewModel(book: book, adviceStore: store)

        stub("/advice", json: #"{"advice":"古い助言"}"#, delay: 0.2)
        viewModel.triggerAdviceGeneration(for: memo, context: context)
        await waitUntil { URLProtocolStub.requestedPaths.count == 1 }

        memo.contentItems = ["書き直したメモ"]
        stub("/advice", json: #"{"advice":"新しい助言"}"#)
        viewModel.triggerAdviceGeneration(for: memo, context: context)
        await waitUntil { store.state(for: memo.id) == .idle }

        XCTAssertEqual(memo.dailyAdvice, "新しい助言")
        XCTAssertEqual(URLProtocolStub.requestedPaths, ["/advice", "/advice"])
    }

    @MainActor
    func test_生成に失敗した状態は画面を開き直しても残る() async throws {
        let context = try makeContext()
        let (book, memo) = try insertBook(in: context)
        let store = AdviceGenerationStore()
        stub("/advice", json: "{}", statusCode: 500)

        BookDetailViewModel(book: book, adviceStore: store).triggerAdviceGeneration(for: memo, context: context)
        await waitUntil { store.state(for: memo.id) != .generating }

        let reopened = BookDetailViewModel(book: book, adviceStore: store)
        XCTAssertEqual(reopened.adviceDisplayState(for: memo), .failed(.apiFailure))
    }

    @MainActor
    func test_生成中にメモを削除しても失敗せず結果を捨てる() async throws {
        let context = try makeContext()
        let (book, memo) = try insertBook(in: context)
        let memoID = memo.id
        let store = AdviceGenerationStore()
        let viewModel = BookDetailViewModel(book: book, adviceStore: store)

        stub("/advice", json: #"{"advice":"助言"}"#, delay: 0.2)
        viewModel.triggerAdviceGeneration(for: memo, context: context)
        await waitUntil { URLProtocolStub.requestedPaths.count == 1 }
        viewModel.requestDelete(memo)
        viewModel.confirmDelete(context: context)
        try await Task.sleep(nanoseconds: 400_000_000)

        XCTAssertEqual(store.state(for: memoID), .idle)
        XCTAssertTrue(try context.fetch(FetchDescriptor<MemoEntry>()).isEmpty)
    }

    // MARK: - 要約

    @MainActor
    func test_要約の生成中に本を削除しても失敗せず結果を捨てる() async throws {
        let context = try makeContext()
        let (book, memo) = try insertBook(in: context)
        let viewModel = SummaryViewModel(book: book)

        stub("/summarize", json: #"{"summary":"要約"}"#, delay: 0.2)
        let task = Task { await viewModel.generateSummary(context: context) }
        await waitUntil { URLProtocolStub.requestedPaths.count == 1 }
        context.delete(memo)
        context.delete(book)
        try context.save()
        await task.value

        XCTAssertNil(viewModel.failureReason)
        XCTAssertFalse(viewModel.isGenerating)
        XCTAssertTrue(try context.fetch(FetchDescriptor<Book>()).isEmpty)
    }

    // MARK: - 同じ日の2回目の対話

    @MainActor
    func test_同じ日に対話し直すと記録を新しい内容で置き換える() async throws {
        let context = try makeContext()
        let (book, memo) = try insertBook(in: context)
        let otherDay = ConversationLog(
            date: memo.date.addingTimeInterval(-86_400 * 3),
            turns: [ConversationTurn(question: "別の日", answer: "残す")]
        )
        context.insert(otherDay)
        otherDay.book = book
        book.conversationLogs.append(otherDay)
        // 以前の版で同じ日に2件できていた状態
        for text in ["古い1", "古い2"] {
            let log = ConversationLog(date: memo.date, turns: [ConversationTurn(question: text, answer: text)])
            context.insert(log)
            log.book = book
            book.conversationLogs.append(log)
        }
        try context.save()

        try await finishOneTurnChat(book: book, memo: memo, context: context, answer: "新しい回答")

        let logs = try context.fetch(FetchDescriptor<ConversationLog>())
        let sameDay = logs.filter { Calendar.current.isDate($0.date, inSameDayAs: memo.date) }
        XCTAssertEqual(logs.count, 2)
        XCTAssertEqual(sameDay.map { $0.turns.map(\.answer) }, [["新しい回答"]])
        let shown = BookDetailViewModel(book: book, adviceStore: AdviceGenerationStore()).conversationLog(for: memo)
        XCTAssertEqual(shown?.turns.first?.answer, "新しい回答")
    }

    @MainActor
    func test_2回目の対話が1往復もなければ前の記録を残す() async throws {
        let context = try makeContext()
        let (book, memo) = try insertBook(in: context)
        try await finishOneTurnChat(book: book, memo: memo, context: context, answer: "1回目")

        let second = AIChatViewModel(book: book, memo: memo, context: context, onAdviceNeeded: { _ in })
        second.endConversation()

        let logs = try context.fetch(FetchDescriptor<ConversationLog>())
        XCTAssertEqual(logs.map { $0.turns.map(\.answer) }, [["1回目"]])
    }

    // MARK: - 入力の上限（NF-03）

    func test_上限ちょうどは送信し超えたら送信しない() async throws {
        stub("/advice", json: #"{"advice":"助言"}"#)
        let client = CloudflareWorkersClient.shared
        let title = String(repeating: "題", count: 500)
        let memo = String(repeating: "😀", count: 20_000)

        _ = try await client.generateAdvice(bookTitle: title, memoContent: memo, conversationTurns: [])
        XCTAssertEqual(URLProtocolStub.requestedPaths, ["/advice"])

        await assertInputTooLong {
            _ = try await client.generateAdvice(bookTitle: title + "題", memoContent: "メモ", conversationTurns: [])
        }
        await assertInputTooLong {
            _ = try await client.chat(bookTitle: "本", memoContent: memo + "あ", conversationHistory: [])
        }
        XCTAssertEqual(URLProtocolStub.requestedPaths, ["/advice"])
    }

    func test_要約は合計文字数と件数の上限を超えたら送信しない() async throws {
        stub("/summarize", json: #"{"summary":"要約"}"#)
        let client = CloudflareWorkersClient.shared
        // 題名1文字＋（日付10文字＋本文）×5件で合計を数える
        let long = String(repeating: "あ", count: 19_989)
        let atLimit = Array(repeating: (date: Date(), content: long), count: 5)  // 1＋19,999×5＝99,996文字

        _ = try await client.summarize(bookTitle: "本", memos: atLimit, conversationLogs: [])
        XCTAssertEqual(URLProtocolStub.requestedPaths, ["/summarize"])

        await assertInputTooLong {
            let log = (date: Date(), turns: [ConversationTurn(question: "", answer: "")])  // 日付10文字で超える
            _ = try await client.summarize(bookTitle: "本", memos: atLimit, conversationLogs: [log])
        }
        await assertInputTooLong {
            let memos = Array(repeating: (date: Date(), content: "a"), count: 1_001)
            _ = try await client.summarize(bookTitle: "本", memos: memos, conversationLogs: [])
        }
        XCTAssertEqual(URLProtocolStub.requestedPaths, ["/summarize"])
    }

    func test_上限超過は専用の文言になり再試行を出さない() {
        XCTAssertEqual(APIError.inputTooLong.chatFailureReason, .inputTooLong)
        XCTAssertEqual(APIError.inputTooLong.summaryFailureReason, .inputTooLong)
        XCTAssertEqual(APIError.inputTooLong.adviceFailureReason, .inputTooLong)
        XCTAssertFalse(SummaryFailureReason.inputTooLong.showsRetryButton)
        XCTAssertFalse(AdviceFailureReason.inputTooLong.showsRetryButton)
    }

    // MARK: - 日付と表紙の色

    func test_日付は端末の暦や地域によらず西暦と半角数字になる() throws {
        let timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let date = Date(timeIntervalSince1970: 1_798_000_000)  // 2026-12-23 13:26:40（日本時間）

        XCTAssertEqual(GregorianDateFormatter.string(from: date, format: "yyyy-MM-dd", timeZone: timeZone), "2026-12-23")
        XCTAssertEqual(GregorianDateFormatter.string(from: date, format: "yyyy年M月d日", timeZone: timeZone), "2026年12月23日")
    }

    @MainActor
    func test_表紙の代わりの色は題名ごとに固定される() {
        // 期待値はFNV-1a（32ビット）を別途計算した値。起動ごとに変わらないことを固定値で確かめる
        XCTAssertEqual(BookCoverView.variantIndex(for: ""), 1)
        XCTAssertEqual(BookCoverView.variantIndex(for: "嫌われる勇気"), 0)
        XCTAssertEqual(BookCoverView.variantIndex(for: "7つの習慣"), 2)
    }

    // MARK: - 補助

    private var window: UIWindow?

    @MainActor
    private func show(_ view: some View) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        self.window = window
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    private var containers: [ModelContainer] = []

    @MainActor
    private func makeContext() throws -> ModelContext {
        let schema = Schema([Book.self, MemoEntry.self, ConversationLog.self])
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        containers.append(container)
        return ModelContext(container)
    }

    @MainActor
    private func insertBook(in context: ModelContext) throws -> (Book, MemoEntry) {
        let book = Book(title: "テスト本", author: "著者")
        let memo = MemoEntry(date: Calendar.current.startOfDay(for: .now), contentItems: ["メモ"])
        context.insert(book)
        context.insert(memo)
        memo.book = book
        book.memoEntries.append(memo)
        try context.save()
        return (book, memo)
    }

    @MainActor
    private func finishOneTurnChat(book: Book, memo: MemoEntry, context: ModelContext, answer: String) async throws {
        stub("/chat", json: #"{"question":"Q"}"#)
        let chat = AIChatViewModel(book: book, memo: memo, context: context, onAdviceNeeded: { _ in })
        chat.startIfNeeded()
        await waitUntil { chat.messages.count == 1 }
        chat.currentInput = answer
        chat.send()
        chat.endConversation()
    }

    private func assertInputTooLong(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ operation: () async throws -> Void
    ) async {
        do {
            try await operation()
            XCTFail("上限超過のエラーになるはずです", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? APIError, .inputTooLong, file: file, line: line)
        }
    }

    private func stub(_ path: String, json: String, statusCode: Int = 200, delay: TimeInterval = 0) {
        URLProtocolStub.stubs[path] = .init(statusCode: statusCode, data: Data(json.utf8), error: nil, delay: delay)
    }

    private func stubBookInfo(isbn: String, creator: String, delay: TimeInterval = 0) {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <searchRetrieveResponse xmlns:dcterms="http://purl.org/dc/terms/" xmlns:dc="http://purl.org/dc/elements/1.1/">
          <records><record><recordData>
            <dcterms:title>テスト本</dcterms:title><dc:creator>\(creator)</dc:creator>
          </recordData></record></records>
        </searchRetrieveResponse>
        """
        URLProtocolStub.stubs["/api/sru"] = .init(statusCode: 200, data: Data(xml.utf8), error: nil, delay: delay)
        URLProtocolStub.stubs["/thumbnail/\(isbn).jpg"] = .init(statusCode: 404, data: Data(), error: nil)
    }

    @MainActor
    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("条件がタイムアウトまでに成立しませんでした", file: file, line: line)
    }
}

/// 読み取りを始めたスキャナーの記録（カメラのないシミュレータでは、空の画面で代用する）
@MainActor
private final class ScannerLog {
    var started: [UIViewController] = []
}

@Observable
private final class ScannerNavigationModel {
    var path: [Int] = []
}

private struct ScannerNavigationView<Root: View>: View {
    @Bindable var model: ScannerNavigationModel
    @ViewBuilder var root: Root

    var body: some View {
        NavigationStack(path: $model.path) {
            root.navigationDestination(for: Int.self) { _ in Text("確認画面") }
        }
    }
}

private struct FakeScannerContainer: UIViewControllerRepresentable {
    let log: ScannerLog

    func makeUIViewController(context: Context) -> ScannerContainerController<UIViewController> {
        ScannerContainerController(makeScanner: { UIViewController() }, onReady: { [log] in log.started.append($0) })
    }

    func updateUIViewController(_ uiViewController: ScannerContainerController<UIViewController>, context: Context) {}
}
