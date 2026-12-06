import AppKit
import X6100Kit

/// Right-click → "Show … on QRZ.COM" in the text views of received text
/// (CW, RTTY): the selection if the click is in it, otherwise the word
/// clicked, when it is a callsign. Set as the text view's delegate.
@MainActor
final class CallsignTextMenu: NSObject, NSTextViewDelegate {
    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        let text = view.string as NSString
        guard text.length > 0 else { return menu }
        let sel = view.selectedRange()
        let range: NSRange
        if sel.length > 0, NSLocationInRange(charIndex, sel) || charIndex == NSMaxRange(sel) {
            range = sel
        } else {
            let i = min(max(charIndex, 0), text.length - 1)
            range = view.selectionRange(forProposedRange: NSRange(location: i, length: 0), granularity: .selectByWord)
            // A call with a slash is two "words": take the run without spaces.
            let run = Self.nonSpaceRun(in: text, at: i)
            if run.length > range.length {
                QRZ.addItem(to: menu, from: text.substring(with: run))
                return menu
            }
        }
        guard range.length > 0, NSMaxRange(range) <= text.length else { return menu }
        QRZ.addItem(to: menu, from: text.substring(with: range))
        return menu
    }

    private static func nonSpaceRun(in s: NSString, at i: Int) -> NSRange {
        let ws = CharacterSet.whitespacesAndNewlines
        func isSpace(_ k: Int) -> Bool { UnicodeScalar(s.character(at: k)).map(ws.contains) ?? true }
        guard i < s.length, !isSpace(i) else { return NSRange(location: i, length: 0) }
        var a = i, b = i
        while a > 0, !isSpace(a - 1) { a -= 1 }
        while b + 1 < s.length, !isSpace(b + 1) { b += 1 }
        return NSRange(location: a, length: b - a + 1)
    }
}

/// A text field holding a callsign (DX call in RTTY and SSTV): its
/// right-click menu, also while typing, has "Show … on QRZ.COM".
/// In the XIB: the field's class.
final class CallsignField: NSTextField {
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = super.menu(for: event) ?? NSMenu()
        QRZ.addItem(to: m, from: stringValue)
        return m
    }

    /// The field editor (while typing) asks its delegate, the field.
    @objc(textView:menu:forEvent:atIndex:)
    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        QRZ.addItem(to: menu, from: view.string)
        return menu
    }
}
