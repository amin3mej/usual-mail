import AppKit
import SwiftUI
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// The agents in Settings, in a window (`AgentsSection`, `AgentSheet`): when they are asked for, and an agent's log.
@MainActor
@Suite(.serialized)
struct AgentsSectionTests {
    private let claude = Device(
        id: "dev_claude", name: "Claude", kind: .agent, inboxIds: ["inb_harbor"], levels: ["inb_harbor": .draft],
        app: "https://claude.ai/oauth/client.json", createdAt: SampleData.bundled.now)

    private func open(
        _ store: MailStore, inFront: Bool = true, @ViewBuilder _ content: () -> some View
    ) async throws -> ClickedWindow {
        #expect(Theme.registerFonts().isEmpty)
        let window = ClickedWindow(
            SettingsView.page { content() }.environment(store).environment(
                \.windowSize, CGSize(width: 1512, height: 982)
            )
            .environment(\.appearsActive, inFront), width: 440, height: 700)
        try await Task.sleep(for: .milliseconds(400))
        return window
    }

    /// How tall the section is with nothing but its button in it.
    private func empty() async throws -> CGFloat {
        let window = try await open(try await heldStore()) {
            SettingsView.group(AgentWords.title, footer: [AgentWords.always]) {
                SettingsView.action("\(ConnectAssistantSheet.title)…") {}
            }
        }
        defer { window.close() }
        return window.scrolledHeight
    }

    @Test func anOlderServerHasNoSuchPart() async throws {
        let server = AgentServer([claude])
        let older = try await open(try await server.store(limits: false)) { AgentsSection() }
        defer { older.close() }
        let nothing = try await open(try await server.store()) { EmptyView() }
        defer { nothing.close() }
        #expect(older.scrolledHeight == nothing.scrolledHeight)
        #expect(server.asked("GET /v1/devices") == 0)
    }

    /// In a window beside another app's too, which isn't in front.
    @Test(arguments: [true, false]) func theyAreAskedForAsItShows(inFront: Bool) async throws {
        let server = AgentServer([claude])
        let window = try await open(try await server.store(), inFront: inFront) { AgentsSection() }
        defer { window.close() }
        try await waitUntil("they are asked for") { server.asked("GET /v1/devices") == 1 }
        let empty = try await empty()
        try await waitUntil("a row shows it") { window.scrolledHeight > empty + 30 }
        #expect(server.asked("GET /v1/devices") == 1)
    }

    /// One connected in the browser meanwhile is there on the way back.
    @Test func backInFrontTheyAreAskedForAgain() async throws {
        let front = Front()
        let server = AgentServer([claude])
        let window = try await open(try await server.store()) { InFront(front: front) }
        defer { window.close() }
        let empty = try await empty()
        // Not only asked for: with the answer still on its way they would be asked for again at once.
        try await waitUntil("a row shows it") { window.scrolledHeight > empty + 30 }
        #expect(server.asked("GET /v1/devices") == 1)
        front.isIn = false
        try await Task.sleep(for: .milliseconds(200))
        #expect(server.asked("GET /v1/devices") == 1)
        front.isIn = true
        try await waitUntil("they are asked for again") { server.asked("GET /v1/devices") == 2 }
    }

    @Test func whyTheyCouldntBeAskedForIsSaid() async throws {
        let server = AgentServer([])
        server.refuse("This server is being updated and answers again in a few minutes. Your mail is safe meanwhile.")
        let window = try await open(try await server.store()) { AgentsSection() }
        defer { window.close() }
        let empty = try await empty()
        try await waitUntil("it says why") { window.scrolledHeight > empty + 30 }
    }

    @Test func withNoneItSaysWhatOneIsFor() async throws {
        let window = try await open(try await AgentServer([]).store()) { AgentsSection() }
        defer { window.close() }
        let empty = try await empty()
        try await waitUntil("it says so") { window.scrolledHeight > empty + 30 }
    }

    // MARK: What it may do

    /// How tall an inbox's row is with `level` in it.
    private func row(closed: Bool, _ level: AgentLevel?) -> CGFloat {
        var inbox = SampleData.bundled.inboxes[0]
        inbox.agentAccess = !closed
        let row = InboxLevel(inbox: inbox, level: level) { _ in }.frame(width: 390)
        return NSHostingView(rootView: row).fittingSize.height
    }

    @Test func aClosedInboxSaysWhatAChoiceThereDoes() {
        #expect(Theme.registerFonts().isEmpty)
        #expect(row(closed: true, nil) > row(closed: false, nil) + 8)
        // Chosen, it is being opened.
        #expect(row(closed: true, .read) == row(closed: false, .read))
    }

    /// Above "Done", which is on screen however far down the person is.
    @Test func aChoiceTheServerRefusesSaysWhy() async throws {
        #expect(Theme.registerFonts().isEmpty)
        let server = AgentServer([claude])
        let store = try await server.store()
        let list = AgentList(store: store)
        await list.load()
        let window = ClickedWindow(
            AgentSheet(agent: claude, list: list) {}.environment(store)
                .environment(\.windowSize, CGSize(width: 1512, height: 982)), width: 440, height: 640)
        defer { window.close() }
        func room() -> CGFloat? { window.views(NSScrollView.self).first?.frame.height }
        try await waitUntil("it is open") { (room() ?? 0) > 300 }
        let before = try #require(room())
        server.refuse("Not now.")
        await list.give(.act, to: claude, in: "inb_harbor")
        #expect(list.refusals["dev_claude"] == "Not now.")
        try await waitUntil("it says why") { (room() ?? before) < before - 10 }
        server.refuse(nil)
        await list.give(.act, to: claude, in: "inb_harbor")
    }

    // MARK: Its log

    private func entries(_ numbers: ClosedRange<Int>) -> [AgentLogEntry] {
        numbers.map {
            AgentLogEntry(
                id: "log_\($0)", at: SampleData.bundled.now, kind: .searched, words: "invoice \($0)", count: 2)
        }
    }

    /// Presses down the window's left side until `done`, for a button that stands under rows of any height.
    private func press(_ window: ClickedWindow, until done: () -> Bool) async throws {
        for y in stride(from: CGFloat(20), to: 690, by: 9) where !done() {
            try window.click(60, y)
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func itsLogComesAPageAtATime() async throws {
        let server = AgentServer([claude], log: [entries(1...3), entries(4...5)])
        let window = try await open(try await server.store()) { AgentLogSection(agent: claude) }
        defer { window.close() }
        let (first, next) = (
            "GET /v1/devices/dev_claude/log?limit=50", "GET /v1/devices/dev_claude/log?cursor=1&limit=50"
        )
        try await waitUntil("the newest are asked for") { server.asked(first) == 1 }
        try await Task.sleep(for: .milliseconds(400))
        let before = window.scrolledHeight
        try await press(window) { server.asked(next) == 1 }
        #expect(server.asked(next) == 1)
        try await waitUntil("the older ones are there") { window.scrolledHeight > before + 30 }
        #expect(server.asked(first) == 1)
        // That was all of it, so nothing is left to press.
        try await press(window) { false }
        #expect(server.asked(first) == 1 && server.asked(next) == 1)
    }

    @Test func aLogThatDidntComeCanBeAskedForAgain() async throws {
        let server = AgentServer([claude], log: [entries(1...3)])
        server.refuse("Not now.")
        let window = try await open(try await server.store()) { AgentLogSection(agent: claude) }
        defer { window.close() }
        let route = "GET /v1/devices/dev_claude/log?limit=50"
        try await waitUntil("it is asked for") { server.asked(route) == 1 }
        try await Task.sleep(for: .milliseconds(400))
        let refused = window.scrolledHeight
        // Why, beside the button: more than the one row there is while it comes.
        let coming = try await open(try await heldStore()) { AgentLogSection(agent: claude) }
        defer { coming.close() }
        #expect(refused > coming.scrolledHeight + 20)
        server.refuse(nil)
        try await press(window) { server.asked(route) == 2 }
        try await waitUntil("it is there") { window.scrolledHeight > refused + 30 }
        #expect(server.asked(route) == 2)
    }

    @Test func anAgentThatDidNothingYetIsSaidToo() async throws {
        let window = try await open(try await AgentServer([claude]).store()) { AgentLogSection(agent: claude) }
        defer { window.close() }
        let bare = try await open(try await heldStore()) {
            SettingsView.group(AgentWords.did, footer: [AgentWords.kept]) { EmptyView() }
        }
        defer { bare.close() }
        try await waitUntil("it says so") { window.scrolledHeight > bare.scrolledHeight + 20 }
    }

    // MARK: Connecting one

    /// With an address on the internet it says where in Claude and ChatGPT to give it; without one, that they need it.
    @Test func connectingSaysWhatTheServersAddressAllows() async throws {
        #expect(Theme.registerFonts().isEmpty)
        func height(_ connect: String?) -> CGFloat {
            NSHostingView(rootView: ConnectAssistantSheet(info: AgentsInfo(connect: connect)) {}).fittingSize.height
        }
        let open = height("https://mail.example/mcp")
        let (here, nowhere) = (height("http://127.0.0.1:8484/mcp"), height(nil))
        #expect(open > here + 100 && here > nowhere + 50)
        #expect(
            ConnectAssistantSheet.command("https://mail.example/mcp")
                == "claude mcp add --transport http usual-mail https://mail.example/mcp")
        #expect([ConnectAssistantSheet.connectors, ConnectAssistantSheet.plugins].allSatisfy { $0.scheme == "https" })
    }
}

/// Whether the app is in front, as a test has it.
@MainActor
@Observable
private final class Front {
    var isIn = true
}

private struct InFront: View {
    let front: Front

    var body: some View { AgentsSection().environment(\.appearsActive, front.isIn) }
}
