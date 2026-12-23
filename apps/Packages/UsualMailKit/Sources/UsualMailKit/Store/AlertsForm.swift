import Foundation
import Observation

/// What one inbox raises alerts for, as the person changes it in Settings (docs/contract-alerts.md, "Each inbox's
/// choice"). Nothing is kept until `save`, which sends only what changed.
@MainActor
@Observable
public final class AlertsForm {
    public let inboxId: String
    public var people: Bool
    public var codes: Bool
    public var newSenders: Bool
    /// Whether people and new senders alert at set times only.
    public var setsHours: Bool
    /// 1 Monday to 7 Sunday.
    public var days: Set<Int>
    /// Minutes since midnight.
    public var from: Int
    /// Minutes since midnight; at or before `from` it is on the next day.
    public var to: Int
    /// The time zone the times are in.
    public var timeZone: String
    public private(set) var isSaving = false
    public private(set) var refusal: String?

    private let kept: InboxAlerts

    /// Set times start as a working week, in `timeZone`, this device's.
    public init(inbox: Inbox, timeZone: String = TimeZone.current.identifier) {
        let alerts = inbox.alerts ?? InboxAlerts()
        kept = alerts
        inboxId = inbox.id
        people = alerts.people
        codes = alerts.codes
        newSenders = alerts.newSenders
        setsHours = alerts.hours != nil
        days = Set(alerts.hours?.days ?? [1, 2, 3, 4, 5])
        from = alerts.hours.flatMap { Self.minutes($0.from) } ?? 8 * 60
        to = alerts.hours.flatMap { Self.minutes($0.to) } ?? 18 * 60
        self.timeZone = alerts.hours?.timeZone ?? timeZone
    }

    public func toggle(day: Int) {
        if days.remove(day) == nil { days.insert(day) }
    }

    /// Whether the hours have anything to say: codes and chosen senders alert at any time.
    public var hoursMatter: Bool { people || newSenders }

    /// Saves what changed. True once the server kept it, or when nothing changed; false with `refusal` in words.
    public func save(in store: MailStore) async -> Bool {
        guard !isSaving else { return false }
        refusal = nil
        guard !setsHours || !days.isEmpty else {
            refusal = "Choose at least one day."
            return false
        }
        let patch = patch
        guard patch != InboxAlertsPatch() else { return true }
        isSaving = true
        defer { isSaving = false }
        let shown = store.problem?.id
        if await store.updateInbox(inboxId, InboxPatch(alerts: patch)) { return true }
        refusal = store.takeRefusal(since: shown) ?? "Your server didn't keep this. Try again."
        return false
    }

    private var patch: InboxAlertsPatch {
        let hours =
            setsHours
            ? AlertHours(days: days.sorted(), from: Self.time(from), to: Self.time(to), timeZone: timeZone) : nil
        return InboxAlertsPatch(
            people: people == kept.people ? nil : people,
            codes: codes == kept.codes ? nil : codes,
            newSenders: newSenders == kept.newSenders ? nil : newSenders,
            hours: hours == kept.hours ? nil : .some(hours))
    }

    /// "18:30" as minutes since midnight.
    public nonisolated static func minutes(_ time: String) -> Int? {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else { return nil }
        return parts[0] * 60 + parts[1]
    }

    /// Minutes since midnight as "18:30".
    nonisolated static func time(_ minutes: Int) -> String {
        let (hour, minute) = (minutes / 60 % 24, minutes % 60)
        return "\(hour < 10 ? "0" : "")\(hour):\(minute < 10 ? "0" : "")\(minute)"
    }
}
