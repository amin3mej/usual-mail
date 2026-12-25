import SwiftUI
import UsualMailKit

/// One agent, opened from its row in Settings' AI tab: what it may do in each inbox, which holds as soon as it is
/// chosen, so nothing here waits for a Save; what it read and did, newest first; and removing it.
struct AgentSheet: View {
    let agent: Device
    let list: AgentList
    let done: () -> Void
    @State private var isAsking = false
    @Environment(MailStore.self) private var store
    @Environment(\.windowSize) private var window

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                StepTitle(agent.name)
                StepText(AgentWords.facts(agent, now: store.now))
            }
            .padding([.horizontal, .top], 24)
            .padding(.bottom, 8)
            SettingsView.page {
                access
                AgentLogSection(agent: agent)
                SettingsView.group(nil) {
                    SettingsView.action("Remove \(agent.name)…", destructive: true) { isAsking = true }
                        .question(AgentWords.remove(agent), isPresented: $isAsking) {
                            Task { if await list.remove(agent) { done() } }
                        }
                }
            }
            .fadesAtTheFoot()
            if let refusal = list.refusals[agent.id] {
                SettingsView.refusal(refusal)
                    .padding(.horizontal, 24)
                    .transition(.blurReveal)
            }
            HStack {
                Spacer(minLength: 0)
                Button(action: done) {
                    LightButtonLabel(title: "Done")
                }
                .buttonStyle(PlainControlStyle())
                .keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 24)
            .padding(.top, 12)
        }
        .animation(Motion.reveal, value: list.refusals[agent.id])
        #if os(macOS)
            // As tall whatever the log holds, so it doesn't jump as that comes.
            .sheetWidth(440)
            .frame(height: min(640, AddMailboxSheet.maxHeight(window: window) ?? 640))
        #endif
    }

    private var access: some View {
        SettingsView.group(AgentWords.may, footer: Self.explained + [AgentWords.limits]) {
            ForEach(store.lists.inboxes) { inbox in
                InboxLevel(inbox: inbox, level: list.levels(of: agent)[inbox.id]) { level in
                    Task { await list.give(level, to: agent, in: inbox.id) }
                }
            }
        }
    }

    private static let explained = AgentLevel.known.compactMap { level in
        AgentWords.explain(level).map { "\(AgentWords.name(level)): \($0)" }
    }
}

/// What the agent may do in one inbox.
struct InboxLevel: View {
    let inbox: Inbox
    let level: AgentLevel?
    let choose: (AgentLevel?) -> Void

    var body: some View {
        LineOrStack {
            HStack(spacing: 10) {
                Icon(inbox.icon).view()
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: inbox.name)
                        .foregroundStyle(Theme.ink)
                    if !inbox.agentAccess, level == nil { SettingsView.note(AgentWords.closed) }
                }
            }
            LineSpacer(minLength: 12)
            // As optional as the options: a picker shows, and gives back, only a tag of its selection's own type.
            Picker(inbox.name, selection: Binding<AgentLevel?>(get: { level }, set: { choose($0) })) {
                SettingsView.choice(AgentWords.nothing).tag(AgentLevel?.none)
                ForEach(Self.options(with: level), id: \.self) {
                    SettingsView.choice(AgentWords.name($0)).tag(AgentLevel?.some($0))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .tint(Theme.secondary)
            .fixedSize()
        }
    }

    /// The levels to choose from: a newer server's too, when it is the one the agent has.
    static func options(with level: AgentLevel?) -> [AgentLevel] {
        AgentLevel.known + [level].compactMap(\.self).filter { !AgentLevel.known.contains($0) }
    }
}

/// What the agent read and did, asked for as the sheet opens.
struct AgentLogSection: View {
    let agent: Device
    @State private var log: AgentLog?
    @Environment(MailStore.self) private var store

    var body: some View {
        SettingsView.group(AgentWords.did, footer: [AgentWords.kept]) {
            if let entries = log?.entries {
                if entries.isEmpty { SettingsView.words(AgentWords.nothingYet) }
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: AgentWords.log(entry))
                            .foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        SettingsView.note(AgentWords.place(entry, in: store.lists.inboxes, now: store.now))
                    }
                    .accessibilityElement(children: .combine)
                }
            } else if log?.failure == nil {
                ProgressView().controlSize(.small)
            }
            if let failure = log?.failure { SettingsView.refusal(failure) }
            if let log, log.hasOlder || log.failure != nil {
                SettingsView.action(log.isLoading ? "Loading…" : log.entries == nil ? "Try again" : "Show older") {
                    Task { if log.entries == nil { await log.load() } else { await log.loadOlder() } }
                }
                .disabled(log.isLoading)
            }
        }
        .task {
            let log = log ?? AgentLog(of: agent, store: store)
            self.log = log
            await log.load()
        }
    }
}
