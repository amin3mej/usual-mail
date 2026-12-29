import SwiftUI
import UsualMailKit

/// Settings' Home section (the owner's words of 2026-12-29: "as title, we show a very short summary of the email, and
/// then in the subtitle, we show the sender", so that Home is "much more calm"): off until the person turns it on, and
/// kept on this device.
struct HomeSection: View {
    @AppStorage(ShortWords.key) private var short = false

    var body: some View {
        SettingsView.group(
            "Home",
            footer: ["Home says what each mail is about in a few words, with only its sender under them."]
        ) {
            Toggle("Short titles", isOn: $short)
                .rowSwitch()
                .foregroundStyle(Theme.ink)
                .pointer()
        }
    }
}
