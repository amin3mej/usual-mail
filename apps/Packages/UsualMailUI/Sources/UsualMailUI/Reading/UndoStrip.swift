import SwiftUI
import UsualMailKit

/// After the person moves a mail away, or several: what happened, and Undo, for a few seconds at the foot of the card.
/// When the server asks the teach question ("Always treat mail from … as a newsletter?"), it asks it here instead. Then
/// what an undo took back, where the lists alone don't say: the Mac's Z, or one that didn't work. And over it what
/// didn't happen: the mails come back into the lists, which without a word would look like a fault. The rest of the
/// action can still be taken back meanwhile.
struct UndoStrip: View {
    @Environment(MailStore.self) private var store
    @State private var shownAction: RecentAction?
    @State private var shownStep: UndoneStep?
    @State private var refused: RefusedAsk?

    var body: some View {
        Group {
            if refused != nil || store.teachPrompt != nil || shownAction != nil || shownStep != nil {
                VStack(spacing: 8) {
                    if let refused {
                        RefusedNote(words: ActionWords.refused(refused))
                            .id(refused)
                            .transition(.blurReveal)
                    }
                    line
                }
                .transition(.blurReveal)
            }
        }
        .animation(Motion.move, value: shownAction)
        .animation(Motion.move, value: shownStep)
        .animation(Motion.move, value: refused)
        .animation(Motion.move, value: store.teachPrompt?.id)
        .onChange(of: News(store)) { before, now in
            if now.action != before.action {
                shownAction = now.action
                if now.action != nil { (shownStep, refused) = (nil, nil) }
            }
            if now.step != before.step {
                shownStep = now.step
                if now.step != nil { refused = nil }
            }
            // Last: an action done in part says what wasn't. The visitor's sample has no server to do it.
            if now.refused != before.refused { refused = store.isSample ? nil : now.refused }
        }
        .task(id: shownAction) {
            guard let action = shownAction else { return }
            // Cancelled when the next one takes its place.
            guard (try? await Task.sleep(for: Self.time(for: action))) != nil else { return }
            shownAction = nil
        }
        .task(id: refused) {
            guard refused != nil else { return }
            guard (try? await Task.sleep(for: .seconds(10))) != nil else { return }
            refused = nil
        }
        .task(id: shownStep) {
            guard shownStep != nil else { return }
            guard (try? await Task.sleep(for: .seconds(4))) != nil else { return }
            shownStep = nil
        }
    }

    @ViewBuilder private var line: some View {
        if let prompt = store.teachPrompt {
            StripLine(prompt.question) {
                button("Yes") { Task { await store.answerTeach(accept: true) } }
                button("No") { Task { await store.answerTeach(accept: false) } }
            }
            .transition(.blurReveal)
        } else if let action = shownAction {
            // Who they are all from only where a line has room for it beside Undo, as on the iPhone.
            StripLine(ActionWords.done(action), else: ActionWords.done(action, namesSender: false)) {
                button("Undo") {
                    shownAction = nil
                    Task { await store.undoLastAction() }
                }
                .keyTooltip("Undo", "Z", edge: .top)
            }
            .transition(.blurReveal)
        } else if let step = shownStep {
            StripLine(UndoneWords.line(step)) {}
                .id(step.id)
                .transition(.blurReveal)
        }
    }

    /// What the store has to say.
    private struct News: Equatable {
        let action: RecentAction?
        let step: UndoneStep?
        let refused: RefusedAsk?

        @MainActor
        init(_ store: MailStore) {
            action = store.lastAction
            step = store.undoneStep
            refused = store.refusedAsk
        }
    }

    /// How long an action can be taken back here: longer after one on several mails, or a rule, which take longer to
    /// see.
    static func time(for action: RecentAction) -> Duration {
        .seconds(action.count > 1 || action.rule != nil ? 10 : 6)
    }

    /// The strip's height for one line.
    static let height: CGFloat = 36

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            StripButtonLabel(title: title)
        }
        .buttonStyle(PlainControlStyle())
    }
}

/// What the strip says, and what can be done about it: one line, or more where the card is too narrow for the words, as
/// on the iPhone. `else` are shorter words for when they don't fit in one.
struct StripLine<Buttons: View>: View {
    private let words: String
    private let short: String
    private let buttons: Buttons

    init(_ words: String, else short: String? = nil, @ViewBuilder buttons: () -> Buttons) {
        self.words = words
        self.short = short ?? words
        self.buttons = buttons()
    }

    var body: some View {
        HStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                text(words)
                text(short)
            }
            .padding(.trailing, Buttons.self == EmptyView.self ? 10 : 0)
            buttons
        }
        .stripCapsule()
    }

    private func text(_ words: String) -> some View {
        Text(verbatim: words)
            .font(Theme.sans(12))
            .foregroundStyle(Theme.ink)
            .lineLimit(3)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: StripButtonLabel.height)
    }
}

/// What didn't happen, and why, in the strip's look: as high as it for one line, and growing with its words.
struct RefusedNote: View {
    let words: String

    var body: some View {
        Text(verbatim: words)
            .font(Theme.sans(12))
            .foregroundStyle(Theme.ink)
            .lineLimit(4)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(minHeight: UndoStrip.height)
            .glassEffect(
                .regular.tint(.white.opacity(0.6)), in: RoundedRectangle(cornerRadius: UndoStrip.height / 2)
            )
            .frame(maxWidth: 460)
            .onAppear { AccessibilityNotification.Announcement(words).post() }
    }
}

extension View {
    /// The undo strip's capsule, which the sample's marker shares (`SampleMarker`): lightly white glass, 36 high around
    /// one line. Without a least height of its own: a frame with one offers a row the width it measured, which the row
    /// then shares out anew, and "Undo" was cut.
    func stripCapsule() -> some View {
        padding(.leading, 16)
            .padding(.trailing, 6)
            .padding(.vertical, (UndoStrip.height - StripButtonLabel.height) / 2)
            .glassEffect(
                .regular.tint(.white.opacity(0.6)), in: RoundedRectangle(cornerRadius: UndoStrip.height / 2))
    }
}

/// The strip's button (Undo, and the sample marker's "Connect your server"): white at 30%, brighter under the pointer.
struct StripButtonLabel: View {
    static let height: CGFloat = 26
    let title: String
    @Environment(\.isControlHovered) private var hovered

    var body: some View {
        Text(title)
            .font(Theme.sans(12, weight: .medium))
            .foregroundStyle(Theme.ink)
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: Self.height)
            .background(hovered ? Theme.controlHovered : Theme.control, in: Capsule())
    }
}
