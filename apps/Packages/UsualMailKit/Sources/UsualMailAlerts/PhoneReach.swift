import Foundation
import Security

/// What this iPhone keeps so that its server's alerts reach it (docs/contract-alerts.md, "Reaching an iPhone"): the key
/// they are sealed with, and the relay's ticket.
public struct PhoneReach: Codable, Hashable, Sendable {
    /// 32 random bytes this phone made. Its server has them too, and nobody else.
    public var key: Data
    public var ticket: Ticket?

    /// What the relay gave for this phone's device token.
    public struct Ticket: Codable, Hashable, Sendable {
        public var ticket: String
        /// The relay that gave it, and alone takes it.
        public var relay: String
        /// The device token it stands for.
        public var token: Data
        public var madeAt: Date

        public init(ticket: String, relay: String, token: Data, madeAt: Date) {
            self.ticket = ticket
            self.relay = relay
            self.token = token
            self.madeAt = madeAt
        }
    }

    public init(key: Data, ticket: Ticket? = nil) {
        self.key = key
        self.ticket = ticket
    }
}

/// Where the iPhone keeps its `PhoneReach`.
public protocol PhoneReachStore: Sendable {
    func load() throws -> PhoneReach?
    func save(_ reach: PhoneReach) throws
    func delete() throws
}

/// Keeps it in the Keychain, in a group the app shares with its notification extension and holds nothing else in: the
/// extension can't read the app's sign-in. Readable while the phone is locked, once it was unlocked after starting, as an
/// alert must be; never synced or restored to another phone.
public struct KeychainPhoneReach: PhoneReachStore {
    public struct KeychainError: Error, Hashable {
        public let status: OSStatus
    }

    private let group: String

    /// The group the running app or extension was built with (`Config/Info.plist`); nil for one built without.
    public init?(bundle: Bundle = .main) {
        guard let group = bundle.object(forInfoDictionaryKey: "UsualMailAlertsGroup") as? String, !group.isEmpty else {
            return nil
        }
        self.group = group
    }

    public func load() throws -> PhoneReach? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return try JSONDecoder().decode(PhoneReach.self, from: data)
    }

    public func save(_ reach: PhoneReach) throws {
        let data = try JSONEncoder().encode(reach)
        var status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var added = item
            added[kSecValueData as String] = data
            added[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(added as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func delete() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }

    private var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Usual Mail alerts",
            kSecAttrAccount as String: "this-phone",
            kSecAttrAccessGroup as String: group,
        ]
    }
}
