import Foundation
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// What Settings says of an agent beside core's own words (`AgentShownWords.swift`).
struct AgentWordsTests {
    private let inboxes = SampleData.bundled.inboxes
    private let now = Date(timeIntervalSince1970: 1_794_821_400)  // Monday 2026-11-16T09:30:00Z
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private func time(_ text: String) throws -> Date { try Date(text, strategy: .iso8601) }

    private func agent(app: String? = nil, since: String, seen: String?) throws -> Device {
        Device(
            id: "dev_1", name: "Claude", kind: .agent, app: app, createdAt: try time(since),
            lastSeenAt: try seen.map(time))
    }

    @Test func whatItMayDoReadsByLevelLeastFirst() {
        func words(_ levels: [String: AgentLevel]) -> String { AgentWords.summary(levels, in: inboxes) }
        #expect(
            words(["inb_harbor": .draft, "inb_northwind": .read])
                == "Read: Northwind Studio · Read and draft: Harbor & Pine")
        #expect(
            words(["inb_personal": .act, "inb_northwind": .act]) == "Read, draft and act: Northwind Studio, Personal")
        #expect(
            words(["inb_northwind": .read, "inb_harbor": .read, "inb_personal": .read]) == "Read: every inbox")
        #expect(
            words(["inb_northwind": .unknown("send"), "inb_harbor": .read, "inb_personal": .read])
                == "Read: Harbor & Pine, Personal · Send: Northwind Studio")
        // One that the app doesn't know of isn't an inbox of the person's any more.
        #expect(words([:]) == "It sees no inbox." && words(["inb_gone": .act]) == "It sees no inbox.")
    }

    @Test func manyInboxesAreCounted() throws {
        let many = (1...7).map { number in
            var inbox = inboxes[0]
            (inbox.id, inbox.name) = ("inb_\(number)", "Shop \(number)")
            return inbox
        }
        func words(_ count: Int) -> String {
            AgentWords.summary(
                Dictionary(uniqueKeysWithValues: many.prefix(count).map { ($0.id, AgentLevel.read) }), in: many)
        }
        #expect(words(4) == "Read: Shop 1, Shop 2, Shop 3, Shop 4")
        #expect(words(6) == "Read: Shop 1, Shop 2, Shop 3 and 3 more")
        #expect(words(7) == "Read: every inbox")
        // The only one there is goes by its name.
        #expect(AgentWords.summary(["inb_1": .draft], in: [many[0]]) == "Read and draft: Shop 1")
    }

    @Test func howItCameAndWhenItWasLastSeen() throws {
        let claude = try agent(
            app: "https://claude.ai/oauth/client.json", since: "2026-11-14T16:20:00Z", seen: "2026-11-16T08:47:30Z")
        #expect(
            AgentWords.facts(claude, now: now, calendar: utc)
                == "Signed in from claude.ai · connected 14 Nov · last seen 42m ago")
        let paired = try agent(since: "2025-12-02T10:00:00Z", seen: "2026-11-15T21:00:00Z")
        #expect(AgentWords.facts(paired, now: now, calendar: utc) == "Paired 2 Dec 2025 · last seen yesterday")
        let new = try agent(since: "2026-11-16T09:29:30Z", seen: nil)
        #expect(AgentWords.facts(new, now: now, calendar: utc) == "Paired today · not seen yet")
        let here = try agent(since: "2026-11-15T09:29:30Z", seen: "2026-11-16T09:29:50Z")
        #expect(AgentWords.facts(here, now: now, calendar: utc) == "Paired yesterday · last seen just now")
    }

    @Test func whereItDidSomethingAndWhen() throws {
        func words(_ inbox: String?, _ at: String, twelveHour: Bool = false) throws -> String {
            AgentWords.place(
                AgentLogEntry(id: "log_1", at: try time(at), kind: .opened, inboxId: inbox), in: inboxes, now: now,
                timeZone: .gmt, twelveHour: twelveHour)
        }
        #expect(try words("inb_harbor", "2026-11-16T08:47:00Z") == "Harbor & Pine · today at 08:47")
        #expect(
            try words("inb_harbor", "2026-11-15T21:05:00Z", twelveHour: true) == "Harbor & Pine · yesterday at 9:05 pm")
        #expect(try words(nil, "2026-11-02T08:47:00Z") == "Across its inboxes · 2 Nov at 08:47")
        // An inbox that was removed since.
        #expect(try words("inb_gone", "2025-11-02T08:47:00Z") == "2 Nov 2025 at 08:47")
    }

    @Test func removingItSaysHowToHaveItBack() throws {
        let claude = AgentWords.remove(
            try agent(app: "https://claude.ai/oauth/client.json", since: "2026-11-14T16:20:00Z", seen: nil))
        #expect(claude.title == "Remove Claude?" && claude.button == "Remove")
        #expect(claude.words.hasSuffix("connect it again from the assistant."))
        let paired = AgentWords.remove(try agent(since: "2026-11-14T16:20:00Z", seen: nil))
        #expect(paired.words == "It is locked out at once. To use it again, pair it with a new code.")
    }

    @Test @MainActor func aLevelOfANewerServersCanBeKept() {
        #expect(InboxLevel.options(with: nil) == [.read, .draft, .act])
        #expect(InboxLevel.options(with: .draft) == [.read, .draft, .act])
        #expect(InboxLevel.options(with: .unknown("send")) == [.read, .draft, .act, .unknown("send")])
    }
}
