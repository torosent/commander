import Darwin
import Foundation

/// Dates to set. Nil leaves that date as it is.
public struct NewDates: Equatable, Sendable {
    public var created: Date?
    public var modified: Date?

    public init(created: Date? = nil, modified: Date? = nil) {
        self.created = created
        self.modified = modified
    }

    public var isEmpty: Bool { created == nil && modified == nil }
}

/// One item's dates before and after, so either can be put back.
public struct DateChange: Sendable {
    public let url: URL
    public let old: NewDates
    public let new: NewDates
}

/// The dates being typed in the status bar for Set Dates. A blank field leaves that date alone.
public struct DateDraft: Equatable, Sendable {
    public var created: String
    public var modified: String
    /// Shown in the empty fields, as a date to start from. Never set unless typed.
    public var hint: String

    public init(created: String = "", modified: String = "", hint: String = "") {
        self.created = created
        self.modified = modified
        self.hint = hint
    }
}

/// Reads and sets an item's own created and modified dates. A link's own dates, never its target's.
public enum FileDates {
    static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = format
        return formatter
    }

    // Made once, since making one is slow. DateFormatter is safe to share between threads.
    private nonisolated(unsafe) static let shown = formatter("yyyy-MM-dd HH:mm")
    private nonisolated(unsafe) static let typed = ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"].map(formatter)

    /// The form dates are typed in, which sorts and reads the same everywhere.
    public static func format(_ date: Date) -> String {
        shown.string(from: date)
    }

    /// A typed date, with or without the time and seconds, in this Mac's time zone.
    public static func parse(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return typed.lazy.compactMap { $0.date(from: trimmed) }.first
    }

    public static func read(_ url: URL) throws(OperationError) -> NewDates {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_CRTIME) | attrgroup_t(ATTR_CMN_MODTIME)
        // A length, then the two times in the order of their bits.
        var buffer = [UInt8](repeating: 0, count: 4 + 2 * MemoryLayout<timespec>.size)
        guard getattrlist(url.path, &list, &buffer, buffer.count, UInt32(FSOPT_NOFOLLOW)) == 0 else { throw .system(errno) }
        return buffer.withUnsafeBytes { raw in
            let created = raw.loadUnaligned(fromByteOffset: 4, as: timespec.self)
            let modified = raw.loadUnaligned(fromByteOffset: 4 + MemoryLayout<timespec>.size, as: timespec.self)
            return NewDates(created: date(created), modified: date(modified))
        }
    }

    /// Sets the dates given and leaves the others. A locked item is refused, as the system refuses it.
    public static func set(_ dates: NewDates, at url: URL) throws(OperationError) {
        guard !dates.isEmpty else { return }
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        var times: [timespec] = []
        if let created = dates.created {
            list.commonattr |= attrgroup_t(ATTR_CMN_CRTIME)
            times.append(timespec(created))
        }
        if let modified = dates.modified {
            list.commonattr |= attrgroup_t(ATTR_CMN_MODTIME)
            times.append(timespec(modified))
        }
        let result = times.withUnsafeMutableBytes { setattrlist(url.path, &list, $0.baseAddress, $0.count, UInt32(FSOPT_NOFOLLOW)) }
        guard result == 0 else {
            let code = errno
            // EPERM also means someone else owns it, so only the flags can say it's locked.
            var info = stat()
            if code == EPERM, lstat(url.path, &info) == 0, info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) != 0 {
                throw .unsupported("It's locked, so its dates can't be changed.")
            }
            throw .system(code)
        }
    }

    private static func date(_ time: timespec) -> Date {
        Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000)
    }
}

private extension timespec {
    init(_ date: Date) {
        let seconds = date.timeIntervalSince1970.rounded(.down)
        self.init(tv_sec: Int(seconds), tv_nsec: Int((date.timeIntervalSince1970 - seconds) * 1_000_000_000))
    }
}
