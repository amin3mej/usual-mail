import SwiftUI
import UsualMailKit

/// Opens the composer for a mail: a window of its own on the Mac, a sheet on the iPhone.
struct ComposeAction: Equatable {
    private let open: @MainActor (ComposeTarget) -> Void

    init(_ open: @escaping @MainActor (ComposeTarget) -> Void) {
        self.open = open
    }

    @MainActor
    func callAsFunction(_ target: ComposeTarget) { open(target) }

    /// Every one opens the same composer, so a new one changes nothing that shows.
    static func == (lhs: ComposeAction, rhs: ComposeAction) -> Bool { true }
}

extension EnvironmentValues {
    /// Set by the window where mail can be written (`MailStore.canWrite`). Nil, and nothing offers to write.
    @Entry var compose: ComposeAction? = nil
}

/// The composer's type: on the Mac the app's 12 points with a mail's words at 13; on the iPhone a phone's reading and
/// writing sizes, 16 for the words, under which iOS would zoom into the field.
enum ComposeType {
    #if os(iOS)
        static let body: CGFloat = 16
        static let field: CGFloat = 15
        static let note: CGFloat = 12
        static let chip: CGFloat = 28
        static let row: CGFloat = 44
    #else
        static let body: CGFloat = 13
        static let field: CGFloat = 12
        static let note: CGFloat = 11
        static let chip: CGFloat = 22
        static let row: CGFloat = 34
    #endif
}

/// Which field of the composer has the keyboard.
enum ComposeFocus: Hashable, Sendable {
    case people(ComposeModel.Field)
    case subject
    case body
}

/// A company's colour (`Inbox.color`), so whom a mail goes out from is seen before it is read.
enum InboxTint {
    /// The colour itself, for the company's icon.
    static func ink(_ inbox: Inbox?) -> Color {
        inbox.flatMap { rgb($0.color) }.map { Color(hex: $0) } ?? Theme.icon
    }

    /// Pale, behind black words.
    static func band(_ inbox: Inbox?) -> Color {
        inbox == nil ? Color.black.opacity(0.04) : ink(inbox).opacity(0.14)
    }

    /// `#RRGGBB` as a number; nil for anything else.
    static func rgb(_ text: String) -> UInt32? {
        guard text.hasPrefix("#"), text.count == 7 else { return nil }
        return UInt32(text.dropFirst(), radix: 16)
    }
}
