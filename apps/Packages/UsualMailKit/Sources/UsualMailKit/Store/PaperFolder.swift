import CryptoKit
import Foundation

/// A folder of files on its way out of the app: each name once, and each content once, since an invoice that came
/// again with its reminder would be booked twice.
public actor PaperFolder {
    /// Where it is.
    public nonisolated let url: URL
    /// What each content is called in it.
    private var names: [SHA256Digest: String] = [:]

    /// A new one called `name`, in `place`.
    public init(named name: String, in place: URL) throws {
        url = place.appending(path: MailFile.safeName(name, fallback: "Folder"), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    /// Puts a copy of `file` in, as `name` or with a number where that is taken, and says what it is called there: a
    /// content that is there already keeps the name it has.
    public func add(_ file: URL, named name: String) throws -> String {
        try add(Data(contentsOf: file, options: .mappedIfSafe), named: name)
    }

    public func add(_ data: Data, named name: String) throws -> String {
        let content = SHA256.hash(data: data)
        if let there = names[content] { return there }
        let place = MailFiles.freePlace(for: MailFile.safeName(name, fallback: "File"), in: url)
        try data.write(to: place)
        names[content] = place.lastPathComponent
        return place.lastPathComponent
    }

    /// Moves it into `folder`, under its name or with a number where that is taken, and says where it is.
    public func move(to folder: URL) throws -> URL {
        let place = MailFiles.freePlace(for: (url.lastPathComponent, ""), in: folder)
        try FileManager.default.moveItem(at: url, to: place)
        return place
    }

    /// Packs it into one file beside it, for a share sheet, which takes no folders.
    public func pack() throws -> URL {
        var packed: Result<URL, any Error>?
        var refusal: NSError?
        let target = url.deletingLastPathComponent()
            .appending(path: "\(url.lastPathComponent).zip", directoryHint: .notDirectory)
        // Reading a folder this way has the system pack it; what it gives is gone after the block.
        NSFileCoordinator().coordinate(readingItemAt: url, options: .forUploading, error: &refusal) { zip in
            packed = Result {
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.copyItem(at: zip, to: target)
                return target
            }
        }
        if let refusal { throw refusal }
        guard let packed else { throw CocoaError(.fileReadUnknown) }
        return try packed.get()
    }
}
