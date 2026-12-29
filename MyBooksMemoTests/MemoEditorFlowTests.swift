import XCTest
import SwiftData
import SwiftUI
@testable import MyBooksMemo

// 2026-12-26の変更（1枚の紙に書く・閉じたら保存・元に戻す・本棚のボタン）のテスト。
// 通信はURLProtocolStubで遮断し、実ネットワークへは到達させない。
@MainActor
final class MemoEditorFlowTests: XCTestCase {
    private var context: ModelContext!
    private var book: Book!

    override func setUp() async throws {
        try await super.setUp()
        URLProtocol.registerClass(URLProtocolStub.self)
        URLProtocolStub.reset()
        URLProtocolStub.stubs["/advice"] = .init(statusCode: 200, data: Data(#"{"advice":"新しい助言"}"#.utf8), error: nil)

        let container = try ModelContainer(
            for: Schema([Book.self, MemoEntry.self, ConversationLog.self]),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        context = ModelContext(container)
        book = try addBook("本")
    }

    override func tearDown() async throws {
        URLProtocol.unregisterClass(URLProtocolStub.self)
        try await super.tearDown()
    }

    // MARK: - 紙と項目の変換

    func test_改行で項目に分け空白だけの行を除く() {
        XCTAssertEqual(MemoEditorViewModel.items(from: "一つ目\n\n 　\n二つ目\r\n三つ目\n"), ["一つ目", "二つ目", "三つ目"])
        XCTAssertEqual(MemoEditorViewModel.items(from: "\n 　\n"), [])
    }

    func test_既存のメモは末尾に空の行を足して開く() throws {
        XCTAssertEqual(MemoEditorViewModel(book: book).text, "")
        try addMemo(["一つ目", "二つ目"], to: book)
        XCTAssertEqual(MemoEditorViewModel(book: book).text, "一つ目\n二つ目\n")
    }

    // MARK: - 閉じたときの保存

    func test_書き足して閉じると保存し足した項目を返す() throws {
        let memo = try addMemo(["一つ目"], advice: "前の助言", to: book)
        let editor = MemoEditorViewModel(book: book)
        editor.text += "二つ目\n三つ目"

        guard case .saved(let saved, let added, let undo) = editor.close(context: context) else {
            return XCTFail("保存されなかった")
        }
        XCTAssertEqual(saved.id, memo.id)
        XCTAssertEqual(memo.contentItems, ["一つ目", "二つ目", "三つ目"])
        XCTAssertEqual(added, [1, 2])
        XCTAssertEqual(undo, MemoSaveUndo(memoID: memo.id, originalItems: ["一つ目"], originalAdvice: "前の助言"))
        XCTAssertNil(editor.close(context: context), "2回目は何もしない")
    }

    func test_何も書かずに閉じるとメモを作らない() throws {
        let editor = MemoEditorViewModel(book: book)
        editor.text = "\n 　"
        guard case .unchanged(nil) = editor.close(context: context) else { return XCTFail("変更なしにならなかった") }
        XCTAssertTrue(try fetchMemos().isEmpty)
    }

    func test_すべて消して閉じると元のメモを残す() throws {
        let memo = try addMemo(["残す"], to: book)
        let editor = MemoEditorViewModel(book: book)
        editor.text = ""
        guard case .keptOriginal = editor.close(context: context) else { return XCTFail("元のメモを残さなかった") }
        XCTAssertEqual(memo.contentItems, ["残す"])
    }

    func test_改行入りの古い項目は書き換えなければ分けない() throws {
        let memo = try addMemo(["一行目\n二行目", "別の項目"], to: book)
        guard case .unchanged(let unchanged?) = MemoEditorViewModel(book: book).close(context: context) else {
            return XCTFail("変更なしにならなかった")
        }
        XCTAssertEqual(unchanged.id, memo.id)
        XCTAssertEqual(memo.contentItems, ["一行目\n二行目", "別の項目"])
    }

    func test_背面で保存した書きかけを消して閉じると開く前へ戻る() throws {
        let newEditor = MemoEditorViewModel(book: book)
        newEditor.text = "書きかけ"
        newEditor.persistDraft(context: context)
        XCTAssertEqual(try fetchMemos().map(\.contentItems), [["書きかけ"]])
        newEditor.text = ""
        guard case .unchanged(nil) = newEditor.close(context: context) else { return XCTFail("変更なしにならなかった") }
        XCTAssertTrue(try fetchMemos().isEmpty)
        XCTAssertTrue(book.memoEntries.isEmpty)

        let memo = try addMemo(["元の内容"], to: book)
        let editor = MemoEditorViewModel(book: book)
        editor.text += "書きかけ"
        editor.persistDraft(context: context)
        XCTAssertEqual(memo.contentItems, ["元の内容", "書きかけ"])
        editor.text = "元の内容"
        guard case .unchanged = editor.close(context: context) else { return XCTFail("変更なしにならなかった") }
        XCTAssertEqual(memo.contentItems, ["元の内容"])
    }

    // MARK: - キャンセル

    func test_キャンセルすると書いた内容を保存しない() throws {
        let newEditor = MemoEditorViewModel(book: book)
        newEditor.text = "書いたが不要"
        newEditor.cancel(context: context)
        XCTAssertNil(newEditor.close(context: context), "画面が消えるときの保存は動かない")
        newEditor.persistDraft(context: context)
        XCTAssertTrue(try fetchMemos().isEmpty)

        let memo = try addMemo(["元の内容"], advice: "前の助言", to: book)
        let editor = MemoEditorViewModel(book: book)
        editor.text = "書き換えた内容"
        editor.cancel(context: context)
        XCTAssertNil(editor.close(context: context))
        XCTAssertEqual(memo.contentItems, ["元の内容"])
        XCTAssertEqual(memo.dailyAdvice, "前の助言")
    }

    func test_背面で保存した書きかけもキャンセルで開く前へ戻る() throws {
        let newEditor = MemoEditorViewModel(book: book)
        newEditor.text = "書きかけ"
        newEditor.persistDraft(context: context)
        XCTAssertEqual(try fetchMemos().count, 1)
        newEditor.cancel(context: context)
        XCTAssertTrue(try fetchMemos().isEmpty)
        XCTAssertTrue(book.memoEntries.isEmpty)

        let memo = try addMemo(["元の内容"], to: book)
        let editor = MemoEditorViewModel(book: book)
        editor.text += "書きかけ"
        editor.persistDraft(context: context)
        XCTAssertEqual(memo.contentItems, ["元の内容", "書きかけ"])
        editor.cancel(context: context)
        XCTAssertEqual(memo.contentItems, ["元の内容"])
    }

    func test_失う内容があるときだけ破棄の確認を出す() throws {
        let newEditor = MemoEditorViewModel(book: book)
        XCTAssertFalse(newEditor.hasChanges)
        newEditor.text = "\n 　"
        XCTAssertFalse(newEditor.hasChanges)
        newEditor.text = "一言"
        XCTAssertTrue(newEditor.hasChanges)

        try addMemo(["元の内容"], to: book)
        let editor = MemoEditorViewModel(book: book)
        XCTAssertFalse(editor.hasChanges)
        editor.text += "書き足し"
        XCTAssertTrue(editor.hasChanges)
        editor.text = ""
        XCTAssertFalse(editor.hasChanges, "すべて消しただけなら、閉じても元のメモが残る")
    }

    // MARK: - 閉じた後の通知とアドバイス

    func test_内容が変わったときだけアドバイスを作り直す() async throws {
        let memo = try addMemo(["一つ目"], advice: "前の助言", to: book)
        let detail = makeDetail()

        detail.handle(try close(), context: context)
        XCTAssertEqual(detail.notice?.message, "変更はありません")
        XCTAssertNil(detail.notice?.undo)
        XCTAssertEqual(detail.adviceDisplayState(for: memo), .success("前の助言"))
        XCTAssertEqual(detail.savedCount, 0)

        detail.handle(try close(adding: "二つ目"), context: context)
        XCTAssertEqual(detail.notice?.message, "保存しました")
        XCTAssertEqual(detail.highlight, MemoHighlight(memoID: memo.id, itemIndices: [1]))
        XCTAssertEqual(detail.savedCount, 1)
        XCTAssertEqual(detail.adviceDisplayState(for: memo), .generating)
        await waitUntil { detail.adviceDisplayState(for: memo) == .success("新しい助言") }
        XCTAssertEqual(URLProtocolStub.requestedPaths, ["/advice"])
    }

    func test_アドバイスがないメモは変更なしでも生成する() async throws {
        let memo = try addMemo(["一つ目"], to: book)
        let detail = makeDetail()
        detail.handle(try close(), context: context)
        await waitUntil { detail.adviceDisplayState(for: memo) == .success("新しい助言") }
    }

    func test_元に戻すと内容とアドバイスが保存前へ戻り後の応答を捨てる() async throws {
        let memo = try addMemo(["一つ目"], advice: "前の助言", to: book)
        URLProtocolStub.stubs["/advice"] = .init(
            statusCode: 200, data: Data(#"{"advice":"新しい助言"}"#.utf8), error: nil, delay: 0.2
        )
        let detail = makeDetail()
        detail.handle(try close(adding: "二つ目"), context: context)
        await waitUntil { URLProtocolStub.requestedPaths.count == 1 }

        detail.undoSave(context: context)
        try await Task.sleep(nanoseconds: 400_000_000)

        XCTAssertEqual(memo.contentItems, ["一つ目"])
        XCTAssertEqual(detail.adviceDisplayState(for: memo), .success("前の助言"))
        XCTAssertEqual(detail.notice?.message, "元に戻しました")
        XCTAssertNil(detail.notice?.undo)
        XCTAssertNil(detail.highlight)
    }

    func test_新しいメモの保存を元に戻すとメモが消える() async throws {
        let detail = makeDetail()
        detail.handle(try close(adding: "書いたが不要"), context: context)
        await waitUntil { URLProtocolStub.requestedPaths.count == 1 }  // 次のテストへ通信を残さない
        XCTAssertEqual(try fetchMemos().count, 1)

        detail.undoSave(context: context)

        XCTAssertTrue(try fetchMemos().isEmpty)
        XCTAssertFalse(detail.hasMemos)
    }

    // MARK: - 本棚のボタン

    func test_本棚のボタンは最後にメモを書いた本を選ぶ() throws {
        context.delete(book)
        try context.save()
        let old = try addBook("古い本", registeredDaysAgo: 3)
        let middle = try addBook("中の本", registeredDaysAgo: 2)
        let new = try addBook("新しい本", registeredDaysAgo: 1)
        let shelf = BookshelfViewModel(context: context)

        XCTAssertEqual(shelf.quickMemoBook(lastWrittenBookID: "")?.id, new.id, "メモがなければ最後に登録した本")

        try addMemo(["昨日"], daysAgo: 1, to: middle)
        XCTAssertEqual(shelf.quickMemoBook(lastWrittenBookID: old.id.uuidString)?.id, middle.id)

        try addMemo(["今日"], to: old)
        XCTAssertEqual(shelf.quickMemoBook(lastWrittenBookID: middle.id.uuidString)?.id, old.id)

        try addMemo(["今日"], to: middle)
        XCTAssertEqual(shelf.quickMemoBook(lastWrittenBookID: old.id.uuidString)?.id, old.id, "同じ日なら最後に保存した本")
        XCTAssertEqual(shelf.quickMemoBook(lastWrittenBookID: middle.id.uuidString)?.id, middle.id)
    }

    // MARK: - 画面

    func test_シートで開くと入力欄が選ばれ項目ごとに印が付く() async throws {
        try addMemo(["一つ目", "二つ目"], to: book)
        let editor = MemoEditorView(book: book).modelContext(context)
        let root = UIHostingController(rootView: Color.clear.sheet(isPresented: .constant(true)) { editor })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        // CIのシミュレータは、最初の描画の準備だけで20秒以上かかることがある
        await waitUntil(seconds: 120) { self.findPaper(in: window)?.isFirstResponder == true }

        let paper = try XCTUnwrap(findPaper(in: window))
        paper.layoutIfNeeded()
        XCTAssertEqual(paper.selectedRange, NSRange(location: 8, length: 0), "末尾の空の行にカーソルを置く")
        XCTAssertGreaterThan(paper.bounds.height, 100)
        XCTAssertEqual(paper.bulletLabels.count, 3)
        let tops = paper.bulletLabels.map(\.frame.minY)
        XCTAssertEqual(tops, tops.sorted())
        XCTAssertEqual(Set(tops).count, 3, "印が重ならない")
        XCTAssertTrue(paper.bulletLabels.allSatisfy { $0.frame.height > 0 && $0.frame.height < 60 })
    }

    // MARK: - 準備

    private func makeDetail() -> BookDetailViewModel {
        BookDetailViewModel(book: book, adviceStore: AdviceGenerationStore())
    }

    private func close(adding line: String = "") throws -> MemoEditorOutcome {
        let editor = MemoEditorViewModel(book: book)
        editor.text += line
        return try XCTUnwrap(editor.close(context: context))
    }

    private func addBook(_ title: String, registeredDaysAgo days: Double = 0) throws -> Book {
        let book = Book(title: title, author: "著者", createdAt: .now.addingTimeInterval(-86_400 * days))
        context.insert(book)
        try context.save()
        return book
    }

    @discardableResult
    private func addMemo(_ items: [String], advice: String? = nil, daysAgo: Int = 0, to book: Book) throws -> MemoEntry {
        let today = Calendar.current.startOfDay(for: .now)
        let date = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -daysAgo, to: today))
        let memo = MemoEntry(date: date, contentItems: items, dailyAdvice: advice)
        context.insert(memo)
        memo.book = book  // iOS 17では、insert前に渡すと二重登録でクラッシュする
        book.memoEntries.append(memo)
        try context.save()
        return memo
    }

    private func fetchMemos() throws -> [MemoEntry] {
        try context.fetch(FetchDescriptor<MemoEntry>())
    }

    private func findPaper(in view: UIView) -> PaperTextView? {
        if let paper = view as? PaperTextView { return paper }
        return view.subviews.lazy.compactMap { self.findPaper(in: $0) }.first
    }

    private func waitUntil(
        seconds: TimeInterval = 30,
        _ condition: @escaping @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        // CIの機械が遅いと、スタブの応答でも数秒かかる。条件がそろえばすぐに戻る
        let deadline = Date.now.addingTimeInterval(seconds)
        while Date.now < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("条件がタイムアウトまでに成立しませんでした", file: file, line: line)
    }
}
