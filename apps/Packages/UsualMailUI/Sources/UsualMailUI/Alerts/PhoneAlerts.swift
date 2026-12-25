import Foundation
import Observation
import UsualMailKit

#if os(iOS)
    import UIKit
#endif

/// Asks Apple for this iPhone's device token, which comes to `PhoneAlerts.got(_:)`, or gives it up.
@MainActor
protocol ApplePush {
    func register()
    func unregister()
}

/// Makes this iPhone reachable for its server's alerts, which come while the app is closed (docs/contract-alerts.md,
/// "Reaching an iPhone"): Apple's token, the relay's ticket for it, and the server's registration (`PhonePush`).
@MainActor
@Observable
public final class PhoneAlerts {
    /// Why alerts don't reach this iPhone, in words.
    private(set) var problem: String?
    private(set) var isTesting = false
    /// How the test alert went.
    private(set) var tested: PushTest?

    @ObservationIgnored private let push: PhonePush
    @ObservationIgnored private let keep: any PhoneReachStore
    @ObservationIgnored private let environment: PushEnvironment
    @ObservationIgnored private let apple: any ApplePush
    /// The server to be reached from.
    @ObservationIgnored private var client: APIClient?
    /// How often it was given up, so a registration that ends after that is taken back.
    @ObservationIgnored private var leavings = 0
    /// The server is gone from this iPhone.
    @ObservationIgnored private var isForgotten = false

    init(push: PhonePush, keep: any PhoneReachStore, environment: PushEnvironment, apple: any ApplePush) {
        self.push = push
        self.keep = keep
        self.environment = environment
        self.apple = apple
    }

    /// This iPhone's; nil on the Mac, and where the build names no relay (`USUAL_MAIL_RELAY` in the apps' `Config`).
    static let ofThisBuild: PhoneAlerts? = {
        #if os(iOS)
            guard let relay = Bundle.main.object(forInfoDictionaryKey: "UsualMailRelay") as? String, !relay.isEmpty,
                let keep = KeychainPhoneReach()
            else { return nil }
            return PhoneAlerts(
                push: PhonePush(relayHost: relay, keep: keep), keep: keep, environment: .ofThisBuild,
                apple: SystemApplePush())
        #else
            return nil
        #endif
    }()

    /// Asks for the token, whatever is kept: Apple may give another one at any time.
    func reach(_ client: APIClient) {
        self.client = client
        isForgotten = false
        apple.register()
    }

    /// Apple gave the token.
    public func got(_ token: Data) async {
        guard let client else { return }
        let before = leavings
        do {
            try await push.register(token: token, environment, with: client)
            guard leavings == before else { return await undo(client) }
            problem = nil
        } catch {
            guard leavings == before else { return await undo(client) }
            problem = error.localizedDescription
        }
    }

    /// Alerts were turned off, or the server left, while it was being told where to reach this iPhone.
    private func undo(_ client: APIClient) async {
        // Turned on again since, that registers it anew.
        guard self.client == nil else { return }
        try? await push.unregister(from: client)
        if isForgotten { try? keep.delete() }
    }

    public func failed(_ error: any Error) {
        problem = "Apple gave this iPhone no address for alerts. \(error.localizedDescription)"
    }

    /// Alerts stop reaching this iPhone, if they ever did. When the server can't be told, the next opening tries again.
    func leave(_ client: APIClient) async {
        let isAsking = self.client != nil
        leavings += 1
        self.client = nil
        problem = nil
        tested = nil
        let isKept = (try? keep.load()) != nil
        if isAsking || isKept { apple.unregister() }
        guard isKept else { return }
        try? await push.unregister(from: client)
    }

    /// The server is gone from this iPhone, and with it what this iPhone gave it.
    func forget() {
        leavings += 1
        isForgotten = true
        client = nil
        problem = nil
        tested = nil
        apple.unregister()
        try? keep.delete()
    }

    func test() async {
        guard let client, !isTesting else { return }
        isTesting = true
        defer { isTesting = false }
        tested = nil
        do { tested = try await client.testPush() } catch { problem = error.localizedDescription }
    }
}

extension PushEnvironment {
    /// Where Apple reaches this build: a simulator's and one run from Xcode by its development service, one from
    /// TestFlight or the App Store by the other.
    static var ofThisBuild: PushEnvironment {
        #if targetEnvironment(simulator)
            .development
        #else
            // Only a build that didn't come from Apple carries its profile.
            Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
                .flatMap { try? Data(contentsOf: $0) }.map(PushEnvironment.init(profile:)) ?? .production
        #endif
    }

    /// As a provisioning profile says: a signed file with a property list in it.
    init(profile: Data) {
        let text = String(decoding: profile, as: UTF8.self)
        let entitlement = /<key>aps-environment<\/key>\s*<string>development<\/string>/
        self = text.contains(entitlement) ? .development : .production
    }
}

#if os(iOS)
    /// Finds the application when it is asked, and not before: this is made as the app starts, when there is none yet.
    private struct SystemApplePush: ApplePush {
        func register() { UIApplication.shared.registerForRemoteNotifications() }
        func unregister() { UIApplication.shared.unregisterForRemoteNotifications() }
    }

    /// The iPhone app's own: hears where Apple reaches it.
    public final class PhoneDelegate: NSObject, UIApplicationDelegate {
        public func application(
            _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
        ) {
            Task { await AlertDesk.shared.phone?.got(deviceToken) }
        }

        public func application(
            _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error
        ) {
            AlertDesk.shared.phone?.failed(error)
        }
    }
#endif
