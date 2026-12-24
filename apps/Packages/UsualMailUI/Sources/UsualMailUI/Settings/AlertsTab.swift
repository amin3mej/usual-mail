import SwiftUI
import UsualMailKit

/// Settings' Alerts tab: whether this device shows them, what each inbox alerts for (`AlertsSheet`), and the senders
/// chosen on their own, which any mail's menu does (`SenderAlertsMenu`). Only on a server that raises alerts.
struct AlertsTab: View {
    @Environment(MailStore.self) private var store
    /// Why a sender's choice was refused, by sender, until it is tried again.
    @State private var refusals: [SenderKey: String] = [:]

    var body: some View {
        SettingsView.page(.alerts) {
            AlertsHere()
            SettingsView.group("Inboxes") {
                ForEach(store.lists.inboxes) { InboxAlertsRow(inbox: $0) }
            }
            if let senders = store.alertSenders {
                SettingsView.group("Senders", footer: [AlertWords.senders]) {
                    if senders.isEmpty { SettingsView.words(AlertWords.noSenders) }
                    ForEach(Self.sorted(senders)) { sender in
                        AlertSenderRow(
                            sender: sender, inboxName: store.lists.inbox(id: sender.inboxId)?.name ?? "its inbox",
                            refusal: refusals[sender.id]
                        ) { choose($0, for: sender) }
                        .transition(.blurReveal)
                    }
                }
            }
        }
        .animation(Motion.move, value: store.alertSenders)
        .animation(Motion.reveal, value: refusals)
    }

    /// By name, then address, then inbox.
    static func sorted(_ senders: [AlertSender]) -> [AlertSender] {
        senders.sorted {
            let names = ($0.shownName, $1.shownName)
            switch names.0.localizedStandardCompare(names.1) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return ($0.address, $0.inboxId) < ($1.address, $1.inboxId)
            }
        }
    }

    private func choose(_ alerts: SenderAlerts?, for sender: AlertSender) {
        refusals[sender.id] = nil
        Task {
            let from = Address(name: sender.name, email: sender.address)
            if let refusal = await store.setAlerts(alerts, from: from, in: sender.inboxId) {
                refusals[sender.id] = refusal
            }
        }
    }
}

extension AlertSender {
    var shownName: String { Address(name: name, email: address).displayName }
}

/// This device: its switch, what the system allows, and what makes alerts come (on the Mac the app being open; on the
/// iPhone the relay, with a test).
private struct AlertsHere: View {
    @Environment(MailStore.self) private var store
    #if os(macOS)
        @Environment(\.appearsActive) private var inFront
    #else
        @Environment(\.scenePhase) private var phase
        private var inFront: Bool { phase == .active }
    #endif
    private var desk: AlertDesk { .shared }

    var body: some View {
        SettingsView.group(SettingsWords.deviceTitle, footer: footer) {
            if desk.comes {
                Toggle(
                    AlertWords.onThisDevice,
                    isOn: Binding(get: { desk.isOn }, set: { on in Task { await desk.setOn(on) } })
                )
                .toggleStyle(.switch)
                .foregroundStyle(Theme.ink)
                .pointer()
                if desk.isOn, desk.permission == .refused {
                    SettingsView.refusal(AlertWords.refused)
                    SettingsView.action(AlertWords.openSettings) { Links.open(Links.notificationSettings) }
                }
                #if os(macOS)
                    if desk.isOn { OpenAtLogin() }
                #else
                    if desk.isOn, desk.permission == .allowed, let phone = desk.phone { PhoneTest(phone: phone) }
                #endif
            } else {
                SettingsView.words(AlertWords.noRelay)
            }
        }
        .animation(Motion.reveal, value: desk.isOn)
        .animation(Motion.reveal, value: desk.permission)
        // Again on the way back from the system's settings.
        .task(id: inFront) {
            if inFront { await desk.settle(with: store) }
        }
    }

    private var footer: [String] {
        guard desk.comes else { return [AlertWords.what] }
        #if os(macOS)
            return [AlertWords.what, AlertWords.whileOpen]
        #else
            return [AlertWords.what]
        #endif
    }
}

#if os(iOS)
    /// Why alerts don't reach this iPhone, and a test that they do.
    private struct PhoneTest: View {
        let phone: PhoneAlerts

        var body: some View {
            if let problem = phone.problem { SettingsView.refusal(problem) }
            SettingsView.action(phone.isTesting ? "Sending…" : "Send a test alert") { Task { await phone.test() } }
                .disabled(phone.isTesting)
            if let tested = phone.tested {
                if tested.result == .sent {
                    SettingsView.words(AlertWords.tested(tested))
                } else {
                    SettingsView.refusal(AlertWords.tested(tested))
                }
            }
        }
    }
#endif

/// What one inbox alerts for, in a line; pressing it changes it.
private struct InboxAlertsRow: View {
    let inbox: Inbox
    @Environment(MailStore.self) private var store
    @Environment(\.windowSize) private var window
    @State private var editing = false

    var body: some View {
        Button {
            editing = true
        } label: {
            HStack(spacing: 10) {
                Icon(inbox.icon).view()
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: inbox.name)
                        .font(Theme.sans(SettingsType.body))
                        .foregroundStyle(Theme.ink)
                    Text(
                        verbatim: AlertWords.summary(
                            inbox.alerts ?? InboxAlerts(), twelveHour: EventWords.usesTwelveHours(.current))
                    )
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
        .accessibilityHint("Changes what it alerts for")
        .sheet(isPresented: $editing) {
            AlertsSheet(inbox: inbox) { editing = false }
                .environment(store)
                .environment(\.windowSize, window)
                #if os(iOS)
                    .presentationDetents([.large])
                    .presentationBackground(Color(uiColor: .systemGroupedBackground))
                #endif
        }
    }
}

/// A sender chosen on their own; letting them follow their inbox again takes the row away.
private struct AlertSenderRow: View {
    let sender: AlertSender
    let inboxName: String
    let refusal: String?
    let choose: (SenderAlerts?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Avatar(name: sender.shownName, key: sender.address)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: sender.shownName)
                        .font(Theme.sans(SettingsType.body))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Text(verbatim: sender.shownName == sender.address ? inboxName : sender.address)
                        .font(Theme.sans(SettingsType.note))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 12)
                // As optional as the options: a picker shows, and gives back, only a tag of its selection's own type.
                Picker(
                    "Alerts from \(sender.shownName)",
                    selection: Binding<SenderAlerts?>(get: { sender.alerts }, set: { choose($0) })
                ) {
                    ForEach(SenderAlertsChoice.options, id: \.self) { option in
                        Text(verbatim: SenderAlertsChoice.title(of: option)).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(Theme.secondary)
                .fixedSize()
            }
            if let refusal { SettingsView.refusal(refusal) }
        }
        .padding(.vertical, 2)
    }
}
