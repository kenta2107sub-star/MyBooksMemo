import Foundation

// 本登録フロー（SCR-02→SCR-04→SCR-03）の間で受け渡す入力途中の値。
// architecture.md 6.1のBookプロパティ名に合わせているが、
// 登録完了前は`Book`インスタンス化前の「下書き」のため、値型として別に定義する。
struct BookDraft: Hashable {
    var title: String = ""
    var author: String = ""
    var coverImageData: Data? = nil
    /// スキャンで読み取ったISBN-13。手入力だけで登録する場合はnil
    var isbn: String? = nil

    /// 登録する`Book`を作る。著者が未入力の場合は「著者不明」とする（FR-02）
    func makeBook(createdAt: Date = .now) -> Book {
        Book(
            title: title,
            author: author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "著者不明" : author,
            isbn: isbn,
            coverImageData: coverImageData,
            createdAt: createdAt
        )
    }
}
