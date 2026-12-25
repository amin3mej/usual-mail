import Foundation
import Testing

/// Defaults of a test's own, gone with it.
final class OwnDefaults {
    let defaults: UserDefaults
    private let suite = "UsualMailUITests-\(UUID().uuidString)"

    init() throws { defaults = try #require(UserDefaults(suiteName: suite)) }

    deinit { defaults.removePersistentDomain(forName: suite) }
}
