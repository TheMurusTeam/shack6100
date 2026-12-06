import UIKit

/// A bar over the keyboard (the field's input accessory view) that shows,
/// big, what is being typed in a text field of the footer: the keyboard
/// covers the footer. The caret is where the field's is. With a hardware
/// keyboard the bar sits at the bottom of the screen. Made in code.
///
/// Also for a text view the keyboard covers (RTTY's TX text): a taller bar
/// with its last lines, scrolled to the caret.
@MainActor
final class KeyboardEchoBar: UIView {
    private let titleLabel = UILabel()
    private let textLabel = UILabel()
    private weak var field: UITextField?
    private weak var textView: UITextView?
    /// The text view's lines, as they are typed.
    private let lines = UITextView()
    /// While the text view is edited: its text and caret looked at (the
    /// caret also moves without typing).
    private var poll: Timer?
    private var shown: (String, NSRange)?

    /// The bar for `field`, titled with its placeholder.
    static func attach(to field: UITextField) {
        let bar = KeyboardEchoBar(frame: CGRect(x: 0, y: 0, width: 320, height: 60))
        bar.field = field
        bar.titleLabel.text = field.placeholder
        field.inputAccessoryView = bar
        field.addTarget(bar, action: #selector(update), for: [.editingDidBegin, .editingChanged])
    }

    /// The bar for a text view: `title` on the left, the text's last lines
    /// on the right.
    static func attach(to textView: UITextView, title: String, lines count: Int = 3) {
        let font = UIFont.monospacedSystemFont(ofSize: 22, weight: .semibold)
        let height = ceil(font.lineHeight * CGFloat(count)) + 24
        let bar = KeyboardEchoBar(frame: CGRect(x: 0, y: 0, width: 320, height: height))
        bar.textView = textView
        bar.titleLabel.text = title
        bar.textLabel.isHidden = true
        bar.lines.font = font
        bar.lines.textColor = .white
        bar.lines.backgroundColor = .clear
        bar.lines.isEditable = false
        bar.lines.isSelectable = false
        bar.lines.isScrollEnabled = true
        bar.lines.showsVerticalScrollIndicator = false
        bar.lines.textContainerInset = UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
        bar.lines.textContainer.lineFragmentPadding = 0
        bar.addSubview(bar.lines)
        textView.inputAccessoryView = bar
        let nc = NotificationCenter.default
        nc.addObserver(bar, selector: #selector(beginPolling), name: UITextView.textDidBeginEditingNotification, object: textView)
        nc.addObserver(bar, selector: #selector(stopPolling), name: UITextView.textDidEndEditingNotification, object: textView)
    }

    @objc private func beginPolling() {
        shown = nil
        updateLines()
        poll?.invalidate()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateLines() }
        }
        RunLoop.main.add(t, forMode: .common)
        poll = t
    }

    @objc private func stopPolling() {
        poll?.invalidate()
        poll = nil
    }

    /// The text view's text with a caret where its cursor is, scrolled so
    /// the caret shows.
    private func updateLines() {
        guard let tv = textView else { return stopPolling() }
        let text = tv.text ?? ""
        let sel = tv.selectedRange
        if let shown, shown.0 == text, shown.1 == sel { return }
        shown = (text, sel)
        let font = lines.font ?? .monospacedSystemFont(ofSize: 22, weight: .semibold)
        guard !text.isEmpty else {
            lines.attributedText = NSAttributedString(string: "Text to send", attributes: [
                .foregroundColor: UIColor.tertiaryLabel, .font: font])
            return
        }
        let ns = text as NSString
        let at = min(max(sel.location, 0), ns.length)
        let s = NSMutableAttributedString(string: ns.substring(to: at),
                                          attributes: [.foregroundColor: UIColor.white, .font: font])
        s.append(NSAttributedString(string: "|", attributes: [.foregroundColor: UIColor.tintColor, .font: font]))
        s.append(NSAttributedString(string: ns.substring(from: at),
                                    attributes: [.foregroundColor: UIColor.white, .font: font]))
        lines.attributedText = s
        lines.layoutIfNeeded()
        lines.scrollRangeToVisible(NSRange(location: at, length: 1))
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        autoresizingMask = .flexibleWidth
        backgroundColor = UIColor(white: 0.13, alpha: 1)
        let line = UIView(frame: CGRect(x: 0, y: 0, width: frame.width, height: 0.5))
        line.backgroundColor = UIColor(white: 0.35, alpha: 1)
        line.autoresizingMask = .flexibleWidth
        addSubview(line)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .secondaryLabel
        textLabel.font = .monospacedSystemFont(ofSize: 30, weight: .semibold)
        textLabel.textColor = .white
        textLabel.lineBreakMode = .byTruncatingHead
        addSubview(titleLabel)
        addSubview(textLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("Made in code")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let x: CGFloat = 20
        titleLabel.frame = CGRect(x: x, y: 0, width: 140, height: bounds.height)
        textLabel.frame = CGRect(x: x + 150, y: 0, width: bounds.width - x - 150 - 20, height: bounds.height)
        lines.frame = textLabel.frame
    }

    /// The field's text with a caret where its cursor is.
    @objc private func update() {
        guard let f = field else { return }
        let text = f.text ?? ""
        guard !text.isEmpty else {
            textLabel.attributedText = NSAttributedString(string: f.placeholder ?? "",
                                                          attributes: [.foregroundColor: UIColor.tertiaryLabel])
            return
        }
        var at = text.count
        if let sel = f.selectedTextRange {
            at = min(max(f.offset(from: f.beginningOfDocument, to: sel.start), 0), text.count)
        }
        let i = text.index(text.startIndex, offsetBy: at)
        let s = NSMutableAttributedString(string: String(text[..<i]))
        s.append(NSAttributedString(string: "|", attributes: [.foregroundColor: UIColor.tintColor]))
        s.append(NSAttributedString(string: String(text[i...])))
        textLabel.attributedText = s
    }
}
