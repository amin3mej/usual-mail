#if os(macOS)
    import ServiceManagement
    import SwiftUI

    /// Whether the Mac opens the app as the person logs in, in Settings' Alerts tab, as alerts come while it is open.
    struct OpenAtLogin: View {
        @State private var status = SMAppService.mainApp.status
        @State private var refusal: String?

        var body: some View {
            Toggle(
                AlertWords.atLogin,
                isOn: Binding(get: { status == .enabled || status == .requiresApproval }, set: { set($0) })
            )
            .toggleStyle(.switch)
            .foregroundStyle(Theme.ink)
            .pointer()
            if status == .requiresApproval {
                SettingsView.refusal(AlertWords.approveLogin)
                SettingsView.action(AlertWords.openSettings) { SMAppService.openSystemSettingsLoginItems() }
            }
            if let refusal { SettingsView.refusal(refusal) }
        }

        private func set(_ on: Bool) {
            refusal = nil
            do {
                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                refusal = error.localizedDescription
            }
            status = SMAppService.mainApp.status
        }
    }
#endif
