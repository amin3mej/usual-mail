import SwiftUI
import UsualMailKit

/// What the keys have open over the window: the list of them, or the times to snooze until. The keys choose in it and
/// close it (`KeyDesk.answer`); so does the pointer, a click anywhere else closing it.
struct KeysPanel: View {
    let desk: KeyDesk
    let tasks: Bool
    let writes: Bool
    let snooze: (KeyDesk.Snoozing.Choice) -> Void

    var body: some View {
        ZStack {
            if let panel = desk.panel {
                Color.black.opacity(0.06)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { desk.panel = nil }
                    .trackpadSwipeShield()
                    .accessibilityHidden(true)
                    .transition(.opacity)
                Group {
                    switch panel {
                    case .keys: KeyList(columns: KeyWords.columns(tasks: tasks, writes: writes))
                    case .snooze(let snoozing): SnoozeList(snoozing: snoozing, choose: snooze)
                    }
                }
                .background(.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 20))
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.hairline, lineWidth: 1))
                .shadow(color: .black.opacity(0.12), radius: 24, y: 8)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { desk.panel = nil }
                .transition(.blurReveal)
            }
        }
        .animation(Motion.reveal, value: desk.panel == nil)
    }
}

/// The list of the keys, in three columns; in one that scrolls where the window has no room for them, as with larger
/// text.
private struct KeyList: View {
    let columns: [[KeyWords.Group]]

    var body: some View {
        ViewThatFits {
            HStack(alignment: .top, spacing: 26) { groups }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) { groups }
            }
            .scrollIndicators(.never)
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(24)
    }

    private var groups: some View {
        ForEach(columns, id: \.self) { groups in
            VStack(alignment: .leading, spacing: 18) {
                ForEach(groups, id: \.self) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: group.title)
                            .sans(11, weight: .semibold)
                            .foregroundStyle(Theme.time)
                            .padding(.bottom, 2)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(group.lines, id: \.self) { KeyLine(line: $0) }
                    }
                }
            }
        }
    }
}

private struct KeyLine: View {
    let line: KeyWords.Line

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 3) {
                ForEach(Array(line.keys.enumerated()), id: \.offset) { index, key in
                    if index > 0, line.inTurn { small("then") }
                    KeyCap(key: key)
                }
                if !line.or.isEmpty {
                    small("or")
                    ForEach(line.or, id: \.self) { KeyCap(key: $0) }
                }
            }
            .grownFrame(width: 88, alignment: .leading)
            Text(verbatim: line.words)
                .sans(12)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }

    private func small(_ word: String) -> some View {
        Text(verbatim: word)
            .sans(10)
            .foregroundStyle(Theme.time)
            .fixedSize()
    }
}

/// A key as it is on the keyboard.
struct KeyCap: View {
    let key: String

    var body: some View {
        Text(verbatim: key)
            .sans(11, weight: .medium)
            .foregroundStyle(Theme.ink)
            .fixedSize()
            .padding(.horizontal, 5)
            .grownFrame(minWidth: 20, minHeight: 20)
            .background(.white, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// "Snooze until": the bar's times, each with the number that chooses it.
private struct SnoozeList: View {
    let snoozing: KeyDesk.Snoozing
    let choose: (KeyDesk.Snoozing.Choice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "Snooze")
                .sans(11, weight: .semibold)
                .foregroundStyle(Theme.time)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(snoozing.choices.enumerated()), id: \.element.id) { index, choice in
                Row(choice: choice, number: index + 1, chosen: index == snoozing.chosen) { choose(choice) }
            }
        }
        .padding(8)
        .grownFrame(minWidth: SnoozeMenu.minWidth)
        .fixedSize()
    }

    private struct Row: View {
        let choice: KeyDesk.Snoozing.Choice
        let number: Int
        let chosen: Bool
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: 24) {
                    Text(verbatim: choice.title)
                        .sans(12)
                        .foregroundStyle(Theme.ink)
                        .fixedSize()
                    Spacer(minLength: 0)
                    KeyCap(key: "\(number)")
                }
                .padding(.horizontal, 10)
                .grownFrame(height: 32)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .background(
                    Color.black.opacity(chosen ? 0.06 : hovering ? 0.035 : 0), in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(PlainControlStyle())
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .onHover { hovering = $0 }
        }
    }
}
