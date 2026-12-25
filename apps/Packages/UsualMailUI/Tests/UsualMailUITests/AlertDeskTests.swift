import AppKit
import Foundation
import Synchronization
import Testing

@testable import UsualMailKit
@testable import UsualMailUI

/// Alerts on this device: showing the server's on the Mac, asking the person once, what pressing one does, and taking
/// away those with nothing left to tell.
@MainActor
struct AlertDeskTests {
    private let centre = Centre()
    private let server = Server()
    private let session: AppSession
    private let store: MailStore
    private let defaults = UserDefaults(suiteName: "AlertDeskTests.\(UUID())")!

    init() throws {
        let credentials = MemoryCredentialStore()
        try credentials.save(
            Credentials(
                server: ServerAddress(parsing: "mail.example.com"), token: "token", deviceId: "dev_1",
                deviceName: "Mac"))
        session = AppSession(
            credentials: credentials, transport: server, databaseDirectory: nil, deviceName: "Mac", listens: false,
            clock: { SampleData.bundled.now })
        session.restore()
        store = try #require(session.store)
    }

    private func desk(phone: PhoneAlerts? = nil, inFront: @escaping @MainActor () -> Bool = { false }) -> AlertDesk {
        let desk = AlertDesk(centre: centre, phone: phone, defaults: defaults, inFront: inFront)
        desk.start(session)
        desk.take(store)
        return desk
    }

    private func alert(_ kind: AlertKind = .person, id: String = "alr_1", thread: String? = "thr_x") -> MailAlert {
        MailAlert(
            id: id, kind: kind, inboxId: "inb_1", threadId: thread, title: "Maya Kim", body: "The homepage",
            at: SampleData.bundled.now)
    }

    // MARK: Showing them on the Mac

    @Test func whatTheServerRaisesShowsWithOneSound() {
        let desk = desk()
        store.onAlerts?([alert(id: "alr_1"), alert(id: "alr_2", thread: "thr_y")])
        #expect(centre.told.map(\.alert.id) == ["alr_1", "alr_2"] && centre.told.map(\.sound) == [false, true])
        #expect(desk.isOn)
    }

    @Test func nothingShowsWithTheMailInFrontOrTheSwitchOff() async {
        centre.mailInFront = true
        let desk = desk(inFront: { [centre] in centre.mailInFront })
        desk.show([alert()])
        #expect(centre.told.isEmpty)
        centre.mailInFront = false
        await desk.setOn(false)
        desk.show([alert()])
        #expect(centre.told.isEmpty && centre.clearings == 1)
        // The switch is kept for the next launch.
        #expect(!AlertDesk(centre: centre, phone: nil, defaults: defaults).isOn)
        await desk.setOn(true)
        desk.show([alert()])
        #expect(centre.told.count == 1)
    }

    @Test func anotherStoreThanThePairedOneIsNotTaken() async throws {
        let desk = AlertDesk(centre: centre, phone: nil, defaults: defaults, inFront: { false })
        desk.start(session)
        let sample = try await MailStore.sample(.bundled)
        desk.take(sample)
        await desk.settle(with: sample)
        #expect(sample.onAlerts == nil && centre.asked == 0 && desk.permission == .unknown)
    }

    // MARK: Asking

    @Test func thePersonIsAskedOnceAndNeverWithTheSwitchOff() async {
        let desk = desk()
        await desk.setOn(false)
        #expect(centre.asked == 0 && desk.permission == .notAsked)
        centre.answer = .refused
        await desk.setOn(true)
        #expect(centre.asked == 1 && desk.permission == .refused)
        await desk.settle(with: store)
        #expect(centre.asked == 1)
        // Allowed since, in the system's settings.
        centre.state = .allowed
        await desk.settle(with: store)
        #expect(centre.asked == 1 && desk.permission == .allowed)
    }

    /// Opened by the Mac at login, the app has no window: what was allowed before counts, and nothing is asked.
    @Test func withoutAWindowNobodyIsAsked() async throws {
        let desk = desk()
        desk.launched()
        try await waitUntil("it knows how it stands") { desk.permission == .notAsked }
        #expect(centre.asked == 0)
        centre.state = .allowed
        desk.launched()
        try await waitUntil("it is allowed") { desk.permission == .allowed }
        #expect(centre.asked == 0 && desk.staysAwake)
        await desk.setOn(false)
        #expect(!desk.staysAwake)
    }

    @Test func comingBackWhileTheQuestionShowsAsksNoSecondTime() async throws {
        let desk = desk()
        let gate = centre.holdTheAnswer()
        let first = Task { await desk.settle(with: store) }
        try await waitUntil("the question shows") { centre.asked == 1 }
        let second = Task { await desk.settle(with: store) }
        try await pause(.milliseconds(50))
        #expect(centre.asked == 1)
        gate.finish()
        _ = await (first.value, second.value)
        #expect(centre.asked == 1 && desk.permission == .allowed)
    }

    @Test func aTimeOfDayStaysInItsDay() {
        func minutes(_ seconds: TimeInterval) -> Int {
            AlertsSheet.minutes(at: Date(timeIntervalSinceReferenceDate: seconds))
        }
        #expect(minutes(0) == 0 && minutes(9 * 3_600 + 90) == 541)
        // Stepped down from midnight, and up past it.
        #expect(minutes(-60) == 1_439 && minutes(-3_600) == 1_380 && minutes(-1) == 1_439)
        #expect(minutes(24 * 3_600) == 0 && minutes(25 * 3_600) == 60)
    }

    // MARK: Pressing them

    @Test func pressingOneOpensItsMail() async throws {
        let desk = desk()
        var shown = 0
        desk.showWindow = { shown += 1 }
        await desk.pressed(AlertSubject(alert()), nil)
        let opening = try #require(desk.opening)
        #expect(shown == 1)
        var nav = Navigation(place: .settings)
        #expect(opening.open(in: &nav) == nil)
        #expect(nav.place == .tab(.home) && nav.reading == "thr_x")
        // Over whatever list shows.
        nav.press(.pinned)
        _ = opening.open(in: &nav)
        #expect(nav.place == .pinned && nav.reading == "thr_x")
    }

    @Test func replyOpensTheAnswerBesideTheMail() async throws {
        let desk = desk()
        await desk.pressed(AlertSubject(alert()), .reply)
        var nav = Navigation()
        #expect(try #require(desk.opening).open(in: &nav) == .reply(threadId: "thr_x"))
        #expect(nav.reading == "thr_x")
    }

    @Test func aNewSendersOpensInScreeningOfEveryInbox() {
        var nav = Navigation(profile: "inb_2")
        #expect(AlertOpening(subject: AlertSubject(alert(.newSender))).open(in: &nav) == nil)
        #expect(nav.place == .screening && nav.reading == "thr_x" && nav.profile == nil)
        nav.back()
        #expect(nav.place == .screening && nav.reading == nil)
    }

    @Test func aFailedSendOpensItsDraft() {
        var failed = alert(.sendFailed, thread: nil)
        failed.draftId = "drf_1"
        var nav = Navigation(place: .pinned)
        #expect(AlertOpening(subject: AlertSubject(failed)).open(in: &nav) == .draft("drf_1"))
        #expect(nav == Navigation(place: .pinned))
        // The test alert opens the app and nothing more.
        #expect(AlertOpening(subject: AlertSubject(alert(thread: nil))).open(in: &nav) == nil)
        #expect(nav == Navigation(place: .pinned))
    }

    @Test func doneIsSaidToTheServerWithoutOpeningAnything() async throws {
        let desk = desk()
        await desk.pressed(AlertSubject(alert()), .done)
        #expect(desk.opening == nil)
        let body = try #require(server.bodies("POST /v1/actions").first)
        #expect(body.contains("thr_x") && body.contains("done"))
    }

    // MARK: Taking them away

    @Test func anAlertGoesOnceItsMailIsRead() async throws {
        let desk = desk()
        let subject = AlertSubject(alert())
        centre.listed = [
            ShownAlert(id: subject.notificationID, subject: subject, at: SampleData.bundled.now),
            ShownAlert(
                id: "thread.thr_y", subject: AlertSubject(alert(id: "alr_2", thread: "thr_y")),
                at: SampleData.bundled.now),
        ]
        var thread = MailThread(
            id: "thr_x", inboxId: "inb_1", subject: "The homepage", lastMessageAt: SampleData.bundled.now, unread: true,
            version: 1)
        await store.receive(.threadChanged(thread))
        await desk.tidy()
        #expect(centre.removed.isEmpty)
        // Read, here or elsewhere: the lists change, and it goes by itself.
        thread.unread = false
        thread.version = 2
        await store.receive(.threadChanged(thread))
        try await waitUntil("its alert is taken away") { centre.removed == ["thread.thr_x"] }
    }

    @Test func signedOutNothingOfItsMailStays() async {
        let desk = desk()
        await desk.pressed(AlertSubject(alert()), nil)
        session.signOut()
        #expect(centre.clearings == 1 && desk.opening == nil)
        await desk.settle(with: store)
        #expect(centre.asked == 0)
    }
}

/// How an iPhone is made reachable, without Apple.
@MainActor
struct PhoneAlertsTests {
    private final class Apple: ApplePush {
        var calls: [String] = []
        func register() { calls.append("register") }
        func unregister() { calls.append("unregister") }
    }

    private let apple = Apple()
    private let keep = Keep()
    private let server = Server()
    private let relay = Server()

    private var client: APIClient {
        get throws {
            APIClient(server: try ServerAddress(parsing: "mail.example.com"), token: "token", transport: server)
        }
    }

    private func phone() -> PhoneAlerts {
        PhoneAlerts(
            push: PhonePush(relayHost: "push.example", keep: keep, transport: relay), keep: keep,
            environment: .development, apple: apple)
    }

    @Test func applesTokenGoesToTheRelayAndItsTicketToTheServer() async throws {
        let phone = phone()
        // One that comes unasked, before the app has a server.
        await phone.got(Data([1]))
        #expect(relay.requests.isEmpty)
        phone.reach(try client)
        #expect(apple.calls == ["register"])
        await phone.got(Data([1, 2]))
        #expect(relay.bodies("POST /v1/tickets").first?.contains("0102") == true)
        #expect(server.bodies("PUT /v1/devices/me/push").first?.contains("ticket-1") == true)
        #expect(phone.problem == nil)
    }

    @Test func whyAlertsDoNotComeIsSaid() async throws {
        let phone = phone()
        relay.answer("POST /v1/tickets", 503, "{}")
        phone.reach(try client)
        await phone.got(Data([1]))
        #expect(phone.problem == "The alert relay answered 503, not a ticket for this iPhone.")
        phone.failed(URLError(.notConnectedToInternet))
        #expect(phone.problem?.hasPrefix("Apple gave this iPhone no address for alerts.") == true)
        // Reached the next time, nothing more is said.
        relay.answer("POST /v1/tickets", 200, #"{"ticket":"ticket-1"}"#)
        await phone.got(Data([1]))
        #expect(phone.problem == nil)
    }

    @Test func turnedOffTheServerIsToldUntilItHeard() async throws {
        let phone = phone()
        await phone.leave(try client)
        #expect(server.requests.isEmpty && apple.calls.isEmpty)
        phone.reach(try client)
        await phone.got(Data([1]))
        server.answer("DELETE /v1/devices/me/push", 500, "{}")
        await phone.leave(try client)
        #expect(try keep.load() != nil)
        server.answer("DELETE /v1/devices/me/push", 204, "")
        await phone.leave(try client)
        #expect(try keep.load() == nil && server.bodies("DELETE /v1/devices/me/push").count == 2)
        #expect(apple.calls == ["register", "unregister", "unregister"])
    }

    /// Turned off, or signed out, before the server had heard where to reach this iPhone: it would alert for good.
    @Test(arguments: [false, true]) func turnedOffWhileItRegistersItIsTakenBack(signsOut: Bool) async throws {
        let phone = phone()
        let gate = relay.hold()
        phone.reach(try client)
        let registering = Task { await phone.got(Data([1])) }
        try await waitUntil("the relay is asked") { relay.requests.count == 1 }
        if signsOut {
            // The server doesn't know this device any more.
            server.answer("DELETE /v1/devices/me/push", 401, "{}")
            phone.forget()
        } else {
            server.answer("DELETE /v1/devices/me/push", 204, "")
            await phone.leave(try client)
        }
        #expect(apple.calls == ["register", "unregister"])
        gate.finish()
        await registering.value
        #expect(server.requests.last == "DELETE /v1/devices/me/push")
        #expect(try keep.load() == nil && phone.problem == nil)
    }

    @Test func turnedOnAgainMeanwhileItStays() async throws {
        let phone = phone()
        let gate = relay.hold()
        phone.reach(try client)
        let registering = Task { await phone.got(Data([1])) }
        try await waitUntil("the relay is asked") { relay.requests.count == 1 }
        await phone.leave(try client)
        phone.reach(try client)
        gate.finish()
        await registering.value
        #expect(!server.requests.contains("DELETE /v1/devices/me/push"))
        #expect(try keep.load() != nil && apple.calls == ["register", "unregister", "register"])
    }

    @Test func aTestAlertSaysHowItWent() async throws {
        let phone = phone()
        phone.reach(try client)
        server.answer("POST /v1/devices/me/push/test", 200, #"{"result":"gone","detail":"Apple no longer knows it."}"#)
        await phone.test()
        #expect(phone.tested == PushTest(result: .gone, detail: "Apple no longer knows it.") && !phone.isTesting)
        phone.forget()
        #expect(phone.tested == nil && apple.calls.last == "unregister")
    }

    @Test func aBuildFromXcodeIsReachedByApplesDevelopmentService() {
        func profile(_ environment: String) -> Data {
            Data([0x30, 0x82, 0xff])
                + Data("<key>aps-environment</key>\n\t\t<string>\(environment)</string>".utf8) + Data([0xfe])
        }
        #expect(PushEnvironment(profile: profile("development")) == .development)
        #expect(PushEnvironment(profile: profile("production")) == .production)
        #expect(PushEnvironment(profile: Data()) == .production)
    }
}

/// The system's notification centre, as the desk sees it.
@MainActor
private final class Centre: AlertCentre {
    /// What the desk is told of the mail window, no part of the system's centre.
    var mailInFront = false
    var state = AlertPermission.notAsked
    /// What the person answers.
    var answer = AlertPermission.allowed
    var asked = 0
    var told: [(alert: MailAlert, sound: Bool)] = []
    var listed: [ShownAlert] = []
    var removed: [String] = []
    var clearings = 0
    private var held: AsyncStream<Never>?

    /// The person takes their time, until it is finished.
    func holdTheAnswer() -> AsyncStream<Never>.Continuation {
        let (stream, end) = AsyncStream<Never>.makeStream()
        held = stream
        return end
    }

    func report(to desk: AlertDesk) {}
    func permission() async -> AlertPermission { state }

    func ask() async -> AlertPermission {
        asked += 1
        if let held { for await _ in held {} }
        state = answer
        return state
    }

    func show(_ alert: MailAlert, sound: Bool) { told.append((alert, sound)) }
    func shown() async -> [ShownAlert] { listed }

    func remove(_ ids: [String]) {
        removed += ids
        listed.removeAll { ids.contains($0.id) }
    }

    func removeAll() {
        clearings += 1
        listed = []
    }
}

private final class Keep: PhoneReachStore {
    private let kept = Mutex<PhoneReach?>(nil)
    func load() throws -> PhoneReach? { kept.withLock { $0 } }
    func save(_ reach: PhoneReach) throws { kept.withLock { $0 = reach } }
    func delete() throws { kept.withLock { $0 = nil } }
}

/// A server, or a relay, that answers as it is told and remembers what it was asked.
private final class Server: HTTPTransport {
    private struct State {
        var requests: [(route: String, body: String)] = []
        var answers: [String: (Int, String)] = [
            "POST /v1/tickets": (200, #"{"ticket":"ticket-1"}"#),
            "PUT /v1/devices/me/push": (200, #"{"kept":false}"#),
        ]
    }

    private let state = Mutex(State())
    private let held = Mutex<AsyncStream<Never>?>(nil)

    var requests: [String] { state.withLock { $0.requests.map(\.route) } }

    /// Its answers wait until it is finished.
    func hold() -> AsyncStream<Never>.Continuation {
        let (stream, end) = AsyncStream<Never>.makeStream()
        held.withLock { $0 = stream }
        return end
    }

    func bodies(_ route: String) -> [String] {
        state.withLock { $0.requests.filter { $0.route == route }.map(\.body) }
    }

    func answer(_ route: String, _ status: Int, _ body: String) {
        state.withLock { $0.answers[route] = (status, body) }
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let route = "\(request.httpMethod ?? "GET") \(request.url!.path())"
        let (status, body) = state.withLock { state in
            state.requests.append((route, String(decoding: request.httpBody ?? Data(), as: UTF8.self)))
            return state.answers[route] ?? (503, "{}")
        }
        if let held = held.withLock({ $0 }) { for await _ in held {} }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!
        return (Data(body.utf8), response)
    }

    func stream(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
        throw URLError(.unsupportedURL)
    }
}
