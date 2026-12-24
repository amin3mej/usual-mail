import SwiftUI
import UsualMailKit

/// "Agents", on Settings' AI tab (docs/contract-agents.md): the assistants and agents the person let at their mail,
/// each opening on what it may do in every inbox and what it read and did (`AgentSheet`), and connecting Claude or
/// ChatGPT (`ConnectAssistantSheet`). That ends in a browser, and no event tells of it, so they are asked for as the
/// tab shows and again each time the app comes to the front. Only on a server that limits agents, since 0.4.0.
struct AgentsSection: View {
    @Environment(MailStore.self) private var store
    @Environment(\.windowSize) private var window
    #if os(macOS)
        @Environment(\.appearsActive) private var inFront
    #else
        @Environment(\.scenePhase) private var phase
        private var inFront: Bool { phase == .active }
    #endif
    @State private var list: AgentList?
    @State private var isConnecting = false

    var body: some View {
        if let info = store.assistantAddress {
            SettingsView.group(AgentWords.title, footer: [AgentWords.always]) {
                if let list, let agents = list.agents {
                    if agents.isEmpty {
                        SettingsView.words(AgentWords.none)
                            .transition(.blurReveal)
                    }
                    ForEach(agents) { agent in
                        AgentRow(agent: agent, list: list)
                            .transition(.blurReveal)
                    }
                } else if let failure = list?.failure {
                    SettingsView.refusal(failure)
                        .transition(.blurReveal)
                }
                SettingsView.action("\(ConnectAssistantSheet.title)…") { isConnecting = true }
                    .sheet(isPresented: $isConnecting) {
                        ConnectAssistantSheet(info: info) { isConnecting = false }
                            .inSettingsSheet(store, window)
                    }
            }
            .animation(Motion.move, value: list?.agents)
            .animation(Motion.reveal, value: list?.failure)
            .task(id: inFront) {
                let list = list ?? AgentList(store: store)
                self.list = list
                if inFront || list.agents == nil { await list.load() }
            }
            .onAppear { if LaunchOptions.current.agent == "connect" { isConnecting = true } }
        }
    }
}

/// One agent and what it may do, in a line; pressing it shows the rest.
private struct AgentRow: View {
    let agent: Device
    let list: AgentList
    @Environment(MailStore.self) private var store
    @Environment(\.windowSize) private var window
    @State private var isOpen = false

    var body: some View {
        Button {
            isOpen = true
        } label: {
            HStack(spacing: 10) {
                Icon.agent.view()
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: agent.name)
                        .font(Theme.sans(SettingsType.body))
                        .foregroundStyle(Theme.ink)
                    Text(verbatim: AgentWords.summary(list.levels(of: agent), in: store.lists.inboxes))
                        .font(Theme.sans(SettingsType.note))
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 12)
                Image(systemName: "chevron.right")
                    .font(.system(size: SettingsType.note, weight: .semibold))
                    .foregroundStyle(Theme.time)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainControlStyle())
        .accessibilityHint("Changes what it may do, and shows what it did")
        .sheet(isPresented: $isOpen) {
            AgentSheet(agent: agent, list: list) { isOpen = false }
                .inSettingsSheet(store, window)
        }
        .onAppear { if LaunchOptions.current.agent == agent.id { isOpen = true } }
    }
}
