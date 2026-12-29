import Foundation
import SwiftData

/// メモを保存する直前の状態。SCR-05の「元に戻す」に使う（FR-03）
struct MemoSaveUndo: Equatable {
    let memoID: UUID
    /// 画面を開く前の項目。`nil`は新規作成（元に戻すとメモごと消える）
    let originalItems: [String]?
    let originalAdvice: String?
}

/// SCR-06を閉じたときの結果。SCR-05の通知・色づけ・アドバイス生成の判断に使う
enum MemoEditorOutcome {
    /// 内容は開いたときと同じ。何も書かずに閉じた新規メモでは`nil`
    case unchanged(MemoEntry?)
    /// 既存のメモの内容をすべて消して閉じたため、元の内容を残した
    case keptOriginal
    case saved(MemoEntry, addedItemIndices: Set<Int>, undo: MemoSaveUndo)
    case failed
}

// SCR-06 メモ入力画面のViewModel。
// FR-03（2026-12-26更新）：項目ごとの入力フォームから、1枚の紙に書いて改行で項目を分ける方式に変更。
// 画面を閉じた時点で保存する。当日分メモが既存なら末尾へ書き足せる状態で開く
// （1日1件・後勝ち上書きのルールは変更なし）。
@Observable
final class MemoEditorViewModel {
    /// 最後にメモを保存した本のid。同じ日に2冊以上書いたとき、本棚のボタンの対象を決めるために使う
    static let lastWrittenBookIDKey = "lastWrittenBookID"

    let book: Book
    let normalizedDate: Date
    /// 紙に書かれている文字列。改行で区切った1行が1項目になる
    var text: String

    /// 画面を開いた時点の項目。`nil`は、その日のメモがまだないことを表す
    private let originalItems: [String]?
    private let originalAdvice: String?
    /// 当日のメモを対象にしているか。編集中に日付が変わっても見出しが変わらないよう、開いた時点で決める
    private let isForToday: Bool
    private var hasClosed = false

    init(book: Book, referenceDate: Date = .now) {
        self.book = book
        let normalized = Calendar.current.startOfDay(for: referenceDate)
        self.normalizedDate = normalized
        self.isForToday = Calendar.current.isDateInToday(normalized)

        let existing = book.memo(on: normalized)
        self.originalItems = existing?.contentItems
        self.originalAdvice = existing?.dailyAdvice
        // 既存のメモには末尾に空の行を足し、開いてすぐ書き足せるようにする
        self.text = existing.map { $0.contentItems.joined(separator: "\n") + "\n" } ?? ""
    }

    /// 見出し。過去のメモを編集アイコンから開いた場合は「今日」と表示しない（basic_design.md SCR-06）
    var screenTitle: String { isForToday ? "今日のメモ" : "メモの編集" }

    /// 「{本のタイトル}・{yyyy年M月d日}」形式（basic_design.md SCR-06表示データ）
    var headerLabel: String {
        "\(book.title)・\(GregorianDateFormatter.string(from: normalizedDate, format: "yyyy年M月d日"))"
    }

    /// 改行で項目に分け、空白だけの行を除く
    static func items(from text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// アプリが背面へ回るときに呼ぶ。画面は開いたまま、書きかけを保存する
    func persistDraft(context: ModelContext) {
        guard !hasClosed, hasChanges else { return }
        write(Self.items(from: text), context: context)
        try? context.save()
    }

    /// 画面を閉じるときに呼ぶ。「完了」と下へ払う操作の両方から呼ばれるため、2回目以降は`nil`を返す
    func close(context: ModelContext) -> MemoEditorOutcome? {
        guard !hasClosed else { return nil }
        hasClosed = true

        guard hasChanges else {
            // 背面へ回ったときに保存した書きかけが残っていれば、開いた時点の状態へ戻す
            restoreOriginal(context: context)
            if originalItems != nil, Self.items(from: text).isEmpty { return .keptOriginal }
            return .unchanged(book.memo(on: normalizedDate))
        }

        let items = Self.items(from: text)
        let memo = write(items, context: context)
        do {
            try context.save()
        } catch {
            return .failed
        }
        let original = originalItems ?? []
        return .saved(
            memo,
            addedItemIndices: Set(items.indices.filter { !original.contains(items[$0]) }),
            undo: MemoSaveUndo(memoID: memo.id, originalItems: originalItems, originalAdvice: originalAdvice)
        )
    }

    /// 「キャンセル」で閉じるときに呼ぶ。書いた内容を保存せず、背面へ回ったときに保存した書きかけも
    /// 開いた時点の状態へ戻す。この後の`close`と`persistDraft`は何もしない
    func cancel(context: ModelContext) {
        guard !hasClosed else { return }
        hasClosed = true
        restoreOriginal(context: context)
    }

    /// 保存する内容があるか。すべて消した場合は、既存のメモを守るため「変更なし」とみなす。
    /// 以前の版で1項目の中に改行を入れたメモも、書き換えなければ項目を分けない。
    /// 「キャンセル」で破棄の確認を出すかどうかにも使う
    var hasChanges: Bool {
        let items = Self.items(from: text)
        guard !items.isEmpty else { return false }
        return items != Self.items(from: (originalItems ?? []).joined(separator: "\n"))
    }

    /// その日のメモがあれば上書きし、なければ作る。保存先は毎回探し直し、1冊1日1件を保つ
    @discardableResult
    private func write(_ items: [String], context: ModelContext) -> MemoEntry {
        if let existing = book.memo(on: normalizedDate) {
            existing.contentItems = items
            return existing
        }
        let newMemo = MemoEntry(date: normalizedDate, contentItems: items)
        context.insert(newMemo)
        newMemo.book = book  // iOS 17では、insert前に渡すと二重登録でクラッシュする
        book.memoEntries.append(newMemo)
        return newMemo
    }

    private func restoreOriginal(context: ModelContext) {
        guard let memo = book.memo(on: normalizedDate) else { return }
        if let originalItems {
            guard memo.contentItems != originalItems else { return }
            memo.contentItems = originalItems
        } else {
            book.memoEntries.removeAll { $0.id == memo.id }
            context.delete(memo)
        }
        try? context.save()
    }
}
