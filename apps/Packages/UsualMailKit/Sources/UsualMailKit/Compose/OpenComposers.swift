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

    func composer(ofDraft id: String) -> ComposeModel? {
        all.first { $0.draftId == id }
    }
}

extension MailStore {
    /// The composer to open for a draft: the one that has it open already, or a new one.
    public func composeTarget(for draft: Draft) -> ComposeTarget {
        composers.composer(ofDraft: draft.id)?.target ?? .draft(draft.id)
    }

    /// Whether a mail being written isn't on the server yet.
    public var hasUnsavedMail: Bool {
        composers.all.contains { $0.needsSaving }
    }

    /// Saves every mail being written, for an app about to quit or go to the background. True when the server has them
    /// all.
    @discardableResult
    public func saveOpenMail() async -> Bool {
        var all = true
        for model in composers.all where !(await model.save()) { all = false }
        return all
    }
}
