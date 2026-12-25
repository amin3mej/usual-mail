import SwiftUI
import UsualMailKit

#if os(macOS)
    import AppKit
#endif

/// Alerts on this device (docs/contract-alerts.md, "What an app adds"): whether it shows them, showing them on the Mac
/// as the server raises them, what pressing one does, and taking away those with nothing left to tell. An iPhone's come
/// from Apple, with the app closed too (`PhoneAlerts`). One for the app, as the system's list of its alerts is.
@MainActor
@Observable
public final class AlertDesk {
    public static let shared = AlertDesk(centre: SystemAlertCentre(), phone: PhoneAlerts.ofThisBuild)

    /// This device's own switch, on until the person turns it off.
    private(set) var isOn: Bool
    private(set) var permission = AlertPermission.unknown
    /// What the person pressed, until the window opens it (`AlertsInWindow`).
    var opening: AlertOpening?
    /// How alerts reach this iPhone. Nil on the Mac, which shows its own, and in an iPhone build without a relay.
    let phone: PhoneAlerts?

    @ObservationIgnored private let centre: any AlertCentre
    @ObservationIgnored private let defaults: UserDefaults
    /// Whether the person has the mail in front of them.
    @ObservationIgnored private let inFront: @MainActor () -> Bool
    @ObservationIgnored private var session: AppSession?
    @ObservationIgnored private weak var store: MailStore?
    @ObservationIgnored private var tidying: Task<Void, Never>?
    /// The system's question, while the person has it before them.
    @ObservationIgnored private var asking: Task<AlertPermission, Never>?
    #if os(macOS)
        /// Brings the mail window back, or to the front: the app's own way to, as the window may never have shown.
        @ObservationIgnored public var showWindow: (@MainActor () -> Void)?
        /// Keeps the Mac from slowing the app down in the background, where its alerts come from.
        @ObservationIgnored private var awake: (any NSObjectProtocol)?
    #endif

    static let onKey = "alertsOnThisDevice"

    init(
        centre: any AlertCentre, phone: PhoneAlerts?, defaults: UserDefaults = .standard,
        inFront: @escaping @MainActor () -> Bool = AlertDesk.mailInFront
    ) {
        self.centre = centre
        self.phone = phone
        self.defaults = defaults
        self.inFront = inFront
        isOn = defaults.object(forKey: Self.onKey) as? Bool ?? true
    }

    /// Whether alerts can come to this device at all.
    var comes: Bool {
        #if os(macOS)
            true
        #else
            phone != nil
        #endif
    }

    /// The app is starting, with its session. Before it has finished launching, or the press that launched it is lost.
    public func start(_ session: AppSession) {
        self.session = session
        centre.report(to: self)
        session.onSignOut = { [weak self] in self?.signedOut() }
    }

    /// The paired server's store, from when there is one: the Mac shows what it raises.
    func take(_ store: MailStore) {
        guard session?.store === store, self.store !== store else { return }
        self.store = store
        #if os(macOS)
            store.onAlerts = { [weak self] in self?.show($0) }
        #endif
        keepTidy(store)
    }

    /// Brings this device in line with its switch and with what the system allows, asking the person if nobody has yet
    /// (`asks`). Each time the app opens, as an iPhone has to be made reachable again.
    func settle(with store: MailStore, asks: Bool = true) async {
        guard comes, self.store === store else { return }
        permission = await centre.permission()
        if isOn, asks, permission == .notAsked { permission = await ask() }
        #if os(macOS)
            stayAwake()
        #endif
        if isOn, permission == .allowed {
            phone?.reach(store.apiClient)
        } else {
            await phone?.leave(store.apiClient)
        }
    }

    /// Asks once, however many wait for the answer.
    private func ask() async -> AlertPermission {
        let question = asking ?? Task { [centre] in await centre.ask() }
        asking = question
        defer { asking = nil }
        return await question.value
    }

    func setOn(_ on: Bool) async {
        isOn = on
        defaults.set(on, forKey: Self.onKey)
        if !on { centre.removeAll() }
        if let store { await settle(with: store) }
    }

    /// The Mac's: what the server raised, oldest first, with one sound for all of it. Nothing while the person has the
    /// mail in front of them.
    func show(_ alerts: [MailAlert]) {
        guard isOn, !inFront() else { return }
        for alert in alerts { centre.show(alert, sound: alert == alerts.last) }
    }

    /// The person pressed an alert, or one of its buttons. Returns when that is done: an iPhone may stop the app then.
    func pressed(_ subject: AlertSubject, _ button: AlertButton?) async {
        switch button {
        case .done:
            // Pressed on a locked iPhone, the app may have only just been started, with no window.
            session?.restore()
            guard let thread = subject.threadID else { return }
            await session?.store?.perform(.done, on: [thread])
        case .copyCode:
            guard let code = subject.code else { return }
            Pasteboard.copySecret(code, until: Date().addingTimeInterval(RecentCode.shownFor))
        case .reply, nil:
            opening = AlertOpening(subject: subject, replies: button == .reply)
            #if os(macOS)
                showWindow?()
            #endif
        }
    }

    // MARK: Tidying

    /// Takes away the alerts with nothing left to tell, as the lists change.
    private func keepTidy(_ store: MailStore) {
        tidying?.cancel()
        tidying = Task { [weak self, weak store] in
            for await _ in Observations({ store?.listsRevision }) {
                await self?.tidy()
                // Lists that change again and again meanwhile are looked at once more.
                guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            }
        }
    }

    func tidy() async {
        guard let store else { return }
        let settled = await store.settled(await centre.shown())
        if !settled.isEmpty { centre.remove(settled.map(\.id)) }
    }

    /// This device no longer belongs to the server: nothing of its mail stays on the screen.
    private func signedOut() {
        tidying?.cancel()
        store = nil
        opening = nil
        centre.removeAll()
        phone?.forget()
        #if os(macOS)
            stayAwake()
        #endif
    }
}

#if os(macOS)
    extension AlertDesk {
        /// The app has launched: it follows its server from now on, whether or not its window shows. Without one, as when
        /// the Mac opened it at login, the person isn't asked anything, and alerts allowed before come in time.
        func launched() {
            guard let session else { return }
            session.restore()
            guard let store = session.store else { return }
            follow(store)
            Task { await settle(with: store, asks: false) }
        }

        /// The mail window shows `store`, or would if it were open.
        func follow(_ store: MailStore) {
            ComposeDesk.shared.take(store)
            take(store)
            store.keepFollowing()
        }

        /// The Mac woke. With no window to notice (`Comeback`), the connection may have died without a word.
        func woke() {
            if !Self.windowShows { store?.reconnect() }
        }

        var staysAwake: Bool { awake != nil }

        private func stayAwake() {
            let needed = store != nil && isOn && permission == .allowed
            if needed, awake == nil {
                awake = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep, reason: "Alerts for new mail")
            } else if !needed, let awake {
                ProcessInfo.processInfo.endActivity(awake)
                self.awake = nil
            }
        }

        /// The mail window is on the screen, not closed and not in the Dock.
        private static var windowShows: Bool {
            NSApp.windows.contains { $0.identifier?.rawValue == "main" && $0.isVisible && !$0.isMiniaturized }
        }

        static func mailInFront() -> Bool { NSApp.isActive && windowShows }
    }
#else
    extension AlertDesk {
        /// An iPhone's alerts are held back by the system's own question (`SystemAlertCentre`).
        static func mailInFront() -> Bool { false }
    }
#endif
