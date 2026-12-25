import Foundation
import Observation

/// The files of mail on this device: fetched from the server when one is opened, saved or handed on, once each, and kept
/// in the app's temporary folder until the app starts again or forgets its server (`AppSession`).
///
/// A kept file can't be written to. The system's preview offers to open it in another app, and what a person changed
/// there would be lost with the folder: this way that app asks where to save. What leaves this folder is a copy they may
/// change (`copy`, `save`).
@MainActor
@Observable
public final class MailFiles {
    /// Fetches a file's bytes: `APIClient.attachment`, or a stand-in in tests.
    public typealias Loader = @Sendable (MailFile) async throws -> AttachmentData

    public enum State: Hashable, Sendable {
        /// Someone waits for it.
        case fetching
        /// It didn't come, and why.
        case failed(String)
    }

    /// The files someone waits for, or that didn't come; nothing for the others.
    public private(set) var states: [MailFile.ID: State] = [:]

    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let loader: Loader
    @ObservationIgnored private var fetches: [MailFile.ID: Task<Result<URL, any Error>, Never>] = [:]
    /// Why a file didn't come, in words; the store's, which knows the inboxes.
    @ObservationIgnored var words: (any Error, MailFile) -> String = { error, _ in
        (error as? APIError)?.message ?? error.localizedDescription
    }

    public nonisolated static var defaultDirectory: URL {
        FileManager.default.temporaryDirectory.appending(path: "Usual Mail attachments", directoryHint: .isDirectory)
    }

    public init(directory: URL = MailFiles.defaultDirectory, loader: @escaping Loader) {
        self.directory = directory
        self.loader = loader
    }

    convenience init(client: APIClient, directory: URL = MailFiles.defaultDirectory) {
        self.init(directory: directory) {
            try await client.attachment(messageId: $0.messageId, attachmentId: $0.meta.id)
        }
    }

    /// Where the file is on this device, if it has been fetched.
    public func url(of file: MailFile) -> URL? {
        let url = place(of: file)
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
    }

    /// The file on this device, fetched first when it isn't here. Nil when it didn't come, which `states` says why.
    /// `quietly` asks ahead of need (the pointer is over it): nothing shows, and a failure isn't said.
    @discardableResult
    public func fetch(_ file: MailFile, quietly: Bool = false) async -> URL? {
        if let here = url(of: file) {
            states[file.id] = nil
            return here
        }
        if !quietly { states[file.id] = .fetching }
        let fetch = fetches[file.id] ?? start(file)
        switch await fetch.value {
        case .success(let url):
            states[file.id] = nil
            return url
        case .failure(let error):
            // Forgotten meanwhile (`clear`): nobody waits for it any more.
            if error is CancellationError {
                states[file.id] = nil
            } else if !quietly {
                states[file.id] = .failed(words(error, file))
            }
            return nil
        }
    }

    /// A copy of the file for another app or a person to keep, in a folder of its own. Nil as `fetch`.
    public func copy(_ file: MailFile) async -> URL? {
        await save(file, in: outside)
    }

    /// `copy`, without waiting: only of a file that is here.
    public func copyAtHand(_ file: MailFile) -> URL? {
        url(of: file).flatMap { try? Self.duplicate($0, named: file.name, in: outside) }
    }

    /// A new folder for what goes out of the app together, one copy or a whole folder of them. It isn't there yet.
    public var outside: URL {
        directory.appending(path: "Out/\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// Saves a copy in `folder` under the file's own name, or with a number when that is taken ("Contract 2.pdf").
    /// Returns where it is; nil when it couldn't be, which `states` says why.
    public func save(_ file: MailFile, in folder: URL) async -> URL? {
        guard let here = await fetch(file) else { return nil }
        do {
            return try await Self.write(here, named: file.name, in: folder)
        } catch {
            states[file.id] = .failed("“\(file.name)” couldn't be saved: \(error.localizedDescription)")
            return nil
        }
    }

    /// Saves a copy at `target`, which the person chose, over what is there.
    public func save(_ file: MailFile, at target: URL) async -> Bool {
        guard let here = await fetch(file) else { return false }
        do {
            try await Self.write(here, at: target)
            return true
        } catch {
            states[file.id] = .failed("“\(file.name)” couldn't be saved: \(error.localizedDescription)")
            return false
        }
    }

    /// Forgets every file, those on their way too.
    public func clear() {
        for fetch in fetches.values { fetch.cancel() }
        fetches = [:]
        states = [:]
        try? FileManager.default.removeItem(at: directory)
    }

    private func place(of file: MailFile) -> URL {
        // A folder for each file, so two files of one mail with the same name are two files.
        directory
            .appending(path: MailFile.safeName(file.messageId, fallback: "message"), directoryHint: .isDirectory)
            .appending(path: MailFile.safeName(file.meta.id, fallback: "file"), directoryHint: .isDirectory)
            .appending(path: file.name, directoryHint: .notDirectory)
    }

    private func start(_ file: MailFile) -> Task<Result<URL, any Error>, Never> {
        let place = place(of: file)
        let fetch = Task { [weak self, loader] in
            let result: Result<URL, any Error>
            do {
                let data = try await loader(file).data
                try Task.checkCancellation()
                try await Self.keep(data, at: place)
                result = .success(place)
            } catch {
                result = .failure(Task.isCancelled ? CancellationError() : error)
            }
            if !Task.isCancelled { self?.fetches[file.id] = nil }
            return result
        }
        fetches[file.id] = fetch
        return fetch
    }

    @concurrent private nonisolated static func keep(_ data: Data, at place: URL) async throws {
        let files = FileManager.default
        try files.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: place, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o444], ofItemAtPath: place.path(percentEncoded: false))
    }

    @concurrent private nonisolated static func write(
        _ source: URL, named name: String, in folder: URL
    ) async throws -> URL {
        try duplicate(source, named: name, in: folder)
    }

    /// A copy of `source` in `folder` that may be changed.
    private nonisolated static func duplicate(_ source: URL, named name: String, in folder: URL) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = freePlace(for: name, in: folder)
        try files.copyItem(at: source, to: target)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path(percentEncoded: false))
        return target
    }

    @concurrent private nonisolated static func write(_ source: URL, at target: URL) async throws {
        // Written in place: the person's choice lets a sandboxed app write this one file, not others beside it.
        try Data(contentsOf: source, options: .mappedIfSafe).write(to: target)
    }

    /// `name` in `folder`, or "name 2", "name 3" and so on, as the Finder numbers them.
    nonisolated static func freePlace(for name: String, in folder: URL) -> URL {
        freePlace(for: MailFile.parts(of: name), in: folder)
    }

    nonisolated static func freePlace(for name: (stem: String, ending: String), in folder: URL) -> URL {
        var place = folder.appending(path: name.stem + name.ending, directoryHint: .notDirectory)
        var number = 2
        while (try? place.checkResourceIsReachable()) == true {
            place = folder.appending(path: "\(name.stem) \(number)\(name.ending)", directoryHint: .notDirectory)
            number += 1
        }
        return place
    }
}
