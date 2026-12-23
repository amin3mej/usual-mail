import Foundation
import Observation

/// How one inbox sends, as the person changes it in Settings: the name people see, the signature and, on IMAP, the
/// other addresses it may send from (docs/contract-sending.md, "Who a mail is from"). Nothing is kept until `save`,
/// which sends only what changed; a refusal is said in the form's own words.
@MainActor
@Observable
public final class SendingForm {
    /// Another address the person types, with the name people see beside it.
    public struct Alias: Identifiable, Hashable, Sendable {
        public let id: UUID
        public var name: String
        public var email: String

        public init(id: UUID = UUID(), name: String = "", email: String = "") {
            self.id = id
            self.name = name
            self.email = email
        }

        /// Nothing typed yet, so nothing to save.
        var isEmpty: Bool { email.trimmed.isEmpty && name.trimmed.isEmpty }
    }

    public let inboxId: String
    /// The name the person chose; empty takes the mailbox's own.
    public var name: String
    public var signature: String
    public var aliases: [Alias]
    /// Whether the person adds the other addresses here (IMAP). Gmail's come from Gmail.
    public let addsAliases: Bool
    /// The other addresses the mailbox knows by itself.
    public let mailboxAddresses: [SendAddress]
    /// The name people see while the person chose none, when this app knows it.
    public let mailboxName: String?
    public private(set) var isSaving = false
    public private(set) var refusal: String?

    private let kept: InboxSending

    public init(inbox: Inbox) {
        let sending = inbox.sending ?? InboxSending(addresses: inbox.sendAddresses)
        kept = sending
        inboxId = inbox.id
        name = sending.name ?? ""
        signature = sending.signature
        addsAliases = inbox.provider != .gmail
        aliases = sending.addresses.filter { $0.source == .person }.map { Alias(name: $0.name, email: $0.email) }
        mailboxAddresses = sending.addresses.filter { $0.source == .mailbox }
        mailboxName = sending.name == nil ? sending.addresses.first?.name : nil
    }

    /// The longest a signature may be (`SIGNATURE_MAX_LENGTH` in core), counted as the server counts it.
    public nonisolated static let longestSignature = 2_000
    /// The most addresses one inbox may add (`SEND_ALIASES_MAX`).
    public nonisolated static let mostAliases = 20

    public var signatureLength: Int { signature.utf16.count }

    public var mayAddAlias: Bool { addsAliases && aliases.count < Self.mostAliases }

    public func addAlias() {
        guard mayAddAlias else { return }
        aliases.append(Alias())
    }

    public func removeAlias(_ id: UUID) {
        aliases.removeAll { $0.id == id }
    }

    /// Saves what changed. True once the server kept it, or when nothing changed; false with `refusal` in words.
    public func save(in store: MailStore) async -> Bool {
        guard !isSaving else { return false }
        refusal = nil
        guard let patch = checked() else { return false }
        guard patch != InboxSendingPatch() else { return true }
        isSaving = true
        defer { isSaving = false }
        let shown = store.problem?.id
        if await store.updateInbox(inboxId, InboxPatch(sending: patch)) { return true }
        refusal = store.takeRefusal(since: shown) ?? "Your server didn't keep this. Try again."
        return false
    }

    /// What to send, or nil with `refusal` set when something typed can't be kept.
    private func checked() -> InboxSendingPatch? {
        var patch = InboxSendingPatch()
        let chosen = name.trimmed
        if chosen != kept.name ?? "" { patch.name = .some(chosen.isEmpty ? nil : chosen) }
        if signatureLength > Self.longestSignature {
            refusal = "A signature is at most \(Self.longestSignature.formatted()) characters."
            return nil
        }
        if signature.trimmed != kept.signature.trimmed { patch.signature = signature.trimmed }
        guard addsAliases else { return patch }
        var typed: [Address] = []
        for alias in aliases where !alias.isEmpty {
            guard let address = Address.parse(alias.email) else {
                let words = alias.email.trimmed
                refusal =
                    words.isEmpty
                    ? "Type the address that goes with “\(alias.name.trimmed)”." : "“\(words)” isn't a mail address."
                return nil
            }
            let shown = alias.name.trimmed
            typed.append(Address(name: shown.isEmpty ? address.name : shown, email: address.email))
        }
        let before = kept.addresses.filter { $0.source == .person }.map { Address(name: $0.name, email: $0.email) }
        if typed != before { patch.aliases = typed }
        return patch
    }
}

extension MailStore {
    /// The words of a refusal the store reported since the problem `shown`, taken from it by a form or row that says
    /// them itself. Nil when it reported none.
    func takeRefusal(since shown: UUID?) -> String? {
        guard let problem, problem.id != shown else { return nil }
        dismissProblem()
        return problem.message
    }
}

extension String {
    /// Without the spaces and new lines around it.
    fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
