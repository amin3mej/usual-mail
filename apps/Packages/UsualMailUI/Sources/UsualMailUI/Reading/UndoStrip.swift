import SwiftUI
import UsualMailKit

/// After the person moves a mail away: what happened, and Undo, for a few seconds at the foot of the card. When the
/// server asks the teach question ("Always treat mail from … as a newsletter?"), it asks it here instead. Then what an
/// undo took back, where the lists alone don't say: the Mac's Z, or one that didn't work.
struct UndoStrip: View {
    @Environment(MailStore.self) private var store
    @State private var shownAction: RecentAction?
    @State private var shownStep: UndoneStep?

    var body: some View {
        Group {
            if let prompt = store.teachPrompt {
                strip {
                    Text(verbatim: prompt.question)
                        .font(Theme.sans(12))
                        .foregroundStyle(Theme.ink)
                    button("Yes") { Task { await store.answerTeach(accept: true) } }
                    button("No") { Task { await store.answerTeach(accept: false) } }
                }
                .transition(.blurReveal)
            } else if let action = shownAction {
                strip {
                    Text(verbatim: action.words ?? ActionWords.done(action.action))
                        .font(Theme.sans(12))
                        .foregroundStyle(Theme.ink)
                    button("Undo") {
                        shownAction = nil
                        Task { await store.undoLastAction() }
                    }
                    .keyTooltip("Undo", "Z", edge: .top)
                }
                .transition(.blurReveal)
            } else if let step = shownStep {
                strip {
                    Text(verbatim: UndoneWords.line(step))
                        .font(Theme.sans(12))
                        .foregroundStyle(Theme.ink)
                        .padding(.trailing, 10)
                }
                .id(step.id)
                .transition(.blurReveal)
            }
        }
        .animation(Motion.move, value: shownAction)
        .animation(Motion.move, value: shownStep)
        .animation(Motion.move, value: store.teachPrompt?.id)
        .onChange(of: store.lastAction) { _, action in
            shownAction = action
            if action != nil { shownStep = nil }
        }
        .onChange(of: store.undoneStep) { _, step in shownStep = step }
        .task(id: shownAction) {
            guard shownAction != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            shownAction = nil
        }
        .task(id: shownStep) {
            guard shownStep != nil else { return }
            guard (try? await Task.sleep(for: .seconds(4))) != nil else { return }
            shownStep = nil
        }
    }

    /// The strip's height.
    static let height: CGFloat = 36

    private func strip<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 12) { content() }
            .stripCapsule()
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            StripButtonLabel(title: title)
        }
        .buttonStyle(PlainControlStyle())
    }
}

/// What came of taking an action back.
enum UndoneWords {
    /// As much of a subject as fits in the strip on the narrowest card.
    static let longest = 48

    static func line(_ step: UndoneStep) -> String {
        let what =
            step.subject.map(cut)
            ?? (step.threadIDs.count == 1 ? "one mail" : "\(step.threadIDs.count) mails")
        return switch step.outcome {
        case .undone: "Undone: \(what)"
        case .tooLate: "Too late to undo: \(what)"
        case .failed: "Couldn't undo: \(what)"
        }
    }

    private static func cut(_ subject: String) -> String {
        let line = subject.split(whereSeparator: \.isNewline).joined(separator: " ")
        if line.isEmpty { return "(no subject)" }
        return line.count > longest ? line.prefix(longest - 1) + "…" : line
    }
}

/// What an action did, in a few words.
enum ActionWords {
    static func done(_ action: ActionInput) -> String {
        switch action {
        case .done: "Archived."
        case .read: "Marked as read."
        case .unread: "Marked as unread."
        case .stack(.replyLater): "Moved to To reply."
        case .stack(.setAside): "Pinned."
        // The action doesn't say which stack it left, so neither can the strip.
        case .unstack: "Taken off its list."
        case .comeBack(let at, let ifNoReply):
            "Snoozed until \(at.formatted(.dateTime.weekday(.wide).hour().minute()))\(ifNoReply == true ? ", unless someone answers" : "")."
        case .cancelComeBack: "Unsnoozed."
        case .categorize(.newsletter): "Moved to the feed."
        case .categorize(.invoice): "Moved to the paper trail as an invoice."
        case .categorize(.receipt): "Moved to the paper trail as a receipt."
        case .categorize(.conversation): "Moved to Home."
        case .categorize(.notification): "Moved to Updates."
        case .task: "Added to Tasks."
        case .notTask: "Not a task."
        case .noAnswer: "\(OwedWords.settled)."
        case .trash: "Removed."
        case .allowSender: "Let in."
        case .blockSender: "Blocked."
        default: "Done."
        }
    }
}

extension View {
    /// The undo strip's capsule, which the sample's marker shares (`SampleMarker`): lightly white glass, 36 high.
    func stripCapsule() -> some View {
        padding(.leading, 16)
            .padding(.trailing, 6)
            .frame(height: UndoStrip.height)
            .glassEffect(.regular.tint(.white.opacity(0.6)), in: Capsule())
    }
}

/// The strip's button (Undo, and the sample marker's "Connect your server"): white at 30%, brighter under the pointer.
struct StripButtonLabel: View {
    let title: String
    @Environment(\.isControlHovered) private var hovered

    var body: some View {
        Text(title)
            .font(Theme.sans(12, weight: .medium))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(hovered ? Theme.controlHovered : Theme.control, in: Capsule())
    }
}
