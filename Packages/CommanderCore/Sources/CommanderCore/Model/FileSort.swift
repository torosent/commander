import Foundation

public struct FileSort: Hashable, Codable, Sendable {
    public enum Key: String, CaseIterable, Codable, Sendable {
        case name, ext, size, modified
        case created, kind, permissions
        /// Stands in for the extension in a results tab, whose rows come from many folders.
        case folder
    }

    public var key: Key
    public var ascending: Bool

    public init(key: Key = .name, ascending: Bool = true) {
        self.key = key
        self.ascending = ascending
    }

    /// The same order for a results tab, whose rows have a folder column instead of an extension one.
    var forResults: FileSort { key == .ext ? FileSort(key: .folder, ascending: ascending) : self }
    var forFolders: FileSort { key == .folder ? FileSort(key: .ext, ascending: ascending) : self }

    /// Choosing the current key reverses it. A new key starts ascending.
    public func toggled(_ key: Key) -> FileSort {
        FileSort(key: key, ascending: key == self.key ? !ascending : true)
    }

    /// Folders always come first. `localizedStandardCompare` gives Finder's order: natural numbers,
    /// case-insensitive, and blind to Unicode normalization.
    public func sorted(_ entries: [FileEntry]) -> [FileEntry] {
        guard key == .kind else { return entries.sorted(by: precedes) }
        // Looked up once per row, rather than twice for every comparison.
        let kinds = entries.map(\.kind)
        return entries.indices.sorted { precedes(entries[$0], entries[$1], kinds: (kinds[$0], kinds[$1])) }.map { entries[$0] }
    }

    public func precedes(_ a: FileEntry, _ b: FileEntry) -> Bool {
        precedes(a, b, kinds: nil)
    }

    private func precedes(_ a: FileEntry, _ b: FileEntry, kinds: (String, String)?) -> Bool {
        if a.opensAsFolder != b.opensAsFolder { return a.opensAsFolder }
        let order = compare(a, b, kinds: kinds)
        if order == .orderedSame {
            return a.fileName.localizedStandardCompare(b.fileName) == .orderedAscending
        }
        return (order == .orderedAscending) == ascending
    }

    private func compare(_ a: FileEntry, _ b: FileEntry, kinds: (String, String)?) -> ComparisonResult {
        switch key {
        case .name: a.fileName.localizedStandardCompare(b.fileName)
        case .ext: a.ext.localizedStandardCompare(b.ext)
        case .folder: a.url.deletingLastPathComponent().path.localizedStandardCompare(b.url.deletingLastPathComponent().path)
        case .size: order(a.size ?? 0, b.size ?? 0)
        case .modified: order(a.modified ?? .distantPast, b.modified ?? .distantPast)
        case .created: order(a.created ?? .distantPast, b.created ?? .distantPast)
        case .kind: (kinds?.0 ?? a.kind).localizedStandardCompare(kinds?.1 ?? b.kind)
        case .permissions: order(a.permissions ?? 0, b.permissions ?? 0)
        }
    }

    private func order<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
    }
}
