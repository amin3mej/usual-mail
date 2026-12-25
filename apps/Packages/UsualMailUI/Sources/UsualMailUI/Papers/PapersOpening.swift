import SwiftUI
import UsualMailKit

/// Opens the sheet for a month's receipts and invoices, of an inbox or of the first there is.
struct OpenPapersAction {
    let open: @MainActor (_ inbox: String?) -> Void

    @MainActor
    func callAsFunction(inbox: String?) { open(inbox) }
}

extension EnvironmentValues {
    /// Nil on a server that can't list them (`MailStore.hasPapers`).
    @Entry var openPapers: OpenPapersAction? = nil
}

/// A window that saves a month's receipts and invoices.
struct PapersInWindow: ViewModifier {
    @Environment(MailStore.self) private var store
    @Environment(\.windowSize) private var window
    @State private var month: MonthPapers?

    func body(content: Content) -> some View {
        content
            .environment(
                \.openPapers, store.hasPapers ? OpenPapersAction { month = store.monthPapers(of: $0) } : nil
            )
            .sheet(item: $month) { opened in
                PapersSheet(opened, saving: PapersSaving(store)) { month = nil }
                    .inSettingsSheet(store, window)
            }
            .task(id: store.hasPapers) {
                if store.hasPapers { month = LaunchOptions.current.papers(in: store) }
            }
    }
}

/// The button on the Receipts tab.
struct SavePapersButton: View {
    let inboxId: String?
    @Environment(\.openPapers) private var open

    var body: some View {
        if let open {
            Button {
                open(inbox: inboxId)
            } label: {
                PaperButtonLabel(title: PapersWords.open, icon: .download)
            }
            .buttonStyle(PlainControlStyle())
            .tooltip(PapersWords.explained, edge: .bottom)
            .accessibilityHint(PapersWords.explained)
        }
    }
}
