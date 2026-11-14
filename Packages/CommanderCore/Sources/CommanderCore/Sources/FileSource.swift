import Foundation

/// A place that can be listed and watched. Local folders implement it now, archives in milestone 6.
public protocol FileSource: Sendable {
    /// `details` are the values only some columns show, which are read only when asked for.
    func list(_ url: URL, sort: FileSort, details: ListingDetails) async throws(ListingError) -> Listing
    func watch(_ url: URL, onChange: @escaping @Sendable (FolderChange) -> Void) -> (any FileWatch)?
    /// Total size of a folder's files, or nil if it couldn't be measured.
    func folderSize(_ url: URL) async -> Int64?
}

public extension FileSource {
    func folderSize(_ url: URL) async -> Int64? { nil }

    func list(_ url: URL, sort: FileSort) async throws(ListingError) -> Listing {
        try await list(url, sort: sort, details: [])
    }
}

public enum FolderChange: Sendable {
    case contents
    /// The watched folder itself went away, so a new one at that path needs a new watch.
    case folderReplaced
}

public struct Listing: Sendable {
    public var entries: [FileEntry]
    public var freeSpace: Int64?
    /// Something the listing's reader should be told about it.
    public var notice: String?

    public init(entries: [FileEntry], freeSpace: Int64?, notice: String? = nil) {
        self.entries = entries
        self.freeSpace = freeSpace
        self.notice = notice
    }
}

public enum ListingError: Error, Equatable, Sendable {
    case permissionDenied
    case notFound
    case notAFolder
    case other(String)
}

/// Keeps a watch alive. Watching stops when it is cancelled or released.
public protocol FileWatch: AnyObject, Sendable {
    func cancel()
}
