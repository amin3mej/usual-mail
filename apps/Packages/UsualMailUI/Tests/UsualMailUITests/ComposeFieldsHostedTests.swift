import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// The composer's lines laid out in a window: a To line grows with the people on it, and the people suggested come
/// under it, never over what is being typed.
@MainActor
struct ComposeFieldsHostedTests {
    /// Where things are, as SwiftUI lays them out.
    private final class Seen {
        var row: CGRect = .zero
        var below: CGRect = .zero
        /// What hangs under the line, once it shows.
        var list: CGRect?
    }

    private struct Lines: View {
        let model: ComposeModel
        let seen: Seen
        @FocusState private var focus: ComposeFocus?

        var body: some View {
            VStack(spacing: 0) {
                PeopleField(field: .to, model: model, focus: $focus)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .global)
                    } action: {
                        seen.row = $0
                    }
                Color.clear.frame(height: 40)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .global)
                    } action: {
                        seen.below = $0
                    }
            }
            .frame(width: 342)
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    /// The lines in a window far off any screen.
    @MainActor
    private final class Stage {
        let window: NSWindow
        let host: NSHostingView<Lines>

        init(_ model: ComposeModel, _ seen: Seen) {
            host = NSHostingView(rootView: Lines(model: model, seen: seen))
            window = NSWindow(
                contentRect: NSRect(x: -4_000, y: -4_000, width: 400, height: 500), styleMask: [.titled],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
        }

        /// A pause for SwiftUI to lay out what changed.
        func settle() async throws {
            for _ in 0..<12 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    @Test func theLineGrowsWithThePeopleOnItUpToThreeLines() async throws {
        #expect(Theme.registerFonts().isEmpty)
        let model = ComposeModel(.new(inboxId: "inb_harbor"), store: try await heldStore())
        let seen = Seen()
        let stage = Stage(model, seen)
        defer { stage.window.close() }
        let line = ComposeType.chip + FlowLayout.lineSpacing
        // Two of them fit on a line; after three lines they scroll.
        for (count, height) in [(0, 0), (1, 0), (3, line), (6, 2 * line), (30, 2 * line), (1, 0)] {
            model.to = (0..<count).map { Address(name: "Somebody Long \($0)", email: "p\($0)@people.example") }
            try await stage.settle()
            #expect(seen.row.height == ComposeType.row + height, "\(count) people")
            #expect(seen.below.minY == seen.row.maxY, "\(count) people")
        }
    }

    @Test func whatHangsUnderALineIsNeverOverIt() async throws {
        let seen = Seen()
        let shown = true
        let root = VStack(spacing: 0) {
            Color.clear.frame(height: 40)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .global)
                } action: {
                    seen.row = $0
                }
                .hanging(leading: 52) {
                    if shown {
                        Color.clear.frame(width: 100, height: 60)
                            .onGeometryChange(for: CGRect.self) {
                                $0.frame(in: .global)
                            } action: {
                                seen.list = $0
                            }
                            .transition(.opacity)
                    }
                }
            Spacer()
        }
        let host = NSHostingView(rootView: root.frame(width: 300, height: 200))
        host.layoutSubtreeIfNeeded()
        try await waitUntil("the list is laid out") { seen.list != nil }
        let list = try #require(seen.list)
        #expect(list == CGRect(x: seen.row.minX + 52, y: seen.row.maxY + 2, width: 100, height: 60))
    }
}
