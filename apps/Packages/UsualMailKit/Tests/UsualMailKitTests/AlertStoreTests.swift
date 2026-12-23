import Foundation
import Testing

@testable import UsualMailKit

/// The store's alerts (docs/contract-alerts.md): each handed over once, those raised while the event stream was down after
/// it is back, those with nothing left to tell, the senders chosen on their own, and the settings form.
@MainActor
struct AlertStoreTests {
    private let person = AlertModelTests.person
    private let code = AlertModelTests.code

    /// A store that keeps what it is given to show.
    private func telling(_ server: SampleServer) async throws -> (store: MailStore, shown: Shown) {
        let now = SampleData.bundled.now
        let events = EventStream(client: server.client(), sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        let store = MailStore(client: server.client(), local: try LocalStore(), events: events, clock: { now })
        let shown = Shown()
        store.onAlerts = { shown.alerts.append($0) }
        return (store, shown)
    }

    @MainActor
    private final class Shown {
        var alerts: [[MailAlert]] = []
        var ids: [[String]] { alerts.map { $0.map(\.id) } }
    }

    @Test func oneRaisedBeforeTheAppOpenedIsOnlyNotedAndThoseMissedComeTogether() async throws {
        let server = SampleServer()
        _ = server.raise(person)
        let first = StreamFeed()
        server.script(first)
        let (store, shown) = try await telling(server)
        store.keepFollowing()
        defer { store.stopFollowing() }
        try await waitUntil("the first list has come") { store.alertsAsked }
        #expect(shown.alerts.isEmpty)

        // Raised while connected: at once, and not again by the list or a second event.
        await store.receive(server.raise(code))
        await store.receive(.alertRaised(code))
        #expect(shown.ids == [["alr_2"]])

        first.drop()
        try await waitUntil("the stream dropped") { store.mayBeBehind }
        var third = person
        third.id = "alr_3"
        var fourth = code
        fourth.id = "alr_4"
        _ = server.raise(third)
        _ = server.raise(fourth)
        server.script(StreamFeed())
        store.reconnect()
        try await waitUntil("those missed are shown") { shown.alerts.count == 2 }
        #expect(shown.ids == [["alr_2"], ["alr_3", "alr_4"]])
    }

    @Test func aServerWithoutAlertsIsAskedForNone() async throws {
        let server = SampleServer()
        server.state.withLock { state in
            state.alerts.raises = false
            for index in state.data.inboxes.indices { state.data.inboxes[index].alerts = nil }
        }
        server.script(StreamFeed())
        let (store, _) = try await telling(server)
        store.keepFollowing()
        defer { store.stopFollowing() }
        try await waitUntil("level once connected") { store.serverInfo != nil && !store.mayBeBehind }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!store.raisesAlerts && store.alertSenders == nil)
        #expect(!server.requests.contains { $0.url!.path.hasPrefix("/v1/alerts") })
    }

    @Test func followingOutlivesTheWindowThatAskedForItAndStartsOnce() async throws {
        let server = SampleServer()
        server.script(StreamFeed(), StreamFeed())
        let (store, _) = try await telling(server)
        store.keepFollowing()
        // The window opened again asks again.
        store.keepFollowing()
        try await waitUntil("connected") { store.connection == .live && store.alertsAsked }
        store.keepFollowing()
        try await Task.sleep(for: .milliseconds(50))
        #expect(server.streamTries == 1)
        store.stopFollowing()
    }

    @Test func anAlertIsSettledOnceItsMailWasDealtWith() async throws {
        let server = SampleServer()
        let store = try await makeStore(server)
        await store.refresh()
        let now = SampleData.bundled.now
        func shown(_ kind: AlertKind, _ thread: String, at: Date) -> ShownAlert {
            let alert = MailAlert(
                id: "alr_\(kind.rawValue)", kind: kind, inboxId: "inb_northwind", threadId: thread, title: "", body: "",
                at: at)
            return ShownAlert(id: "x", subject: AlertSubject(alert), at: at)
        }
        func settled(_ kinds: [AlertKind], _ change: (inout MailThread) -> Void) async -> [AlertKind] {
            await store.receive(.threadChanged(server.change("thr_1", change)))
            return await store.settled(kinds.map { shown($0, "thr_1", at: now) }).map(\.subject.kind)
        }
        let kinds: [AlertKind] = [.person, .code, .sender, .newSender, .comeBack]
        #expect(
            await settled(kinds) {
                $0.unread = true; $0.done = false; $0.trashed = false
            } == [])
        // Read long before it came back; the others are read now.
        #expect(await settled(kinds) { $0.unread = false } == [.person, .code, .sender, .newSender])
        // A rule may have filed a code or a chosen sender's mail away before its alert.
        #expect(
            await settled(kinds) {
                $0.unread = true; $0.done = true
            } == [.person, .newSender, .comeBack])
        #expect(await settled(kinds) { $0.trashed = true } == kinds)

        // Mail this device doesn't have: only a refresh begun after the alert says that it is gone.
        #expect(await store.settled([shown(.person, "thr_new", at: now)]).isEmpty)
        #expect(await store.settled([shown(.person, "thr_new", at: now - 1)]).count == 1)
    }

    @Test func aFailedSendsAlertGoesOnceItIsSentOrDeleted() async throws {
        let server = SampleServer()
        let store = try await makeStore(server)
        await store.refresh()
        var draft = try #require(server.data.drafts.first { $0.state == .draft })
        draft.state = .failed
        draft.version += 1
        await store.receive(.draftChanged(draft))
        let alert = MailAlert(
            id: "alr_5", kind: .sendFailed, inboxId: draft.inboxId, draftId: draft.id, title: "Not sent", body: "",
            at: SampleData.bundled.now)
        let shown = ShownAlert(id: "x", subject: AlertSubject(alert), at: SampleData.bundled.now - 1)
        #expect(await store.settled([shown]).isEmpty)
        draft.state = .queued
        draft.version += 1
        await store.receive(.draftChanged(draft))
        #expect(await store.settled([shown]) == [shown])
        await store.receive(.draftRemoved(draftId: draft.id, inboxId: draft.inboxId))
        #expect(await store.settled([shown]) == [shown])
    }

    // MARK: Chosen senders

    @Test func aSendersChoiceShowsAtOnceAndARefusalTakesItBack() async throws {
        let server = SampleServer()
        let store = try await makeStore(server)
        await store.refresh()
        #expect(store.alerts(from: "accounts@kestrel.example", in: "inb_harbor") == nil)
        await store.loadAlertSenders()
        #expect(store.alertSenders == SampleData.bundled.alertSenders)
        #expect(store.alerts(from: "Accounts@Kestrel.example", in: "inb_harbor") == .always)
        #expect(store.alerts(from: "accounts@kestrel.example", in: "inb_northwind") == nil)

        let sender = Address(name: "Kestrel Roasters", email: "Accounts@Kestrel.example")
        let gate = server.hold("PUT /v1/alerts/senders")
        async let changed = store.setAlerts(.never, from: sender, in: "inb_harbor")
        try await waitUntil("it shows at once") {
            store.alerts(from: sender.email, in: "inb_harbor") == .never
        }
        await gate.open()
        #expect(await changed == nil)
        // The server's copy, with the name it knows them by.
        #expect(store.alertSenders?.first { $0.inboxId == "inb_harbor" }?.name == "Their name")

        server.failOnce(
            "PUT /v1/alerts/senders", with: .error("invalid", "At most 500 senders in one inbox", status: 400))
        #expect(await store.setAlerts(nil, from: sender, in: "inb_harbor") == "At most 500 senders in one inbox")
        #expect(store.alerts(from: sender.email, in: "inb_harbor") == .never)
        #expect(await store.setAlerts(nil, from: sender, in: "inb_harbor") == nil)
        #expect(store.alertSenders?.map(\.inboxId) == ["inb_northwind"])
    }

    @Test func aChangeElsewhereReachesTheList() async throws {
        let server = SampleServer()
        let store = try await makeStore(server)
        await store.refresh()
        let chosen = AlertSender(inboxId: "inb_personal", address: "ada@quillpad.example", alerts: .always)
        let change = MailEvent.alertSenderChanged(
            AlertSenderChange(inboxId: chosen.inboxId, address: chosen.address, sender: chosen))
        // Before the list is loaded there is nothing to keep it in; while it loads, the list is asked for again.
        await store.receive(change)
        #expect(store.alertSenders == nil)
        let gate = server.holdAnswer("GET /v1/alerts/senders")
        async let loaded: Void = store.loadAlertSenders()
        try await waitUntil("the first answer is on its way") { server.answers("GET /v1/alerts/senders") == 1 }
        await store.receive(change)
        server.state.withLock { $0.data.alertSenders.append(chosen) }
        await gate.open()
        await loaded
        #expect(server.answers("GET /v1/alerts/senders") == 2 && store.alertSenders?.last == chosen)
        await store.receive(
            .alertSenderChanged(AlertSenderChange(inboxId: chosen.inboxId, address: "Ada@Quillpad.example")))
        #expect(store.alertSenders == SampleData.bundled.alertSenders)
    }

    // MARK: An inbox's choice

    @Test func theFormSendsOnlyWhatChanged() async throws {
        let server = SampleServer()
        let store = try await makeStore(server)
        await store.refresh()
        func form(_ id: String) throws -> AlertsForm {
            AlertsForm(inbox: try #require(store.lists.inbox(id: id)), timeZone: "Europe/Lisbon")
        }
        let harbor = try form("inb_harbor")
        #expect(harbor.people && harbor.codes && !harbor.newSenders && !harbor.setsHours && harbor.hoursMatter)
        let asked = server.requests.count
        #expect(await harbor.save(in: store))
        #expect(server.requests.count == asked)

        // Set times start as a working week, here.
        harbor.setsHours = true
        harbor.from = 9 * 60 + 5
        harbor.toggle(day: 5)
        harbor.toggle(day: 6)
        #expect(await harbor.save(in: store))
        #expect(
            server.requests.last?.jsonBody
                == json(
                    #"""
                    {"alerts":{"hours":{"days":[1,2,3,4,6],"from":"09:05","to":"18:00","timeZone":"Europe/Lisbon"}}}
                    """#))
        #expect(store.lists.inbox(id: "inb_harbor")?.alerts?.hours?.days == [1, 2, 3, 4, 6])

        // Saved times keep the zone they were chosen in.
        let northwind = try form("inb_northwind")
        #expect(northwind.setsHours && northwind.from == 480 && northwind.to == 1080)
        #expect(northwind.timeZone == "Europe/Berlin" && northwind.newSenders)
        northwind.setsHours = false
        northwind.people = false
        #expect(await northwind.save(in: store))
        #expect(server.requests.last?.jsonBody == json(#"{"alerts":{"people":false,"hours":null}}"#))
    }

    @Test func theFormSaysWhatStopsIt() async throws {
        let server = SampleServer()
        let store = try await makeStore(server)
        await store.refresh()
        let form = AlertsForm(inbox: try #require(store.lists.inbox(id: "inb_harbor")))
        form.setsHours = true
        form.days = []
        let asked = server.requests.count
        #expect(await !form.save(in: store))
        #expect(form.refusal == "Choose at least one day." && server.requests.count == asked)
        form.days = [7]
        server.failOnce("PATCH /v1/inboxes/inb_harbor", with: .error("invalid", "Not that", status: 400))
        #expect(await !form.save(in: store))
        #expect(form.refusal == "Not that" && store.problem == nil)
        #expect(AlertsForm.minutes("24:00") == nil && AlertsForm.minutes("8") == nil)
        #expect(AlertsForm.minutes("00:00") == 0 && AlertsForm.time(23 * 60 + 59) == "23:59")
    }
}
