import Foundation
import UniformTypeIdentifiers

/// A file the person picked, dropped or pasted, to put on a mail.
public struct NewFile: Sendable {
    /// Why something the person picked can't go on a mail.
    public enum Refused: Error, Hashable, Sendable {
        case folder(String)
        case unreadable(String)

        var name: String {
            switch self {
            case .folder(let name), .unreadable(let name): name
            }
        }

        /// What to tell the person, under its name.
        var words: String {
            switch self {
            case .folder: "This is a folder. Compress it first, then add the file that makes."
            case .unreadable: "It couldn't be read."
            }
        }
    }

    public var name: String
    public var mimeType: String
    /// Bytes, when known before it is read.
    public var size: Int?
    /// Its bytes, read when its turn comes, off the main thread.
    let read: @Sendable () async throws -> Data

    public init(name: String, mimeType: String? = nil, data: Data) {
        self.init(name: name, mimeType: mimeType) { data }
        size = data.count
    }

    /// One whose bytes are still to be fetched, which may take long: a photo may have to come from iCloud first.
    public init(name: String, mimeType: String? = nil, fetch: @escaping @Sendable () async throws -> Data) {
        self.name = name
        self.mimeType = mimeType ?? Self.mimeType(named: name)
        read = fetch
    }

    /// A file on this device. Throws `Refused` for a folder, or one that isn't there. A file from outside the app's
    /// reach (a picker's, a drop's) is opened with the access that came with it.
    public init(at url: URL) throws(Refused) {
        let name = url.lastPathComponent
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentTypeKey]) else {
            throw .unreadable(name)
        }
        if values.isDirectory == true { throw .folder(name) }
        self.name = name
        mimeType = values.contentType?.preferredMIMEType ?? Self.mimeType(named: name)
        size = values.fileSize
        read = {
            let opened = url.startAccessingSecurityScopedResource()
            defer { if opened { url.stopAccessingSecurityScopedResource() } }
            return try Data(contentsOf: url)
        }
    }

    /// The type a file's name says, else plain bytes.
    static func mimeType(named name: String) -> String {
        let ending = (name as NSString).pathExtension
        return UTType(filenameExtension: ending)?.preferredMIMEType ?? "application/octet-stream"
    }
}
