import Foundation
import SwiftData

/// SCR-05 本詳細画面のタブ（メモ一覧／要約）
enum DetailTab: String, CaseIterable, Identifiable {
    case memos = "メモ一覧"
    case summary = "要約"
    var id: String { rawValue }
}

/// FR-09の生成状態（UI層のみで保持。モデルの永続プロパティではない。detailed_design.md 1-4・3-2）
enum AdviceGenerationState: Equatable {
    case idle
    case generating
    case failed(AdviceFailureReason)
}

/// 「今日のアドバイス」付箋（常時表示）に表示する内容を一意に決める統合状態
enum AdviceDisplayState: Equatable {
    case notTriggered
    case generating
    case success(String)
    case failed(AdviceFailureReason)
}

/// requirements.md FR-09異常系・basic_design.md Section 7（ERR-15〜17・20）に対応
enum AdviceFailureReason: CaseIterable, Equatable {
    case apiFailure
    case offline
    case rateLimited
    case inputTooLong

    var message: String {
        switch self {
        case .apiFailure: return "アドバイスの生成に失敗しました"
        case .offline: return "インターネットに接続されていないためアドバイスを生成できませんでした"
        case .rateLimited: return "本日のアドバイス生成の利用上限に達しました"
        case .inputTooLong: return "本の題名かメモが長すぎるため、アドバイスを生成できませんでした（題名500文字、メモ20,000文字まで）"
        }
    }

    /// ERR-17（無料枠超過）とERR-20（上限超過）は、押し直しても解消しないため「再試行」を表示しない
    var showsRetryButton: Bool { self != .rateLimited && self != .inputTooLong }
}

/// FR-09の生成状態を、画面を閉じて開き直しても保つための入れ物（アプリ終了で消える）。
/// 画面ごとに持つと、生成中や失敗後に本棚へ戻った時点で状態と「再試行」ボタンが失われる。
@Observable
@MainActor
final class AdviceGenerationStore {
    static let shared = AdviceGenerationStore()

    private var states: [UUID: AdviceGenerationState] = [:]
    /// メモごとの最新の要求。古い要求の結果で新しい内容の結果を上書きしないために使う
    private var latestRequestIDs: [UUID: UUID] = [:]

    func state(for memoID: UUID) -> AdviceGenerationState {
        states[memoID] ?? .idle
    }

    /// 生成を始め、この要求を表すIDを返す
    func begin(for memoID: UUID) -> UUID {
        let requestID = UUID()
        latestRequestIDs[memoID] = requestID
        states[memoID] = .generating
        return requestID
    }

    func isLatest(_ requestID: UUID, for memoID: UUID) -> Bool {
        latestRequestIDs[memoID] == requestID
    }

    /// 最新の要求の結果だけを反映する
    func finish(_ requestID: UUID, for memoID: UUID, state: AdviceGenerationState) {
        guard isLatest(requestID, for: memoID) else { return }
        latestRequestIDs[memoID] = nil
        states[memoID] = state
    }

    /// メモの削除時に呼ぶ。応答待ちの要求の結果も以後は反映しない
    func remove(memoID: UUID) {
        latestRequestIDs[memoID] = nil
        states[memoID] = nil
    }
}

// SCR-05 本詳細画面（メモ一覧タブ）のViewModel。
// @MainActor：FR-09の非同期アドバイス生成後の状態更新を安全にUIスレッドで行うため、
// クラス全体をMainActorに隔離する。
@Observable
@MainActor
final class BookDetailViewModel {
    let book: Book
    var selectedTab: DetailTab = .memos

    var memoPendingDeletion: MemoEntry?
    var isShowingDeleteConfirmation = false

    /// FR-09：MemoEntry.idをキーにした一時的な生成状態（detailed_design.md 1-4・3-2）
    private let adviceStore: AdviceGenerationStore

    /// 唯一の呼び出し元`BookDetailView.init(book:)`は`@MainActor`のViewのため、この初期化子を
    /// `nonisolated`にする必要はない。
    init(book: Book, adviceStore: AdviceGenerationStore? = nil) {
        self.book = book
        self.adviceStore = adviceStore ?? .shared
    }

    /// 日付降順で並べたメモ一覧
    var sortedMemos: [MemoEntry] {
        book.memoEntries.sorted { $0.date > $1.date }
    }

    var hasMemos: Bool { !book.memoEntries.isEmpty }

    /// FR-08：同一book・同一dateのConversationLogを探す。存在すればメモカードの振り返りアイコンを活性にする
    func conversationLog(for memo: MemoEntry) -> ConversationLog? {
        book.conversationLogs.first { Calendar.current.isDate($0.date, inSameDayAs: memo.date) }
    }

    /// DLG-02：メモカードの左スワイプ→「削除」タップ時に呼ばれる
    func requestDelete(_ memo: MemoEntry) {
        memoPendingDeletion = memo
        isShowingDeleteConfirmation = true
    }

    /// 「削除する」タップ → 対象メモを削除する。
    /// detailed_design.md 1-3：同一book・同一dateのConversationLogも連動削除する（cachedSummaryは保持）
    func confirmDelete(context: ModelContext) {
        guard let memo = memoPendingDeletion else { return }
        let targetDate = memo.date

        book.conversationLogs
            .filter { Calendar.current.isDate($0.date, inSameDayAs: targetDate) }
            .forEach { context.delete($0) }

        adviceStore.remove(memoID: memo.id)
        context.delete(memo)
        try? context.save()

        memoPendingDeletion = nil
        isShowingDeleteConfirmation = false
    }

    /// 「キャンセル」タップ → 何もせずメモ一覧に留まる
    func cancelDelete() {
        memoPendingDeletion = nil
        isShowingDeleteConfirmation = false
    }

    // MARK: - FR-09：今日のアドバイス（detailed_design.md 3-2）

    func adviceDisplayState(for memo: MemoEntry) -> AdviceDisplayState {
        // 作り直しの間と失敗時は、書き直す前の内容へのアドバイスが残っていても状態の方を見せる
        switch adviceStore.state(for: memo.id) {
        case .idle: return memo.dailyAdvice.map(AdviceDisplayState.success) ?? .notTriggered
        case .generating: return .generating
        case .failed(let reason): return .failed(reason)
        }
    }

    /// メモ内容（＋対話ログがあれば対話内容）をもとに「今日のアドバイス」をバックグラウンドで生成する。
    /// 呼び出し元（MemoEditorView：対話スキップ時、AIChatViewModel：対話終了時）の画面遷移はブロックしない。
    func triggerAdviceGeneration(for memo: MemoEntry, context: ModelContext) {
        // 生成中にメモが書き直された場合も新しい内容で要求し直し、最後の要求の結果だけを使う
        let memoID = memo.id
        let store = adviceStore
        let requestID = store.begin(for: memoID)

        let bookTitle = memo.book?.title ?? book.title
        let memoContent = memo.joinedContentForAI
        let conversationTurns = conversationLog(for: memo)?.turns ?? []

        Task { @MainActor in
            guard NetworkReachability.isConnected else {
                store.finish(requestID, for: memoID, state: .failed(.offline))
                return
            }
            do {
                let response = try await CloudflareWorkersClient.shared.generateAdvice(
                    bookTitle: bookTitle,
                    memoContent: memoContent,
                    conversationTurns: conversationTurns
                )
                guard store.isLatest(requestID, for: memoID) else { return }
                // 応答を待つ間に本ごと削除されていることがある。削除済みのモデルには触れず、
                // 保存先に残っているメモだけを更新する
                var descriptor = FetchDescriptor<MemoEntry>(predicate: #Predicate { $0.id == memoID })
                descriptor.fetchLimit = 1
                if let storedMemo = try? context.fetch(descriptor).first {
                    storedMemo.dailyAdvice = response.advice
                    try? context.save()
                }
                store.finish(requestID, for: memoID, state: .idle)
            } catch let error as APIError {
                store.finish(requestID, for: memoID, state: .failed(error.adviceFailureReason))
            } catch {
                store.finish(requestID, for: memoID, state: .failed(.apiFailure))
            }
        }
    }
}
