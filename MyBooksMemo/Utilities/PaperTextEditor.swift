import SwiftUI
import UIKit

/// SCR-06の「1枚の紙」。改行ごとに行頭へ「・」を表示する入力欄（basic_design.md Section 4 SCR-06）。
/// 開いた時点で末尾にカーソルを置き、キーボードを出す。
/// SwiftUIの`TextEditor`では行頭の印とカーソルの位置を扱えないため、`UITextView`を使う。
/// 「・」は表示だけで、`text`には含めない。
struct PaperTextEditor: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> PaperTextView {
        let view = PaperTextView.make(placeholder: placeholder)
        view.setPlainText(text)
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: PaperTextView, context: Context) {
        context.coordinator.text = $text
        // 日本語の変換中に書き換えると、変換が中断される
        if view.text != text, view.markedTextRange == nil {
            view.setPlainText(text)
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func textViewDidChange(_ textView: UITextView) {
            text.wrappedValue = textView.text
            (textView as? PaperTextView)?.contentDidChange()
        }
    }
}

final class PaperTextView: UITextView {
    private static let bulletWidth: CGFloat = 20
    private static let padding: CGFloat = 14

    private(set) var bulletLabels: [UILabel] = []
    private let placeholderLabel = UILabel()
    private var needsBulletLayout = true
    private var laidOutSize = CGSize.zero
    private var laidOutHeight: CGFloat = 0
    private var hasRequestedFocus = false

    /// 行の位置を正確に得るため、TextKit 1で組み立てる
    static func make(placeholder: String) -> PaperTextView {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)

        let view = PaperTextView(frame: .zero, textContainer: container)
        view.configure(placeholder: placeholder)
        return view
    }

    private var baseAttributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        paragraph.paragraphSpacing = 8
        return [
            .font: UIFont.preferredFont(forTextStyle: .body),
            .foregroundColor: UIColor(BookTheme.textPrimary),
            .paragraphStyle: paragraph
        ]
    }

    private func configure(placeholder: String) {
        backgroundColor = .clear
        tintColor = UIColor(BookTheme.primary)
        adjustsFontForContentSizeCategory = true
        alwaysBounceVertical = true
        textContainer.lineFragmentPadding = 0
        textContainerInset = UIEdgeInsets(
            top: Self.padding,
            left: Self.padding + Self.bulletWidth,
            bottom: Self.padding,
            right: Self.padding
        )
        accessibilityLabel = "メモ"
        accessibilityHint = "改行すると、次の項目になります"

        placeholderLabel.text = placeholder
        placeholderLabel.font = .preferredFont(forTextStyle: .body)
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.textColor = UIColor(BookTheme.textSecondary)
        placeholderLabel.isAccessibilityElement = false
        addSubview(placeholderLabel)
    }

    /// 文字列を入れ替え、カーソルを末尾に置く
    func setPlainText(_ newText: String) {
        attributedText = NSAttributedString(string: newText, attributes: baseAttributes)
        typingAttributes = baseAttributes
        selectedRange = NSRange(location: (newText as NSString).length, length: 0)
        contentDidChange()
    }

    func contentDidChange() {
        // すべて消した後も、行間と文字の大きさを保つ
        if text.isEmpty { typingAttributes = baseAttributes }
        placeholderLabel.isHidden = !text.isEmpty
        needsBulletLayout = true
        setNeedsLayout()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !hasRequestedFocus else { return }
        hasRequestedFocus = true
        DispatchQueue.main.async { [weak self] in
            self?.becomeFirstResponder()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        // 幅や文字の大きさが変わったときも、行の位置が変わる
        if needsBulletLayout || laidOutSize != CGSize(width: bounds.width, height: contentSize.height) {
            needsBulletLayout = false
            laidOutSize = CGSize(width: bounds.width, height: contentSize.height)
            layoutBullets()
        }
        // キーボードが出て高さが縮んだとき、カーソルのある行を見える位置に保つ
        if laidOutHeight != bounds.height {
            laidOutHeight = bounds.height
            if isFirstResponder { scrollRangeToVisible(selectedRange) }
        }
    }

    /// 各項目の先頭の位置（UTF-16単位）
    private var itemStartOffsets: [Int] {
        let content: String = text
        return [0] + content.indices
            .filter { content[$0].isNewline }
            .map { content.index(after: $0).utf16Offset(in: content) }
    }

    private func layoutBullets() {
        let offsets = itemStartOffsets
        while bulletLabels.count < offsets.count {
            let label = UILabel()
            label.text = "・"
            label.textAlignment = .center
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = UIColor(BookTheme.primary)
            label.isAccessibilityElement = false
            addSubview(label)
            bulletLabels.append(label)
        }
        while bulletLabels.count > offsets.count {
            bulletLabels.removeLast().removeFromSuperview()
        }
        for (label, offset) in zip(bulletLabels, offsets) {
            guard let start = self.position(from: beginningOfDocument, offset: offset) else { continue }
            let caret = caretRect(for: start)
            label.frame = CGRect(x: Self.padding, y: caret.minY, width: Self.bulletWidth, height: caret.height)
        }
        if let first = bulletLabels.first {
            placeholderLabel.frame = CGRect(
                x: textContainerInset.left,
                y: first.frame.minY,
                width: max(0, bounds.width - textContainerInset.left - textContainerInset.right),
                height: first.frame.height
            )
        }
    }
}
