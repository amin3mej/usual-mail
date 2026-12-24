import SwiftUI

/// Puts the cursor on a place left open in the words being written, so typing fills it. SwiftUI's editor can only do
/// that through a selection it keeps for the text it had, which an answer that comes by itself would leave behind, so
/// this asks the system's text view under it.
@MainActor
enum OpenGap {
    #if os(macOS)
        static func select(_ gap: String) {
            guard let window = NSApp.keyWindow, let root = window.contentView,
                let editor = editor(holding: gap, in: root)
            else { return }
            window.makeFirstResponder(editor)
            select(gap, in: editor)
        }

        static func select(_ gap: String, in editor: NSTextView) {
            let place = (editor.string as NSString).range(of: gap)
            editor.setSelectedRange(place)
            editor.scrollRangeToVisible(place)
        }

        static func editor(holding gap: String, in view: NSView) -> NSTextView? {
            if let editor = view as? NSTextView, editor.isEditable, editor.string.contains(gap) { return editor }
            return view.subviews.lazy.compactMap { self.editor(holding: gap, in: $0) }.first
        }
    #else
        static func select(_ gap: String) {
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            guard let editor = windows.lazy.compactMap({ editor(holding: gap, in: $0) }).first else { return }
            let place = (editor.text as NSString).range(of: gap)
            editor.becomeFirstResponder()
            editor.selectedRange = place
            editor.scrollRangeToVisible(place)
        }

        static func editor(holding gap: String, in view: UIView) -> UITextView? {
            if let editor = view as? UITextView, editor.isEditable, editor.text.contains(gap) { return editor }
            return view.subviews.lazy.compactMap { self.editor(holding: gap, in: $0) }.first
        }
    #endif
}
