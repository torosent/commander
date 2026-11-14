import Darwin
import Foundation
import Observation

/// Whether an iCloud file is on this Mac.
public enum CloudState: Hashable, Sendable {
    case downloaded
    /// Only a placeholder is here, and opening it would download it.
    case inCloud
    case downloading
}

/// What Get Info shows about one item. Read at once, apart from a folder's size, which is measured after.
public struct FileInfo: Sendable {
    public let url: URL
    public let kind: String
    public let size: Int64?
    public let sizeOnDisk: Int64?
    public let created: Date?
    public let modified: Date?
    public let owner: String
    public let group: String
    /// The permission bits, without the file type.
    public let permissions: UInt16
    public let tags: [String]
    public let isFolder: Bool
    public let linkTarget: String?
    public let cloud: CloudState?
    public let isLocked: Bool

    public static func read(_ url: URL) -> FileInfo? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        let keys: Set<URLResourceKey> = [
            .localizedTypeDescriptionKey, .creationDateKey, .totalFileAllocatedSizeKey,
            .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey,
        ]
        // Fresh, because a URL keeps what it read last, and this runs again after each change.
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let values = try? fresh.resourceValues(forKeys: keys)
        // On its own, because asked with the iCloud keys it comes back empty.
        let tags = (try? fresh.resourceValues(forKeys: [.tagNamesKey]))?.tagNames
        let type = info.st_mode & S_IFMT
        let isFolder = type == S_IFDIR
        return FileInfo(
            url: url,
            kind: values?.localizedTypeDescription ?? (isFolder ? "Folder" : "File"),
            size: isFolder ? nil : Int64(info.st_size),
            sizeOnDisk: isFolder ? nil : values?.totalFileAllocatedSize.map(Int64.init),
            created: values?.creationDate,
            modified: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000),
            owner: getpwuid(info.st_uid).flatMap { $0.pointee.pw_name.map { String(cString: $0) } } ?? "\(info.st_uid)",
            group: getgrgid(info.st_gid).flatMap { $0.pointee.gr_name.map { String(cString: $0) } } ?? "\(info.st_gid)",
            permissions: UInt16(info.st_mode & 0o7777),
            tags: tags ?? [],
            isFolder: isFolder,
            linkTarget: type == S_IFLNK ? try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) : nil,
            cloud: values?.isUbiquitousItem == true ? CloudState(values) : nil,
            isLocked: info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) != 0
        )
    }

    /// The permissions as `ls -l` writes them, such as `rwxr-xr-x`.
    public var symbolic: String { Self.symbolic(permissions) }

    public static func symbolic(_ mode: UInt16) -> String {
        let letters = Array("rwxrwxrwx")
        return String((0..<9).map { mode & (0o400 >> UInt16($0)) != 0 ? letters[$0] : "-" })
    }

    /// The permissions as three octal digits, or four when a special bit is set.
    public var octal: String { String(permissions, radix: 8).leftPadded(to: permissions > 0o777 ? 4 : 3) }

    /// A typed mode such as `755` or `0644`, or nil if it isn't one.
    public static func mode(from text: String) -> UInt16? {
        let digits = text.trimmingCharacters(in: .whitespaces)
        guard (3...4).contains(digits.count), let mode = UInt16(digits, radix: 8), mode <= 0o7777 else { return nil }
        return mode
    }

    /// Sets the permission bits. A link's own bits mean nothing on macOS, so links are refused.
    public static func setPermissions(_ mode: UInt16, at url: URL) throws(OperationError) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw .system(errno) }
        guard info.st_mode & S_IFMT != S_IFLNK else { throw .unsupported("A link's permissions can't be changed. Change the item it points to.") }
        guard chmod(url.path, mode_t(mode)) == 0 else { throw .system(errno) }
    }

    /// Replaces the Finder tags. Blank and repeated names are dropped.
    public static func setTags(_ tags: [String], at url: URL) throws(OperationError) {
        var seen = Set<String>()
        let clean = tags.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        do {
            try (url as NSURL).setResourceValue(clean, forKey: .tagNamesKey)
        } catch {
            throw .unsupported(error.localizedDescription)
        }
    }

    /// A folder's size, its space on disk and how many items it holds. Links aren't followed.
    public static func measure(_ url: URL, control: JobControl) -> (size: Int64, onDisk: Int64, count: Int)? {
        let keys: [URLResourceKey] = [.fileSizeKey, .totalFileAllocatedSizeKey]
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return nil }
        var (size, onDisk, count): (Int64, Int64, Int) = (0, 0, 0)
        for case let file as URL in walker {
            if control.isCancelled { return nil }
            let values = try? file.resourceValues(forKeys: Set(keys))
            size += Int64(values?.fileSize ?? 0)
            onDisk += Int64(values?.totalFileAllocatedSize ?? 0)
            count += 1
        }
        return (size, onDisk, count)
    }
}

extension CloudState {
    init(_ values: URLResourceValues?) {
        if values?.ubiquitousItemIsDownloading == true {
            self = .downloading
        } else if values?.ubiquitousItemDownloadingStatus == .current || values?.ubiquitousItemDownloadingStatus == .downloaded {
            self = .downloaded
        } else {
            self = .inCloud
        }
    }
}

extension String {
    fileprivate func leftPadded(to length: Int) -> String {
        String(repeating: "0", count: max(length - count, 0)) + self
    }
}

/// The Get Info card. It edits permissions and tags straight away, as Finder's does.
@MainActor
@Observable
public final class InfoSession {
    public private(set) var info: FileInfo
    /// For a folder, filled in once measured.
    public private(set) var folderTotals: (size: Int64, onDisk: Int64, count: Int)?
    public private(set) var isMeasuring = false
    public private(set) var problem: String?
    @ObservationIgnored private let control = JobControl()

    init(_ info: FileInfo) {
        self.info = info
        guard info.isFolder else { return }
        isMeasuring = true
        let (url, control) = (info.url, control)
        Task {
            let totals = await Task.detached(priority: .userInitiated) { FileInfo.measure(url, control: control) }.value
            isMeasuring = false
            folderTotals = totals
        }
    }

    func stop() {
        control.cancel()
    }

    /// Takes a typed octal mode, or a mode with one bit flipped from the checkboxes.
    public func setPermissions(_ mode: UInt16) {
        apply { url throws(OperationError) in try FileInfo.setPermissions(mode, at: url) }
    }

    public func setPermissions(typed text: String) {
        guard let mode = FileInfo.mode(from: text) else { return problem = "Type the permissions as three octal digits, like 644." }
        setPermissions(mode)
    }

    /// Changes the dates given, and returns what they were so the change can be undone.
    func setDates(_ dates: NewDates) -> DateChange? {
        var change: DateChange?
        apply { url throws(OperationError) in
            let old = try FileDates.read(url)
            try FileDates.set(dates, at: url)
            let before = NewDates(created: dates.created == nil ? nil : old.created, modified: dates.modified == nil ? nil : old.modified)
            change = DateChange(url: url, old: before, new: dates)
        }
        return change
    }

    func report(_ text: String) {
        problem = text
    }

    /// Tags typed as a comma-separated list.
    public func setTags(typed text: String) {
        let tags = text.split(separator: ",").map(String.init)
        apply { url throws(OperationError) in try FileInfo.setTags(tags, at: url) }
    }

    private func apply(_ change: (URL) throws(OperationError) -> Void) {
        do throws(OperationError) {
            try change(info.url)
            problem = nil
        } catch {
            problem = error.message
        }
        if let fresh = FileInfo.read(info.url) { info = fresh }
    }

    /// Waits for a folder to be measured. Used by tests.
    public func measured() async {
        while isMeasuring { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

/// Downloading iCloud files, and taking the local copy away again.
public enum CloudFiles {
    /// Why the local copy can't go, if it can't. Only what iCloud already holds may be evicted,
    /// and in a folder that means every file in it.
    static func evictionProblem(_ url: URL) -> String? {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemHasUnresolvedConflictsKey, .isDirectoryKey]
        func problem(_ url: URL) -> String? {
            guard let values = try? url.resourceValues(forKeys: keys), values.isUbiquitousItem == true else {
                return "\(url.lastPathComponent) isn't in iCloud."
            }
            if values.ubiquitousItemHasUnresolvedConflicts == true { return "\(url.lastPathComponent) has unresolved iCloud conflicts." }
            if values.isDirectory != true, values.ubiquitousItemIsUploaded != true { return "\(url.lastPathComponent) hasn't finished uploading." }
            return nil
        }
        if let found = problem(url) { return found }
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
              let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return nil }
        for case let file as URL in walk {
            if let found = problem(file) { return found }
        }
        return nil
    }

    /// Returns what went wrong, one line per item.
    static func download(_ urls: [URL]) -> [String] {
        urls.compactMap { url in
            do {
                try FileManager.default.startDownloadingUbiquitousItem(at: url)
                return nil
            } catch {
                return "\(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
    }

    static func evict(_ urls: [URL]) -> [String] {
        urls.compactMap { url in
            if let problem = evictionProblem(url) { return problem }
            do {
                try FileManager.default.evictUbiquitousItem(at: url)
                return nil
            } catch {
                return "\(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
    }
}
