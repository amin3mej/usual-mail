import SwiftUI
import UsualMailKit

/// "Alerts from Maya Kim" in a mail's system menus: the choices, the current one ticked.
struct SenderAlertsMenu: View {
    let choice: SenderAlertsChoice
    @Environment(MailStore.self) private var store

    var body: some View {
        Menu {
            ForEach(SenderAlertsChoice.options, id: \.self) { option in
                Toggle(
                    SenderAlertsChoice.title(of: option),
                    isOn: Binding(
                        get: { option == choice.chosen }, set: { _ in choice.choose(option, in: store) }))
            }
        } label: {
            Text(verbatim: choice.title)
            #if os(iOS)
                Icon.alerts.menuImage
            #endif
        }
    }
}

extension SenderAlertsChoice {
    @MainActor
    func choose(_ option: SenderAlerts?, in store: MailStore) {
        guard option != chosen else { return }
        Task { await store.setAlerts(option, from: sender, in: inboxId) }
    }
}
