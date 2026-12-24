import Foundation

extension MailStore {
    /// Reads the lists, the counts, the AI's status and settings and the open thread from the copy again: whether it
    /// could. One that a later reading has overtaken shows nothing (`Readings`).
    @discardableResult
    func reloadLists() async -> Bool {
        defer { scheduleComeBack() }
        let reading = listReadings.begin()
        do {
            #if DEBUG
                try await readingLists?()
            #endif
            let lists = try await local.lists(at: clock(), includeSilent: showsSilent)
            await hasRead(.lists)
            guard listReadings.shows(reading) else { return true }
            self.lists = lists
            // At once, so a reload that fails further on is still compared.
            stampUnreadChanges()
            let status = try await local.status()
            await hasRead(.status)
            guard listReadings.isShown(reading) else { return true }
            if counts != status.counts { counts = status.counts }
            if aiStatus != status.aiStatus { aiStatus = status.aiStatus }
            if aiSettings != status.aiSettings { aiSettings = status.aiSettings }
            try await showOpenThread()
            for page in senderPages.all { await page.follow() }
            return true
        } catch {
            report(error)
            return false
        }
    }

    func hasRead(_ part: CopyPart) async {
        #if DEBUG
            await haveRead?(part)
        #endif
    }
}

/// What is read from the copy: the lists, the status and the open thread one after another, and the threads an action is
/// about.
enum CopyPart {
    case lists, status, openThread, threads
}

/// Readings of the same part of the copy that overlap, in the order they began. One may end after a later one, with
/// what was there before: shown then, a mail just archived would come back into its list. What changes the copy reads it
/// again afterwards, so the last to begin has everything.
struct Readings {
    private var begun = 0
    private var shown = 0

    /// A reading begins; its number is for the other two.
    mutating func begin() -> Int {
        begun += 1
        return begun
    }

    /// Whether what it read may be shown: not when a later one's is.
    mutating func shows(_ reading: Int) -> Bool {
        guard reading > shown else { return false }
        shown = reading
        return true
    }

    /// Whether what shows is still its own.
    func isShown(_ reading: Int) -> Bool { reading == shown }
}
