import Foundation

/// A file on a mail being written.
public struct ComposeFile: Identifiable, Hashable, Sendable {
    public enum State: Hashable, Sendable {
        /// Waiting its turn, or going up.
        case adding
        case added
        /// Not on the mail, and why.
        case failed(String)
    }

    public let id: String
    public var name: String
    public var mimeType: String
    /// Bytes; 0 while it isn't known.
    public var size: Int
    /// One of the forwarded mail's own.
    public var forwarded = false
    public var state: State

    /// Why it isn't on the mail, once that is known.
    public var failure: String? {
        if case .failed(let words) = state { words } else { nil }
    }
}

extension ComposeModel {
    /// The most files a mail carries (`DRAFT_FILES_MAX` in core).
    static let mostFiles = 50

    /// The mail's files, those on their way last.
    public var files: [ComposeFile] {
        serverFiles.map {
            ComposeFile(
                id: $0.id, name: $0.filename, mimeType: $0.mimeType, size: $0.size, forwarded: $0.forwarded == true,
                state: .added)
        } + pendingFiles
    }

    public var isAddingFiles: Bool { pendingFiles.contains { $0.state == .adding } }

    /// One that isn't on the mail, and why. The mail doesn't go out while there is one: whoever put a file on it means it
    /// to go along.
    var missingFile: ComposeFile? { pendingFiles.first { $0.failure != nil } }

    /// Puts files on the mail, one after another. Each shows at once. One that can't come along says why, before anything
    /// goes up if its size is known, and stays until the person takes it off.
    public func add(_ new: [NewFile]) {
        guard phase == .writing else { return }
        problem = nil
        for file in new {
            let refusal = refusal(size: file.size ?? 0)
            let item = ComposeFile(
                id: UUID().uuidString, name: file.name, mimeType: file.mimeType, size: file.size ?? 0,
                state: refusal.map { .failed($0) } ?? .adding)
            pendingFiles.append(item)
            if refusal == nil { waitingFiles.append((item.id, file)) }
        }
        upload()
    }

    /// Something the person picked that can't be a file on a mail.
    public func refuse(_ refused: NewFile.Refused) {
        guard phase == .writing else { return }
        pendingFiles.append(
            ComposeFile(
                id: UUID().uuidString, name: refused.name, mimeType: NewFile.mimeType(named: refused.name), size: 0,
                state: .failed(refused.words)))
    }

    /// Takes a file off. One on its way up stays until it is there.
    public func remove(_ file: ComposeFile) async {
        switch file.state {
        case .adding:
            if let index = waitingFiles.firstIndex(where: { $0.id == file.id }) {
                waitingFiles.remove(at: index)
            } else if reading?.id == file.id {
                reading?.stop()
            } else {
                return
            }
            pendingFiles.removeAll { $0.id == file.id }
        case .failed:
            pendingFiles.removeAll { $0.id == file.id }
        case .added:
            guard let draftId else { return }
            let before = serverFiles
            serverFiles.removeAll { $0.id == file.id }
            do {
                let draft = try await store.client.removeDraftFile(draftId: draftId, fileId: file.id)
                noticeFiles(of: draft)
                takeFiles(draft)
                await store.keep(draft)
                followWaiting()
            } catch {
                serverFiles = before
                problem = words(for: error)
            }
        }
    }

    /// Why one more file, of `size` bytes, can't come along, or nil.
    private func refusal(size: Int, id: String? = nil) -> String? {
        let there = files.filter { $0.failure == nil && $0.id != id }
        if there.count >= Self.mostFiles { return "A mail carries at most \(Self.mostFiles) files." }
        let limit = store.maxFilesBytes
        guard there.map(\.size).reduce(size, +) > limit else { return nil }
        let most = Self.megabytes(limit)
        return size > limit
            ? "It is too large: a mail carries at most \(most) of files."
            : "It doesn't fit: a mail carries at most \(most) of files together."
    }

    static func megabytes(_ bytes: Int) -> String {
        bytes.formatted(.byteCount(style: .file, allowedUnits: [.kb, .mb, .gb]))
    }

    /// Stops putting files on the mail, for one being thrown away. Returns those whose turn hadn't come, for `goOn`.
    func stopFiles() -> [(id: String, file: NewFile)] {
        let left = (reading.map { [($0.id, $0.file)] } ?? []) + waitingFiles
        waitingFiles = []
        reading?.stop()
        return left
    }

    func goOn(with files: [(id: String, file: NewFile)]) {
        guard phase == .writing else { return }
        waitingFiles = files
        upload()
    }

    private func upload() {
        guard uploading == nil, !waitingFiles.isEmpty else { return }
        uploading = Task { [weak self] in
            while let self, !waitingFiles.isEmpty {
                let next = waitingFiles.removeFirst()
                await put(next.id, next.file)
            }
            self?.uploading = nil
            self?.followWaiting()
        }
    }

    private func put(_ id: String, _ file: NewFile) async {
        // A sample has no server to keep it.
        guard !store.isSample else { return set(id, .failed(Onboarding.Sample.noServer)) }
        let data: Data
        switch await read(id, file) {
        case .bytes(let bytes): data = bytes
        case .unreadable: return set(id, .failed(NewFile.Refused.unreadable(file.name).words))
        case .stopped: return
        }
        guard let index = pendingFiles.firstIndex(where: { $0.id == id }) else { return }
        // Its size may not have been known before.
        pendingFiles[index].size = data.count
        if let refusal = refusal(size: data.count, id: id) { return set(id, .failed(refusal)) }
        // The draft it goes on has to be there first.
        guard await save(anyway: true), let draftId else {
            if case .failed(let words) = saved { return set(id, .failed(words)) }
            return set(id, .failed("It couldn't be added."))
        }
        do {
            let draft = try await store.client.addDraftFile(
                draftId: draftId, filename: file.name, mimeType: file.mimeType, data: data)
            noticeFiles(of: draft)
            // In one step, so it never leaves the list between the two.
            pendingFiles.removeAll { $0.id == id }
            takeFiles(draft)
            await store.keep(draft)
        } catch {
            set(id, .failed(words(for: error)))
        }
    }

    private enum Read: Sendable {
        case bytes(Data)
        case unreadable
        /// The person took it off, or throws the mail away.
        case stopped
    }

    /// Reads a file. Stopped, it ends at once, however long the reading itself still goes on.
    private func read(_ id: String, _ file: NewFile) async -> Read {
        let (answers, answer) = AsyncStream.makeStream(of: Read.self)
        let task = Task.detached {
            let bytes = try? await file.read()
            answer.yield(bytes.map { .bytes($0) } ?? .unreadable)
        }
        let stop = {
            task.cancel()
            answer.yield(.stopped)
        }
        reading = (id, file, stop)
        defer { reading = nil }
        for await first in answers { return first }
        return .stopped
    }

    /// The draft as a change of its files left it. With words in it that haven't shown here, only the files are taken:
    /// taking its version too would have the next save go over them.
    private func takeFiles(_ draft: Draft) {
        guard draft.id == draftId else { return }
        if isOurs(draft) { return take(draft) }
        serverFiles = draft.files ?? []
        newer = draft
    }

    private func set(_ id: String, _ state: ComposeFile.State) {
        guard let index = pendingFiles.firstIndex(where: { $0.id == id }) else { return }
        pendingFiles[index].state = state
    }
}
