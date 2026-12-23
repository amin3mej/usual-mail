import Foundation
import Testing
import UsualMailKit

@testable import UsualMailUI

/// What Settings says of an inbox's alerts.
@MainActor
struct AlertWordsTests {
    private func alerts(
        people: Bool = true, codes: Bool = true, newSenders: Bool = false, days: [Int]? = nil, from: String = "08:00",
        to: String = "18:00"
    ) -> InboxAlerts {
        InboxAlerts(
            people: people, codes: codes, newSenders: newSenders,
            hours: days.map { AlertHours(days: $0, from: from, to: to, timeZone: "Europe/Berlin") })
    }

    @Test func whatItAlertsFor() {
        func words(_ alerts: InboxAlerts) -> String { AlertWords.summary(alerts, twelveHour: false) }
        #expect(words(alerts()) == "People and codes")
        #expect(words(alerts(newSenders: true)) == "People, codes and new senders")
        #expect(words(alerts(codes: false)) == "Only people")
        #expect(words(alerts(people: false)) == "Only codes")
        #expect(words(alerts(people: false, codes: false)) == "Only senders you choose")
    }

    @Test func andWhen() {
        #expect(
            AlertWords.summary(alerts(days: [1, 2, 3, 4, 5]), twelveHour: false)
                == "People and codes · weekdays, 08:00 to 18:00")
        #expect(
            AlertWords.summary(alerts(days: [6, 7], from: "09:30", to: "00:00"), twelveHour: true)
                == "People and codes · weekends, 9:30 am to 12:00 am")
        // Whole days, and codes, which no hours hold back.
        #expect(
            AlertWords.summary(alerts(days: [1, 2, 3, 4, 5], from: "00:00", to: "00:00"), twelveHour: false)
                == "People and codes · weekdays")
        #expect(AlertWords.summary(alerts(people: false, days: [1]), twelveHour: false) == "Only codes")
    }

    @Test func days() {
        #expect(AlertWords.days([1, 2, 3, 4, 5, 6, 7]) == "every day")
        #expect(AlertWords.days([1, 2, 3, 4]) == "Mon to Thu")
        #expect(AlertWords.days([1, 3, 5]) == "Mon, Wed and Fri")
        #expect(AlertWords.days([5, 6]) == "Fri and Sat")
        #expect(AlertWords.days([3]) == "Wed")
        #expect(AlertWords.days([]) == "never")
    }

    @Test func theirTimeZoneIsNamedOnlyWhereItsClockIsAnother() throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let now = try #require(MailJSON.parseTime("2026-11-16T09:30:00Z"))
        #expect(AlertWords.elsewhere("Europe/Berlin", here: berlin, at: now) == nil)
        #expect(AlertWords.elsewhere("Europe/Paris", here: berlin, at: now) == nil)
        #expect(AlertWords.elsewhere("America/New_York", here: berlin, at: now) == "New York")
    }

    @Test func theTestsAnswer() {
        #expect(AlertWords.tested(PushTest(result: .sent)) == "Sent. It should be here in a few seconds.")
        #expect(
            AlertWords.tested(PushTest(result: .refused, detail: "The relay refused it.")) == "The relay refused it.")
    }

    @Test func chosenSendersByName() {
        let sorted = AlertsTab.sorted([
            AlertSender(inboxId: "inb_2", address: "zoe@a.example", alerts: .always, name: "Amir"),
            AlertSender(inboxId: "inb_1", address: "news@b.example", alerts: .never),
            AlertSender(inboxId: "inb_1", address: "amir@a.example", alerts: .never, name: "Amir"),
        ])
        #expect(sorted.map(\.address) == ["amir@a.example", "zoe@a.example", "news@b.example"])
    }
}
