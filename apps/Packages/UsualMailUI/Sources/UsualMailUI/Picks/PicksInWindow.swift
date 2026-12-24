import SwiftUI

/// A window's picks, for the lists and the bar in it. Going anywhere else ends them: another list, another profile, a
/// mail opened.
struct PicksInWindow: ViewModifier {
    let picks: ListPicks
    let nav: Navigation

    func body(content: Content) -> some View {
        content
            .environment(\.listPicks, picks)
            .onChange(of: nav) { picks.clear() }
    }
}
