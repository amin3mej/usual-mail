import SwiftUI
import UsualMailKit

/// How Claude or ChatGPT is connected: the address to give it, where in each, and Claude Code's command. The rest
/// happens on the server's own page, which the assistant opens in the browser. An address only the server's own
/// computer has takes an assistant there, such as Claude Code, but not one that comes from the internet.
struct ConnectAssistantSheet: View {
    let info: AgentsInfo
    let done: () -> Void
    @Environment(\.windowSize) private var window

    static let title = "Connect Claude or ChatGPT"
    static let how =
        "Give the assistant this address. It brings you to a page of your server, where you choose which inboxes it may "
        + "read, and in which it may also leave drafts. No password or code leaves your server."
    static let claude =
        "Choose Add, then Add custom connector, paste the address and connect it. In a Team or Enterprise organisation "
        + "an owner adds it first."
    static let chatGPT =
        "On the web, press the plus and choose Add custom MCP server. Paste the address as the server URL, choose OAuth, "
        + "create it as a plugin and install it."
    static let claudeCode = "Run this in a terminal, then type /mcp in Claude Code to sign in."
    static let needsPublic =
        "Claude and ChatGPT come from the internet, so they need your server at a public https address, which it doesn't "
        + "have or doesn't know of. The guide says how to give it one."
    static let here = "On your server's own computer, Claude Code can connect already."
    static let connectors = URL(string: "https://claude.ai/customize/connectors")!
    static let plugins = URL(string: "https://chatgpt.com/plugins")!

    static func command(_ address: String) -> String { "claude mcp add --transport http usual-mail \(address)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepTitle(Self.title)
            FittedScroll(cap: .infinity, floor: 120) {
                VStack(alignment: .leading, spacing: 16) {
                    if info.isPublic, let address = info.connect { open(at: address) } else { closed }
                    if let guide = Onboarding.assistantGuide {
                        WebLink(title: "Open the guide", destination: guide)
                    }
                }
            }
            HStack {
                Spacer(minLength: 0)
                Button(action: done) {
                    LightButtonLabel(title: "Done")
                }
                .buttonStyle(PlainControlStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        #if os(macOS)
            .sheetWidth(420)
        #else
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        #endif
        .frame(maxHeight: AddMailboxSheet.maxHeight(window: window), alignment: .top)
    }

    @ViewBuilder private func open(at address: String) -> some View {
        StepText(Self.how, color: Theme.ink)
        CopyValueRow(label: "Address for assistants", value: address)
        NumberedStep(title: "Claude", page: Self.connectors, place: "claude.ai") { StepText(Self.claude) }
        NumberedStep(title: "ChatGPT", page: Self.plugins, place: "chatgpt.com") { StepText(Self.chatGPT) }
        claudeCode(Self.claudeCode, at: address)
    }

    /// Without an address on the internet.
    @ViewBuilder private var closed: some View {
        StepText(Self.needsPublic, color: Theme.ink)
        if let address = info.connect { claudeCode("\(Self.here) \(Self.claudeCode)", at: address) }
    }

    private func claudeCode(_ words: String, at address: String) -> some View {
        NumberedStep(title: "Claude Code") {
            StepText(words)
            CopyValueRow(label: "Command", value: Self.command(address))
        }
    }
}

extension View {
    /// A sheet's own share of the store, the window it is on and its text size, and on the iPhone its height, and its
    /// ground, on which the white fields show.
    func inSettingsSheet(_ store: MailStore, _ window: CGSize) -> some View {
        environment(store)
            .environment(\.windowSize, window)
            .presentedTextSize()
            #if os(iOS)
                .presentationDetents([.large])
                .presentationBackground(Color(uiColor: .systemGroupedBackground))
            #endif
    }
}
