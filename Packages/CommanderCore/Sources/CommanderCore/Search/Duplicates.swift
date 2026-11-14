import CryptoKit
import Darwin
import Foundation

/// Which group each duplicate is in, kept with its results tab.
public struct Duplicates: Sendable, Equatable {
    /// Each path's group. Groups are numbered from the one that would free the most.
    public private(set) var group: [String: Int]
    /// The space each group could free: one size for each copy beyond the first that isn't a clone of another.
    public private(set) var frees: [Int: Int64] = [:]
    /// Copies that share every block with another copy in their group, so trashing one frees nothing.
    public private(set) var clones: Set<String> = []
    /// Equal for files on one volume with one APFS clone ID.
    private let cloneKeys: [String: String]
    /// Each copy's size and date when it was compared, so one changed since is no longer taken for a duplicate.
    private let stamps: [String: Stamp]

    private struct Stamp: Equatable, Sendable {
        let size: Int64?
        let modified: Date?

        init(_ entry: FileEntry) {
            (size, modified) = (entry.size, entry.modified)
        }
    }

    init(group: [String: Int], cloneKeys: [String: String], found entries: [FileEntry]) {
        self.group = group
        self.cloneKeys = cloneKeys
        stamps = Dictionary(entries.map { ($0.url.path, Stamp($0)) }) { first, _ in first }
    }

    private init(group: [String: Int], cloneKeys: [String: String], stamps: [String: Stamp]) {
        self.group = group
        self.cloneKeys = cloneKeys
        self.stamps = stamps
    }

    public var total: Int64 { frees.values.reduce(0, +) }
    public var groupCount: Int { frees.count }

    /// What's left after files have gone or changed: a changed copy may no longer match, so it leaves its group,
    /// and a group down to one file isn't a duplicate any more, so it goes too.
    func kept(_ entries: [FileEntry]) -> (entries: [FileEntry], duplicates: Duplicates) {
        var members: [Int: [FileEntry]] = [:]
        for entry in entries where stamps[entry.url.path] == Stamp(entry) {
            if let number = group[entry.url.path] { members[number, default: []].append(entry) }
        }
        var next = Duplicates(group: [:], cloneKeys: cloneKeys, stamps: stamps)
        for (number, files) in members where files.count > 1 {
            var keys: [String: Int] = [:]
            for file in files { keys[cloneKeys[file.url.path] ?? file.url.path, default: 0] += 1 }
            for file in files {
                next.group[file.url.path] = number
                if let key = cloneKeys[file.url.path], keys[key, default: 0] > 1 { next.clones.insert(file.url.path) }
            }
            next.frees[number] = Int64(keys.count - 1) * (files[0].size ?? 0)
        }
        return (entries.filter { next.group[$0.url.path] != nil }, next)
    }

    /// Groups in order, and the tab's own order within each.
    func sorted(_ entries: [FileEntry], by sort: FileSort) -> [FileEntry] {
        entries.sorted { a, b in
            let (one, two) = (group[a.url.path] ?? .max, group[b.url.path] ?? .max)
            return one != two ? one < two : sort.precedes(a, b)
        }
    }

    /// The paths to mark so one copy of each group stays: the oldest, or with `keepNewest`, the newest.
    func extraCopies(in rows: [FileEntry], keepNewest: Bool) -> [String] {
        var members: [Int: [FileEntry]] = [:]
        for row in rows {
            if let number = group[row.url.path] { members[number, default: []].append(row) }
        }
        return members.values.flatMap { files -> [String] in
            guard files.count > 1 else { return [] }
            // Ties go to the shortest path, which is usually the copy that was there first.
            let kept = files.min { a, b in
                let (one, two) = (a.modified ?? .distantPast, b.modified ?? .distantPast)
                if one != two { return keepNewest ? one > two : one < two }
                return a.url.path.count < b.url.path.count
            }
            return files.filter { $0.url.path != kept?.url.path }.map(\.url.path)
        }
    }
}

/// Finds files with the same contents. Files are grouped by size, then by a hash of their first 64 KB, and
/// only then compared byte for byte, so most are never read in full. Hard links to one file count once.
public struct DuplicateFinder: Sendable {
    static let prefixSize = 64 * 1024

    public let roots: [URL]
    public let showHidden: Bool
    public let control: JobControl

    public init(roots: [URL], showHidden: Bool, control: JobControl = JobControl()) {
        self.roots = roots
        self.showHidden = showHidden
        self.control = control
    }

    private struct Found {
        let url: URL
        let device: dev_t
        let inode: ino_t
    }

    public func run() -> (entries: [FileEntry], duplicates: Duplicates, outcome: FindOutcome) {
        var outcome = FindOutcome()
        // shortcut: every file's path is held until the walk ends, which is a lot for a whole volume.
        // Keep only sizes seen once, as paths on disk, if that proves too much memory.
        var bySize: [Int64: [Found]] = [:]
        for root in roots where !control.isCancelled {
            walk(root, &outcome) { url, info in
                bySize[Int64(info.st_size), default: []].append(Found(url: url, device: info.st_dev, inode: info.st_ino))
            }
        }
        var groups: [[URL]] = []
        for found in bySize.values where found.count > 1 {
            guard !control.isCancelled else { break }
            var seen = Set<String>()
            // Hard links are one file under several names, so only the first name counts.
            let files = found.filter { seen.insert("\($0.device):\($0.inode)").inserted }.map(\.url)
            guard files.count > 1 else { continue }
            var byPrefix: [Data: [URL]] = [:]
            for file in files {
                guard let digest = Self.prefixDigest(file) else {
                    outcome.unreadable += 1
                    continue
                }
                byPrefix[digest, default: []].append(file)
            }
            for candidates in byPrefix.values where candidates.count > 1 {
                groups += sameContents(candidates, &outcome)
            }
        }
        guard !control.isCancelled else { return ([], Duplicates(group: [:], cloneKeys: [:], found: []), outcome) }
        var entries: [FileEntry] = []
        var cloneKeys: [String: String] = [:]
        var numbered: [(entries: [FileEntry], frees: Int64)] = []
        for urls in groups {
            let files = urls.compactMap(LocalSource.entry)
            guard files.count > 1 else { continue }
            for file in files {
                if let key = Self.cloneKey(file.url) { cloneKeys[file.url.path] = key }
            }
            let distinct = Set(files.map { cloneKeys[$0.url.path] ?? $0.url.path }).count
            numbered.append((files, Int64(distinct - 1) * (files[0].size ?? 0)))
        }
        var group: [String: Int] = [:]
        // The group that frees the most comes first, then the largest files.
        for (number, found) in numbered.sorted(by: { ($0.frees, $0.entries[0].size ?? 0) > ($1.frees, $1.entries[0].size ?? 0) }).enumerated() {
            for file in found.entries { group[file.url.path] = number }
            entries += found.entries
        }
        let kept = Duplicates(group: group, cloneKeys: cloneKeys, found: entries).kept(entries)
        return (kept.entries, kept.duplicates, outcome)
    }

    /// Splits files that start alike into sets that are alike to the last byte, comparing one against the rest
    /// at a time. Most sets are all copies, which one pass settles. Many left after that pass differ only near
    /// their ends, and further passes would read them again and again, so they're sorted by a hash of each whole
    /// file first, which reads each once. Files with matching hashes are still compared byte for byte.
    private func sameContents(_ files: [URL], _ outcome: inout FindOutcome) -> [[URL]] {
        let (first, rest) = split(files, &outcome)
        var sets = first.count > 1 ? [first] : []
        for var group in rest.count > 8 ? hashed(rest, &outcome) : [rest] {
            while group.count > 1, !control.isCancelled {
                let (same, different) = split(group, &outcome)
                if same.count > 1 { sets.append(same) }
                group = different
            }
        }
        return sets
    }

    /// The first file with every file that matches it, and the files that don't.
    private func split(_ files: [URL], _ outcome: inout FindOutcome) -> (same: [URL], different: [URL]) {
        guard let first = files.first else { return ([], []) }
        var same = [first]
        var different: [URL] = []
        for other in files.dropFirst() where !control.isCancelled {
            switch try? TreeComparer.sameBytes(first, other, control: control) {
            case true?: same.append(other)
            case false?: different.append(other)
            case nil: outcome.unreadable += 1
            }
        }
        return (same, different)
    }

    private func hashed(_ files: [URL], _ outcome: inout FindOutcome) -> [[URL]] {
        var byHash: [String: [URL]] = [:]
        for file in files where !control.isCancelled {
            guard let hash = Checksum.sha256(file, control: control) else {
                outcome.unreadable += 1
                continue
            }
            byHash[hash, default: []].append(file)
        }
        return byHash.values.filter { $0.count > 1 }
    }

    /// Walks with Find's rules: hidden files as the panel shows them, packages closed, other volumes and the
    /// sealed system left out. Only regular files with something in them are handed on.
    private func walk(_ root: URL, _ outcome: inout FindOutcome, found: (URL, stat) -> Void) {
        var unreadable = 0
        let keys = Array(FileFinder.keys)
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in
            unreadable += 1
            return true
        }) else { return }
        var going = true
        while going {
            going = autoreleasepool {
                guard !control.isCancelled, let url = walker.nextObject() as? URL else { return false }
                guard let values = try? url.resourceValues(forKeys: FileFinder.keys) else { return true }
                let isFolder = values.isDirectory == true
                if FileFinder.isSkipped(url, values, showHidden: showHidden) || values.isPackage == true {
                    // Only ever for a folder: after a file, the enumerator skips the next folder's contents instead.
                    if isFolder { walker.skipDescendants() }
                    return true
                }
                guard values.isRegularFile == true else { return true }
                var info = stat()
                // An empty file matches every other empty file, and a placeholder would download if read.
                guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, !FileFinder.isPlaceholder(info) else { return true }
                found(url, info)
                return true
            }
        }
        outcome.unreadable += unreadable
    }

    static func prefixDigest(_ url: URL) -> Data? {
        let file = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var buffer = [UInt8](repeating: 0, count: prefixSize)
        var filled = 0
        while filled < prefixSize {
            let count = buffer.withUnsafeMutableBytes { read(file, $0.baseAddress! + filled, prefixSize - filled) }
            guard count >= 0 else { return nil }
            if count == 0 { break }
            filled += count
        }
        return Data(SHA256.hash(data: buffer[..<filled]))
    }

    /// The volume and APFS clone ID. Two files with the same one share every block: the spike found an
    /// unchanged clone keeps its original's ID, and writing to either side gives that side a new one.
    static func cloneKey(_ url: URL) -> String? {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_DEVID)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_CLONEID)
        var buffer = [UInt8](repeating: 0, count: 128)
        guard getattrlist(url.path, &list, &buffer, buffer.count, UInt32(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED)) == 0 else { return nil }
        return buffer.withUnsafeBytes { raw -> String? in
            var offset = MemoryLayout<UInt32>.size
            let returned = raw.loadUnaligned(fromByteOffset: offset, as: attribute_set_t.self)
            offset += MemoryLayout<attribute_set_t>.size
            guard returned.commonattr & attrgroup_t(ATTR_CMN_DEVID) != 0, returned.forkattr & attrgroup_t(ATTR_CMNEXT_CLONEID) != 0 else { return nil }
            let device = raw.loadUnaligned(fromByteOffset: offset, as: dev_t.self)
            offset += MemoryLayout<dev_t>.size
            let clone = raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            return clone == 0 ? nil : "\(device):\(clone)"
        }
    }
}
