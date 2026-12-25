import Foundation
import Synchronization

@testable import UsualMailKit

/// A clock a test moves.
final class HandClock: Sendable {
    private let time: Mutex<Date>

    init(_ time: Date = SampleData.bundled.now) { self.time = Mutex(time) }

    var now: Date { time.withLock { $0 } }

    func advance(by seconds: TimeInterval) { time.withLock { $0 += seconds } }
}
