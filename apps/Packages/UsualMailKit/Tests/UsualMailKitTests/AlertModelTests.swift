import CryptoKit
import Foundation
import Testing
import UserNotifications

@testable import UsualMailKit

/// Alerts as the contract writes them (docs/contract-alerts.md): the inbox's choice, chosen senders, the events and the
/// routes; opening one the server sealed; and what a notification says and carries.
struct AlertModelTests {
    let sample = SampleData.bundled

    static let person = MailAlert(
        id: "alr_1", kind: .person, inboxId: "inb_northwind", threadId: "thr_1", messageId: "msg_1b",
        title: "Anna Berg · Northwind Studio", subtitle: "Contract renewal for 2027", body: "She asks for an answer.",
        at: time("2026-11-16T09:29:00Z"))
    static let code = MailAlert(
        id: "alr_2", kind: .code, inboxId: "inb_harbor", threadId: "thr_15", messageId: "msg_15",
        title: "Code: 482 913", subtitle: "quillpad.example", body: "Harbor & Pine", code: "482 913",
        at: time("2026-11-16T09:28:00Z"))

    @Test func theSamplesInboxesSayWhatTheyAlertFor() throws {
        #expect(
            sample.inboxes.map(\.alerts) == [
                InboxAlerts(
                    newSenders: true,
                    hours: AlertHours(days: [1, 2, 3, 4, 5], from: "08:00", to: "18:00", timeZone: "Europe/Berlin")),
                InboxAlerts(), InboxAlerts(),
            ])
        #expect(sample.alertSenders.map(\.address) == ["accounts@kestrel.example", "marek@northwind.example"])
        #expect(sample.alertSenders.map(\.alerts) == [.always, .never])
        // No hours are written as null, as the contract has them.
        #expect(
            try encodedJSON(InboxAlerts())
                == json(#"{"people":true,"codes":true,"newSenders":false,"hours":null}"#))
    }

    @Test func aPatchTellsNoHoursFromHoursLeftAlone() throws {
        #expect(try encodedJSON(InboxAlertsPatch(people: false)) == json(#"{"people":false}"#))
        let anyTime = InboxAlertsPatch(hours: .some(nil))
        #expect(try encodedJSON(anyTime) == json(#"{"hours":null}"#))
        let back = try MailJSON.decoder().decode(InboxAlertsPatch.self, from: MailJSON.encoder().encode(anyTime))
        #expect(back == anyTime && back != InboxAlertsPatch())
        #expect(try encodedJSON(InboxPatch(alerts: anyTime)) == json(#"{"alerts":{"hours":null}}"#))
    }

    @Test func theEventsDecodeAndEncodeAsCoreHasThem() throws {
        let raised = MailEvent.alertRaised(Self.code)
        #expect(raised.type == "alert.raised")
        #expect(
            try encodedJSON(raised)
                == json(
                    #"""
                    {"type":"alert.raised","alert":{"id":"alr_2","kind":"code","inboxId":"inb_harbor","threadId":"thr_15",
                     "messageId":"msg_15","title":"Code: 482 913","subtitle":"quillpad.example","body":"Harbor & Pine",
                     "code":"482 913","at":"2026-11-16T09:28:00Z"}}
                    """#))
        let chosen = MailEvent.alertSenderChanged(
            AlertSenderChange(
                inboxId: "inb_a", address: "x@shop.example",
                sender: AlertSender(inboxId: "inb_a", address: "x@shop.example", alerts: .never)))
        let follows = MailEvent.alertSenderChanged(AlertSenderChange(inboxId: "inb_a", address: "x@shop.example"))
        #expect(
            try encodedJSON(follows)
                == json(#"{"type":"alert.sender.changed","inboxId":"inb_a","address":"x@shop.example"}"#))
        for event in [raised, chosen, follows] {
            let back = try MailJSON.decoder().decode(MailEvent.self, from: MailJSON.encoder().encode(event))
            #expect(back == event)
        }
        // One a newer server raises for something else is an alert too.
        let newer = try MailJSON.decoder().decode(
            MailEvent.self,
            from: Data(
                #"{"type":"alert.raised","alert":{"id":"a","kind":"tide","inboxId":"i","title":"T","body":"B","at":"2026-11-16T09:28:00Z"}}"#
                    .utf8))
        guard case .alertRaised(let alert) = newer else {
            Issue.record("Not an alert: \(newer)")
            return
        }
        #expect(alert.kind.rawValue == "tide" && AlertCategory(alert.kind) == nil)
    }

    @Test func theRoutesAsCoreNamesThem() async throws {
        let server = SampleServer()
        let client = server.client()
        #expect(try await client.info().alerts == true)
        _ = server.raise(Self.person)
        #expect(try await client.alerts() == [Self.person])
        #expect(try await client.alertSenders() == sample.alertSenders)
        let chosen = try await client.setAlerts(.always, address: "x@shop.example", inboxId: "inb_harbor")
        #expect(chosen?.alerts == .always)
        #expect(
            server.requests.last?.jsonBody
                == json(#"{"inboxId":"inb_harbor","address":"x@shop.example","alerts":"always"}"#))
        #expect(try await client.setAlerts(nil, address: "x@shop.example", inboxId: "inb_harbor") == nil)
        #expect(
            server.requests.last?.jsonBody
                == json(#"{"inboxId":"inb_harbor","address":"x@shop.example","alerts":"default"}"#))
        let phone = PushRegistration(relay: "https://push.example", ticket: "t", key: "a2V5")
        #expect(try await client.registerPush(phone).kept == false)
        #expect(try await client.registerPush(phone).kept)
        #expect(try await client.testPush() == PushTest(result: .sent))
        try await client.removePush()
        await #expect(throws: APIError.self) { try await client.testPush() }
        #expect(
            server.requests.suffix(6).map { "\($0.httpMethod ?? "") \($0.pathAndQuery)" } == [
                "PUT /v1/alerts/senders", "PUT /v1/devices/me/push", "PUT /v1/devices/me/push",
                "POST /v1/devices/me/push/test", "DELETE /v1/devices/me/push", "POST /v1/devices/me/push/test",
            ])
    }

    /// Sealed by the server's own code (`server/src/alerts/seal.ts`) with the bytes 0 to 31 as its key.
    private static let sealed =
        "yMnKy8zNzs/Q0dLTaloIv6T22UEYTkCPPCrJf4npiIo+SctLicwZzfj4xYuj9GPCsCUIw1ydG8/RZWOPrZM3mvBlhXV6fA/xg2hlSK6N"
        + "+3UQbw7j4YQgG4b41J5gR68KVdMWfC2aitbZNEpuWgxPkWmkzBZmBEeQF35GUfi87Ez6a70UkuyQPqX0CSdaNbQFnu6GxivU4iDoUp1R"
        + "pMM1FXsQ0OPLyaXJot2uYlMSF3x5QADHO0Az+KqoWBw/kYKPxx/lR39IcAKUQHYley5d87t13ooVLIHf0hGhVVlOWmNAS7v1pA5nCat6"
        + "eFrVAHSIj//1gRyxVS/i8MtRj0pYOGTIoiJkDwtm5x5Un9ex"

    @Test func anAlertTheServerSealedOpensWithItsKeyAlone() throws {
        let key = Data(0..<32)
        let alert = try MailAlert(opening: Self.sealed, key: key)
        #expect(
            alert
                == MailAlert(
                    id: "alr_1", kind: .code, inboxId: "inb_harbor", threadId: "thr_15", messageId: "msg_15",
                    title: "Code: 482 913", subtitle: "Quillpad · quillpad.example", body: "Harbor & Pine — Größe ✓",
                    code: "482 913", at: time("2026-11-16T09:28:00Z")))
        #expect(throws: (any Error).self) { try MailAlert(opening: Self.sealed, key: Data(1..<33)) }
        var changed = try #require(Data(base64Encoded: Self.sealed))
        changed[40] ^= 1
        #expect(throws: (any Error).self) { try MailAlert(opening: changed.base64EncodedString(), key: key) }
        for nothing in ["", "not base64", "AAAA"] {
            #expect(throws: (any Error).self) { try MailAlert(opening: nothing, key: key) }
        }
    }

    @Test func aPushSaysItsAlertOnceThePhoneOpensIt() throws {
        let push = UNMutableNotificationContent()
        push.title = "New mail"
        push.userInfo = ["aps": ["mutable-content": 1], "sealed": Self.sealed]
        let opened = try #require(push.opened(with: Data(0..<32)))
        #expect(opened.title == "Code: 482 913" && opened.body == "Harbor & Pine — Größe ✓")
        #expect(opened.categoryIdentifier == "code" && opened.threadIdentifier == "inb_harbor")
        let subject = try #require(AlertSubject(userInfo: opened.userInfo))
        #expect(subject.threadID == "thr_15" && subject.code == "482 913")
        // Another phone's key, or a push with nothing sealed: the words it came with stay.
        #expect(push.opened(with: Data(1..<33)) == nil && push.title == "New mail")
        #expect(UNNotificationContent().opened(with: Data(0..<32)) == nil)
    }

    @Test func aNotificationSaysTheAlertAndFindsItsMailAgain() throws {
        let content = UNMutableNotificationContent()
        content.tell(Self.person)
        #expect(content.title == Self.person.title && content.subtitle == Self.person.subtitle)
        #expect(content.body == Self.person.body && content.threadIdentifier == "inb_northwind")
        #expect(content.categoryIdentifier == "person" && content.sound != nil)
        let subject = try #require(AlertSubject(userInfo: content.userInfo))
        #expect(subject == AlertSubject(Self.person) && subject.notificationID == "thread.thr_1")

        content.tell(Self.code)
        #expect(content.categoryIdentifier == "code" && AlertSubject(userInfo: content.userInfo)?.code == "482 913")
        // A sign-in link has nothing to copy: no button that would.
        var link = Self.code
        link.code = nil
        content.tell(link)
        #expect(content.categoryIdentifier.isEmpty && AlertSubject(userInfo: content.userInfo)?.code == nil)

        let failed = MailAlert(
            id: "alr_3", kind: .sendFailed, inboxId: "inb_harbor", draftId: "drf_1", title: "Not sent", body: "Why",
            at: time("2026-11-16T09:28:00Z"))
        content.tell(failed)
        #expect(content.subtitle.isEmpty && content.categoryIdentifier.isEmpty)
        #expect(AlertSubject(failed).notificationID == "draft.drf_1")
        // Not one of the app's, or one the phone couldn't open.
        #expect(AlertSubject(userInfo: ["sealed": "x"]) == nil)
    }

    @Test func eachKindHasItsButtons() {
        let categories = Dictionary(uniqueKeysWithValues: AlertCategory.all.map { ($0.identifier, $0) })
        #expect(categories["person"]?.actions.map(\.title) == ["Done", "Reply"])
        #expect(categories["code"]?.actions.map(\.title) == ["Copy Code"])
        #expect(categories["mail"]?.actions.map(\.title) == ["Done"])
        #expect(AlertCategory(.sender) == .mail && AlertCategory(.comeBack) == .mail)
        #expect(AlertCategory(.newSender) == nil && AlertCategory(.sendFailed) == nil)
        // Nothing on a locked phone's alert changes mail before it is unlocked.
        #expect(categories["person"]?.actions.first?.options == .authenticationRequired)
    }
}
