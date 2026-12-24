import SwiftUI
import UsualMailDesign
import UsualMailKit

/// How an inbox sends, opened from its row in Settings' Accounts tab: the name people see, the signature under every
/// mail from it, and its other addresses, typed for IMAP and only listed for Gmail, which keeps its own ("Send mail
/// as"); an Outlook inbox sends from its own address alone. Save keeps what changed and closes; Cancel or Esc leaves everything as it was.
struct SendingSheet: View {
    let inbox: Inbox
    let done: () -> Void
    @State private var form: SendingForm
    @Environment(MailStore.self) private var store
    @Environment(\.windowSize) private var window

    init(inbox: Inbox, done: @escaping () -> Void) {
        self.inbox = inbox
        self.done = done
        _form = State(initialValue: SendingForm(inbox: inbox))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepTitle("Sending from \(inbox.name)")
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    StepField(
                        label: "Name people see", prompt: form.mailboxName ?? "The name in your mailbox",
                        text: $form.name, names: true)
                    signature
                    if form.addsAliases { typed } else { listed }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.never)
            .fixedSize(horizontal: false, vertical: fitsWhole)
            if let refusal = form.refusal {
                SettingsView.refusal(refusal)
                    .transition(.blurReveal)
            }
            HStack(spacing: 12) {
                Spacer(minLength: 0)
                Button(action: done) {
                    LightButtonLabel(title: "Cancel")
                }
                .buttonStyle(PlainControlStyle())
                .keyboardShortcut(.cancelAction)
                Button(action: save) {
                    DarkButtonLabel(title: form.isSaving ? "Saving…" : "Save", busy: form.isSaving, enabled: true)
                }
                .buttonStyle(PlainControlStyle())
                .disabled(form.isSaving)
                // Return makes a new line in the signature, so saving is ⌘Return, as sending is.
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(24)
        .animation(Motion.reveal, value: form.refusal)
        .animation(Motion.move, value: form.aliases.count)
        #if os(macOS)
            .frame(width: 420, alignment: .leading)
        #else
            .frame(maxWidth: .infinity, alignment: .leading)
        #endif
        .frame(maxHeight: AddMailboxSheet.maxHeight(window: window))
    }

    /// The Mac's sheet is as tall as what it holds, until its window is shorter; the iPhone's scrolls.
    private var fitsWhole: Bool {
        #if os(macOS)
            form.aliases.count < 6
        #else
            false
        #endif
    }

    private var signature: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: "Signature")
                .font(Theme.sans(10, weight: .medium))
                .foregroundStyle(Theme.secondary)
            TextEditor(text: $form.signature)
                .font(Theme.sans(ComposeType.field))
                .foregroundStyle(Theme.ink)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 7)
                .padding(.vertical, 8)
                .frame(height: 104)
                .background(Color.white.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("Signature")
            SettingsView.note(SendingWords.signature(length: form.signatureLength))
        }
    }

    /// IMAP: the person says which other addresses the mailbox may send from.
    private var typed: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "Other addresses")
                .font(Theme.sans(10, weight: .medium))
                .foregroundStyle(Theme.secondary)
            ForEach($form.aliases) { $alias in
                HStack(spacing: 8) {
                    // Side by side they would cut each other short on the iPhone.
                    #if os(iOS)
                        VStack(spacing: 4) { inputs(for: $alias) }
                    #else
                        inputs(for: $alias)
                    #endif
                    Button {
                        form.removeAlias(alias.id)
                    } label: {
                        Icon.close.view(size: 12, tint: Theme.secondary)
                            .frame(width: 24, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainControlStyle())
                    .accessibilityLabel(alias.email.isEmpty ? "Remove this address" : "Remove \(alias.email)")
                }
            }
            if form.mayAddAlias {
                SettingsView.link("Add an address…", size: SettingsType.note) { form.addAlias() }
            }
            SettingsView.note(SendingWords.imapAddresses)
        }
    }

    @ViewBuilder private func inputs(for alias: Binding<SendingForm.Alias>) -> some View {
        StepInput(label: "Name", text: alias.name, names: true)
        StepInput(label: "Address", text: alias.email)
    }

    /// Gmail: the ones it lets this account send from, to read.
    private var listed: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: "Other addresses")
                .font(Theme.sans(10, weight: .medium))
                .foregroundStyle(Theme.secondary)
            ForEach(form.mailboxAddresses, id: \.email) { address in
                Text(verbatim: address.email)
                    .font(Theme.sans(SettingsType.body))
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
            }
            SettingsView.note(
                inbox.provider == .outlook
                    ? SendingWords.outlookAddresses
                    : SendingWords.gmailAddresses(some: !form.mailboxAddresses.isEmpty))
        }
    }

    private func save() {
        Task {
            if await form.save(in: store) { done() }
        }
    }
}

/// Settings' words on how an inbox sends.
enum SendingWords {
    static let link = "Name, signature and addresses…"

    static let imapAddresses = "Only addresses your mail provider lets this mailbox send from."

    static let outlookAddresses = "None. Usual Mail sends from an Outlook mailbox's own address only."

    static func gmailAddresses(some: Bool) -> String {
        let source = "Gmail's settings, under Accounts, “Send mail as”."
        return some ? "From \(source)" : "None. Add them in \(source)"
    }

    /// What a signature does, and how far over the limit a long one is.
    static func signature(length: Int) -> String {
        let over = length - SendingForm.longestSignature
        guard over > 0 else { return "Added under every mail from this inbox." }
        return over == 1 ? "1 character too long." : "\(over.formatted()) characters too long."
    }
}
