import Foundation

/// The composers open now, so a draft is never open twice and quitting can save them all.
@MainActor
final class OpenComposers {
    private struct Entry {
        weak var model: ComposeModel?
    }

    private var entries: [ObjectIdentifier: Entry] = [:]

    nonisolated init() {}

    var all: [ComposeModel] { entries.values.compactMap(\.model) }

    func add(_ model: ComposeModel) {
        entries = entries.filter { $0.value.model != nil }
        entries[ObjectIdentifier(model)] = Entry(model: model)
    }

    func remove(_ model: ComposeModel) {
        entries[ObjectIdentifier(model)] = nil
    }

    /// The one that has this draft open to be written on, or shows it planned.
    func composer(ofDraft id: String) -> ComposeModel? {
        all.first { model in
            switch model.phase {
            case .writing, .planned, .sending: model.draftId == id
            case .loading, .finished, .elsewhere, .gone: false
            }
        }
    }
}

/// What of the mails being written isn't on the server, the most pressing first.
public enum UnsavedMail: Hashable, Sendable {
    /// Send was pressed, and the mail is still here: its files go first.
    case unsent
    case words
    /// Files going up.
    case files
}

extension MailStore {
    /// The composer to open for a draft: the one that has it open already, or a new one.
    public func composeTarget(for draft: Draft) -> ComposeTarget {
        composers.composer(ofDraft: draft.id)?.target ?? .draft(draft.id)
    }

    /// What of the mails being written isn't on the server yet. Nil when it has them all.
    public var unsavedMail: UnsavedMail? {
        let open = composers.all.filter { !$0.isThrownAway }
        if open.contains(where: { $0.phase == .sending }) { return .unsent }
        if open.contains(where: { $0.needsSaving || $0.saving != nil }) { return .words }
        return open.contains(where: \.isAddingFiles) ? .files : nil
    }

    /// Finishes every mail being written, for an app about to quit or go to the background: what is written and its files
    /// go to the server, and a mail being sent goes out. All at once, so that one doesn't hold up the others. True when
    /// the server has them all.
    @discardableResult
    public func saveOpenMail() async -> Bool {
        let settling = composers.all.map { model in Task { await model.settle() } }
        var all = true
        for one in settling where !(await one.value) { all = false }
        return all
    }
}
