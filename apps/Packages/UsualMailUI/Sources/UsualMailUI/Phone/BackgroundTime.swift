#if os(iOS)
    import UIKit

    /// The few seconds iOS gives an app that is leaving the front, for one piece of work, handed back exactly once:
    /// when the work ends, or when iOS says the time is up.
    @MainActor
    final class BackgroundTime {
        private var id = UIBackgroundTaskIdentifier.invalid

        init() {
            id = UIApplication.shared.beginBackgroundTask { [weak self] in self?.end() }
        }

        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }
#endif
