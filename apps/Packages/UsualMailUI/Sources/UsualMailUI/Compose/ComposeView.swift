import SwiftUI
import UsualMailDesign
import UsualMailKit

/// Writing a mail, in a window of its own on the Mac and in a sheet on the iPhone: the company it goes out from in its
/// colour on top (`ComposeBand`), whom it goes to and what it is about, the person's words, its files, and the mail it
/// answers folded below. It saves itself as it is written; closing keeps it as a draft, and Send holds it ten seconds
/// on the server so it can be taken back (`SendStrip`). A mail that waits for its time is shown and changed only once
/// it is taken back.
struct ComposeView: View {
    @Bindable var model: ComposeModel
    /// Closes the window or the sheet: the mail is saved, sent or thrown away.
    let leave: () -> Void
    @Environment(MailStore.self) private var store
    @FocusState private var focus: ComposeFocus?
    @State private var showsCopies = false
    @State private var asking: Question?
    @State private var dropping = false

    /// What the composer asks before something is lost.
    enum Question: Hashable {
        case throwAway, unsaved
    }

    #if os(iOS)
        static let inset: CGFloat = 16
    #else
        static let inset: CGFloat = 20
    #endif

    var body: some View {
        VStack(spacing: 0) {
            ComposeBand(model: model, close: close) { send() }
            content
        }
        .background(Color.white)
        .task {
            await model.open()
            startWriting()
        }
        .onChange(of: model.phase) { _, phase in
            if phase == .finished { leave() }
        }
        .onChange(of: focus) { old, _ in
            // Leaving a line of people makes chips of what was typed there.
            guard case .people(let field) = old else { return }
            model.takeTyped(in: field)
            model.clearSuggestions()
        }
        .background { shortcuts }
        .alert(
            asking == .unsaved ? "This mail isn't saved" : "Throw this mail away?", isPresented: isAsking,
            presenting: asking
        ) { question in
            switch question {
            case .throwAway:
                Button("Throw away", role: .destructive) { Task { await model.discard() } }
            case .unsaved:
                Button("Close without saving", role: .destructive) { model.leaveUnsaved() }
            }
            Button("Keep writing", role: .cancel) {}
        } message: { question in
            switch question {
            case .throwAway: Text(verbatim: "Its words and files are gone for good.")
            case .unsaved: Text(verbatim: unsavedWords)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .gone(let words):
            VStack(spacing: 16) {
                Text(verbatim: words)
                    .font(Theme.sans(ComposeType.body))
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
                Button(action: leave) { PaperButtonLabel(title: "Close") }
                    .buttonStyle(PlainControlStyle())
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .writing where model.inboxId == nil:
            SenderChoice(model: model) { focus = .people(.to) }
        case .writing, .planned, .sending, .finished:
            letter
        }
    }

    private var letter: some View {
        VStack(alignment: .leading, spacing: 0) {
            if case .planned(let date) = model.phase {
                PlannedNote(date: date, now: store.now) { Task { await model.takeBack() } }
            } else if let failure = model.failure {
                ComposeNote(words: failure.isEmpty ? "It didn't go out." : "It didn't go out. \(failure)")
            }
            address.zIndex(1)
            // What gives way when there is little room, with a keyboard up: never the lines above or the foot.
            VStack(alignment: .leading, spacing: 0) {
                words
                ComposeFiles(model: model)
                AnsweredMail(model: model) { focus = nil }
            }
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .clipped()
            if let problem = model.problem {
                Text(verbatim: problem)
                    .font(Theme.sans(ComposeType.note))
                    .foregroundStyle(UsualColor.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 6)
                    .transition(.blurReveal)
            }
            Rectangle().fill(Theme.cardRule).frame(height: 1)
            ComposeFoot(model: model, send: { send(at: $0) }, discard: throwAway)
        }
        .padding(.horizontal, Self.inset)
        .animation(Motion.move, value: model.problem)
        .animation(Motion.move, value: model.files)
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(InboxTint.ink(model.inbox), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(InboxTint.band(model.inbox), in: RoundedRectangle(cornerRadius: 12))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        // Files dragged from anywhere, on the Mac and between apps on the iPhone.
        .dropDestination(for: DroppedFile.self) { dropped, _ in
            guard model.phase == .writing else { return false }
            model.add(dropped.map(\.file))
            return true
        } isTargeted: {
            dropping = $0 && model.phase == .writing
        }
    }

    /// Whether the people take one line: on the iPhone, while the words are written, once they would take more. Not
    /// while something typed there isn't an address.
    private var folds: Bool {
        #if os(iOS)
            focus == .body && model.typed.isEmpty && !model.recipients.isEmpty
                && (showsCopies || !model.cc.isEmpty || !model.bcc.isEmpty || model.to.count > 1)
        #else
            false
        #endif
    }

    /// Whom it goes to and what it is about.
    private var address: some View {
        VStack(spacing: 0) {
            let copies = showsCopies || !model.cc.isEmpty || !model.bcc.isEmpty
            if folds {
                FoldedPeople(model: model) { focus = .people(.to) }
            } else {
                PeopleField(
                    field: .to, model: model, focus: $focus,
                    showCopies: copies
                        ? nil
                        : {
                            showsCopies = true
                            focus = .people(.cc)
                        }
                )
                .zIndex(3)
                if copies {
                    PeopleField(field: .cc, model: model, focus: $focus).zIndex(2)
                    PeopleField(field: .bcc, model: model, focus: $focus).zIndex(1)
                }
            }
            ComposeRow(title: "Subject") {
                TextField("Subject", text: $model.subject, prompt: Text(verbatim: ""))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .font(Theme.sans(ComposeType.field, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .frame(height: ComposeType.chip)
                    .focused($focus, equals: .subject)
                    .onSubmit { focus = .body }
                    .submitLabel(.next)
            }
        }
        .disabled(model.phase != .writing)
        .animation(Motion.leave, value: folds)
    }

    private var words: some View {
        TextEditor(text: $model.body)
            .font(Theme.sans(ComposeType.body))
            .foregroundStyle(Theme.ink)
            .lineSpacing(3)
            .scrollContentBackground(.hidden)
            .focused($focus, equals: .body)
            // The editor sets its text a few points in; level with the lines above.
            .padding(.horizontal, -5)
            .padding(.top, 10)
            .overlay(alignment: .topLeading) {
                if model.body.isEmpty {
                    Text(verbatim: Self.prompt(model.kind))
                        .font(Theme.sans(ComposeType.body))
                        .foregroundStyle(Theme.sectionTitle)
                        .padding(.top, Self.promptTop)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 96, maxHeight: .infinity)
            .disabled(model.phase != .writing)
            .accessibilityLabel("Message")
    }

    /// What the empty page says.
    static func prompt(_ kind: ComposeModel.Kind) -> String {
        switch kind {
        case .new: "Write your mail"
        case .reply: "Write your answer"
        case .forward: "Add a few words, or none"
        }
    }

    #if os(iOS)
        private static let promptTop: CGFloat = 18
    #else
        private static let promptTop: CGFloat = 10
    #endif

    // MARK: What the person does

    /// Puts the keyboard where writing starts. One that didn't go out is read first, with why.
    private func startWriting() {
        guard model.phase == .writing, model.inboxId != nil, model.failure == nil else { return }
        focus = model.recipients.isEmpty ? .people(.to) : .body
    }

    private func send(at date: Date? = nil) {
        guard model.canSend else { return }
        Task { await model.send(at: date) }
    }

    private func close() {
        // Esc closes the suggestions first.
        if !model.suggestions.isEmpty { return model.clearSuggestions() }
        guard model.phase != .sending else { return }
        Task {
            if await !model.close() { asking = .unsaved }
        }
    }

    private func throwAway() {
        guard model.hasContent || model.draftId != nil else {
            Task { await model.discard() }
            return
        }
        asking = .throwAway
    }

    private var isAsking: Binding<Bool> {
        Binding(get: { asking != nil }, set: { if !$0 { asking = nil } })
    }

    private var unsavedWords: String {
        guard case .failed(let why) = model.saved else { return "What you wrote is lost if you close it now." }
        return "\(why)\n\nWhat you wrote is lost if you close it now."
    }

    /// Esc, and on the Mac ⌘W, close it as the x does.
    private var shortcuts: some View {
        ZStack {
            Button("") { close() }.keyboardShortcut(.cancelAction)
            #if os(macOS)
                Button("") { close() }.keyboardShortcut("w", modifiers: .command)
            #endif
        }
        .buttonStyle(.plain)
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Over a mail that waits for its time: when that is, and the way to change it.
private struct PlannedNote: View {
    let date: Date
    let now: Date
    let edit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Icon.sendLater.view()
            Text(verbatim: "Goes out \(SendWords.day(date, now: now)).")
                .font(Theme.sans(ComposeType.field))
                .foregroundStyle(Theme.ink)
            Spacer(minLength: 8)
            Button(action: edit) { PaperButtonLabel(title: "Change it") }
                .buttonStyle(PlainControlStyle())
        }
        .padding(.leading, 12)
        .padding(6)
        .background(Color.black.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
        .padding(.top, 12)
    }
}

/// Over a mail that didn't go out: why.
private struct ComposeNote: View {
    let words: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Icon.alert.view(tint: UsualColor.danger)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            Text(verbatim: words)
                .font(Theme.sans(ComposeType.field))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(UsualColor.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
        .padding(.top, 12)
    }
}
