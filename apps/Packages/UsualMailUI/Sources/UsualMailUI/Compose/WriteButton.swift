import SwiftUI
import UsualMailKit

/// Writes a new mail: a round glass button over the wallpaper, at the Mac card's right, across from search, and beside
/// search in the iPhone's top row over the lists (the owner's words of 2026-12-24: "move the (write new email) button
/// to top next to search button"; it was in the card's bottom corner). From the inbox whose profile shows; from "All
/// inboxes" the composer asks which company is writing.
struct WriteButton: View {
    let inboxId: String?
    @Environment(\.compose) private var compose

    var body: some View {
        if let compose {
            Button {
                compose(.new(inboxId: inboxId))
            } label: {
                RailIcon(icon: .write, size: ControlSize.icon)
                    .glassControl()
                    .contentShape(Circle())
            }
            .buttonStyle(PlainControlStyle())
            .keyTooltip("New mail", "C", menu: "⌘N")
            .accessibilityLabel("New mail")
            .largeContent("New mail", .write)
            .barTextSize()
        }
    }
}
