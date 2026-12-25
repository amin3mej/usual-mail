import SwiftUI
import UsualMailKit

#if os(macOS)
    import AppKit
#endif

/// What pressing a mail's row does, where rows can be picked (`ListPicks`).
enum RowPress: Equatable {
    case open, toggle, stretch

    /// On the Mac ⌘ picks the row and ⇧ every row up to it, as in the Finder; without them a click opens the mail,
    /// whatever is picked. A finger holds no keys: while rows are picked, a tap picks.
    static func of(shift: Bool, command: Bool, picking: Bool, pointer: Bool = Pointer.exists) -> RowPress {
        if shift { return .stretch }
        if command { return .toggle }
        return picking && !pointer ? .toggle : .open
    }
}

/// A row's press, for its button's action: `press { open() }`. Outside a list whose rows can be picked it opens.
struct PressesRow: DynamicProperty {
    @Environment(\.listPicks) private var picks
    @Environment(\.listCursor) private var cursor
    @Environment(\.pickedRow) private var row
    @Environment(\.heldKeys) private var heldKeys

    @MainActor
    func callAsFunction(_ open: () -> Void) {
        guard let picks, let row else { return open() }
        let keys = heldKeys.now()
        switch RowPress.of(
            shift: keys.contains(.shift), command: keys.contains(.command), picking: picks.isPicking)
        {
        case .open: open()
        case .toggle: picks.toggle(row)
        case .stretch: picks.stretch(to: row, from: cursor?.chosen)
        }
    }
}

/// The keys held while a row is pressed.
struct HeldKeys: Sendable {
    var now: @MainActor @Sendable () -> EventModifiers = {
        #if os(macOS)
            let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
            var keys: EventModifiers = []
            if flags.contains(.shift) { keys.insert(.shift) }
            if flags.contains(.command) { keys.insert(.command) }
            return keys
        #else
            return []
        #endif
    }
}

extension EnvironmentValues {
    @Entry var heldKeys = HeldKeys()
}

extension View {
    /// For a mail's row that starts with its sender's picture, `top` points down: a click or a tap on the picture picks
    /// the row, and a picked row shows a tick over it. Under what the row's menu and its drag take in on the Mac, so
    /// the picture has them too; over them on the iPhone, where a press on the picture starts picking
    /// (`picksByDragging`). Nothing outside a list whose rows can be picked.
    func pickMark(top: CGFloat = 0) -> some View {
        overlay(alignment: .topLeading) { PickMark(top: top) }
    }

    /// The same for VoiceOver, as an action on the row; after what makes it one element.
    func pickAction() -> some View {
        modifier(PickAction())
    }
}

/// What picks the row, over its picture: a tick once picked; on the Mac, under the pointer, the ring that picks it. A
/// button there. On the iPhone a tap, as a button has the finger from its first touch and the press that picks by
/// dragging (`picksByDragging`) would never begin.
private struct PickMark: View {
    let top: CGFloat
    @Environment(\.listPicks) private var picks
    @Environment(\.listCursor) private var cursor
    @Environment(\.pickedRow) private var row
    @Environment(\.heldKeys) private var heldKeys

    /// How far past the picture a press still counts: on the iPhone to the screen's edge, for a finger.
    static let reach =
        Pointer.exists
        ? EdgeInsets(top: 4, leading: 5, bottom: 4, trailing: 4)
        : EdgeInsets(top: 10, leading: Theme.pageInset, bottom: 10, trailing: 6)

    var body: some View {
        if let picks, let row {
            Group {
                let label = PickMarkLabel(picked: picks.holds(row))
                    .padding(Self.reach)
                    .contentShape(Rectangle())
                if Pointer.exists {
                    Button {
                        if heldKeys.now().contains(.shift) {
                            picks.stretch(to: row, from: cursor?.chosen)
                        } else {
                            picks.toggle(row)
                        }
                    } label: {
                        label
                    }
                    .buttonStyle(PlainControlStyle())
                    .keyTooltip(picks.holds(row) ? "Deselect" : "Select", "X", edge: .trailing)
                } else {
                    label.onTapGesture { picks.toggle(row) }
                }
            }
            .offset(x: -Self.reach.leading, y: top - Self.reach.top)
            // The row's own action says it (`pickAction`).
            .accessibilityHidden(true)
        }
    }
}

private struct PickMarkLabel: View {
    let picked: Bool
    @Environment(\.isControlHovered) private var hovered

    var body: some View {
        ZStack {
            if picked {
                Circle().fill(Theme.ink)
                Icon.tick.view(size: 11, tint: .white)
            } else if hovered {
                Circle().fill(.white)
                Icon.unseen.view(size: Avatar.side, tint: Theme.secondary)
            }
        }
        .grownFrame(width: Avatar.side, height: Avatar.side)
        .animation(Motion.step, value: picked)
        .animation(Motion.step, value: hovered)
    }
}

/// One view whether the row can be picked or not: a row that is one of two keeps a lazy list from coming back to it
/// (`keepsTopRow`).
private struct PickAction: ViewModifier {
    @Environment(\.listPicks) private var picks
    @Environment(\.pickedRow) private var row

    func body(content: Content) -> some View {
        content.accessibilityActions {
            if let picks, let row {
                Button(picks.holds(row) ? "Deselect" : "Select") { picks.toggle(row) }
            }
        }
    }
}
