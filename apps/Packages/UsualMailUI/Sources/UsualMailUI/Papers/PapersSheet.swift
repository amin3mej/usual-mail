import SwiftUI
import UsualMailKit

/// One inbox's receipts and invoices of a month, to save as one folder: which inbox and month, each of them with how much
/// and what for, what may be missing, and over the buttons what the folder will hold.
struct PapersSheet: View {
    @Bindable var month: MonthPapers
    let done: () -> Void
    @State private var saving: PapersSaving
    @Environment(MailStore.self) private var store
    @Environment(\.stacksLines) private var stacks

    init(_ month: MonthPapers, saving: PapersSaving, done: @escaping () -> Void) {
        self.month = month
        self.done = done
        _saving = State(initialValue: saving)
    }

    /// What it shows the papers of.
    private struct Choice: Hashable {
        let inbox: String
        let month: Month
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepTitle(PapersWords.title)
                .padding([.horizontal, .top], 24)
            SettingsView.page {
                choices
                papers
                if stacks { SettingsView.group(nil) { words } }
            }
            .fadesAtTheFoot()
            VStack(alignment: .leading, spacing: 12) {
                if !stacks { words }
                PapersButtons(saving: saving, papers: month.papers ?? [], folder: folder, done: done)
            }
            .padding([.horizontal, .bottom], 24)
            .padding(.top, 4)
        }
        .animation(Motion.move, value: month.papers)
        .animation(Motion.reveal, value: month.failure)
        .animation(Motion.reveal, value: saving.step)
        #if os(macOS)
            // As tall whatever a month holds, so it doesn't jump from one to the next.
            .sheetWidth(460)
            .sheetHeight(600)
        #endif
        .task(id: Choice(inbox: month.inboxId, month: month.month)) { await month.load() }
        .onChange(of: Choice(inbox: month.inboxId, month: month.month)) { saving.callOff() }
        .onDisappear { saving.callOff() }
        .papersHandedOver(saving)
    }

    /// What the folder is called.
    private var folder: String {
        PapersWords.folder(store.lists.inbox(id: month.inboxId)?.name ?? "", month.month)
    }

    private var choices: some View {
        let inboxes = store.lists.inboxes
        return SettingsView.group(nil, footer: missing) {
            if inboxes.count > 1 {
                MenuPicker("Inbox", $month.inboxId, inboxes.map(\.id)) { id in store.lists.inbox(id: id)?.name ?? "" }
            }
            MenuPicker("Month", $month.month, month.months, \.name)
        }
    }

    private var missing: [String] {
        month.missing.map { PapersWords.missing($0, in: month.month, ai: store.aiStatus?.state) } ?? []
    }

    private var papers: some View {
        SettingsView.group(month.papers.map(PapersWords.count)) {
            if let papers = month.papers {
                if papers.isEmpty { SettingsView.words(PapersWords.none(in: month.month)) }
                ForEach(papers) { PaperRow(paper: $0) }
            } else if let failure = month.failure {
                SettingsView.refusal(failure)
                SettingsView.action("Try again") { Task { await month.load() } }
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    /// What the folder will hold, what didn't come, or where it is.
    @ViewBuilder private var words: some View {
        switch saving.phase {
        case .ready, .fetching:
            if let papers = month.papers, !papers.isEmpty { SettingsView.words(PapersWords.contents(papers)) }
        case .short(let missed):
            ForEach(PapersWords.missed(missed), id: \.self) { SettingsView.refusal($0) }
        case .saved(let folder):
            SettingsView.words(folder.map(PapersWords.saved) ?? "Saved.")
        case .refused(let words):
            SettingsView.refusal(words)
        }
    }
}

/// A receipt or an invoice: who it is from and how much, then the day and what it was for, and what it brought.
private struct PaperRow: View {
    let paper: Paper

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            LineOrStack(spacing: 12) {
                Text(verbatim: PapersWords.party(paper))
                    .foregroundStyle(Theme.ink)
                    .lines(1)
                LineSpacer()
                if let amount = PapersWords.amount(paper) {
                    Text(verbatim: amount)
                        .foregroundStyle(Theme.ink)
                        .wholeLine()
                }
            }
            LineOrStack(spacing: 12) {
                Text(verbatim: PapersWords.about(paper))
                    .foregroundStyle(Theme.secondary)
                    .lines(1)
                LineSpacer()
                Text(verbatim: PapersWords.brings(paper))
                    .foregroundStyle(Theme.time)
                    .wholeLine()
            }
            .sans(SettingsType.note)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The sheet's buttons, for where the saving is.
private struct PapersButtons: View {
    let saving: PapersSaving
    let papers: [Paper]
    let folder: String
    let done: () -> Void

    var body: some View {
        FlowLayout(spacing: 12, trailing: true) { buttons }
    }

    @ViewBuilder private var buttons: some View {
        switch saving.phase {
        case .ready, .refused:
            cancel
            #if os(macOS)
                main("Save to Downloads", enabled: !papers.isEmpty) { save(.downloads) }
            #else
                light("Share…") { save(.share) }.disabled(papers.isEmpty)
                main("Save to Files…", enabled: !papers.isEmpty) { save(.files) }
            #endif
        case .fetching(let done, let all):
            cancel
            main(PapersWords.fetching(done, of: all), busy: true, enabled: false) {}
        case .short(let missed):
            cancel
            light(missed.count == 1 ? "Save without it" : "Save without them") { saving.saveWithoutThem() }
            main("Try again") { saving.tryAgain() }
        case .saved(let place):
            #if os(macOS)
                if let place {
                    light("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([place]) }
                }
            #endif
            main("Done", action: done)
        }
    }

    private func save(_ way: PapersSaving.Way) { saving.save(papers, named: folder, way) }

    private var cancel: some View {
        light("Cancel", action: done).keyboardShortcut(.cancelAction)
    }

    private func light(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { LightButtonLabel(title: title) }
            .buttonStyle(PlainControlStyle())
    }

    private func main(
        _ title: String, busy: Bool = false, enabled: Bool = true, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { DarkButtonLabel(title: title, busy: busy, enabled: enabled || busy) }
            .buttonStyle(PlainControlStyle())
            .disabled(!enabled)
            .keyboardShortcut(.defaultAction)
    }
}

extension View {
    /// The iPhone's own sheets for where the folder goes: a place in Files, or another app.
    fileprivate func papersHandedOver(_ saving: PapersSaving) -> some View {
        #if os(iOS)
            modifier(PapersHandedOver(saving: saving))
        #else
            self
        #endif
    }
}

#if os(iOS)
    private struct PapersHandedOver: ViewModifier {
        @Bindable var saving: PapersSaving

        func body(content: Content) -> some View {
            content
                .fileMover(
                    isPresented: Binding(get: { saving.moving != nil }, set: { _ in }), file: saving.moving
                ) { result in
                    saving.moved(result)
                } onCancellation: {
                    saving.moved(nil)
                }
                .sheet(
                    item: Binding(
                        get: { saving.shared.map(FileDesk.SharedFile.init) }, set: { saving.shared = $0?.url })
                ) { file in
                    ShareSheet(url: file.url)
                        .presentationDetents([.medium, .large])
                        .ignoresSafeArea()
                }
        }
    }
#endif
