import CArchive
import Darwin
import Foundation
import os

public enum ArchiveError: Error, Equatable, Sendable {
    case unreadable(String)
    case passwordProtected
    case wrongPassword
    case cancelled

    public var message: String {
        switch self {
        case .unreadable(let detail): "This archive can't be read: \(detail)"
        case .passwordProtected: "This archive is password-protected. Press ⌥⌘P to enter its password."
        case .wrongPassword: "That password is wrong. Press ⌥⌘P to enter it again."
        case .cancelled: "Stopped."
        }
    }
}

/// Passwords typed for archives, by path. Only in memory, so they go when the app quits.
public enum ArchivePasswords {
    private static let store = OSAllocatedUnfairLock(initialState: [String: String]())

    /// By real path, so /tmp and /private/tmp are one archive.
    private static func key(_ archive: URL) -> String {
        FileNames.realPath(archive) ?? archive.standardizedFileURL.path
    }

    public static func set(_ password: String, for archive: URL) {
        let key = key(archive)
        store.withLock { $0[key] = password }
    }

    static func password(for archive: URL) -> String? {
        let key = key(archive)
        return store.withLock { $0[key] }
    }

    static func forget(_ archive: URL) {
        let key = key(archive)
        store.withLock { $0[key] = nil }
    }
}

/// Walks an archive's entries in order. Nothing here trusts the archive: callers get raw paths and
/// must pass them through `ArchivePath.safe` before using them.
final class ArchiveReader {
    enum Kind: Equatable {
        case file, folder, other
        case link(String)
        case hardLink(String)
    }

    struct Header {
        let path: String
        let kind: Kind
        let size: Int64?
        let modified: Date?
        let permissions: UInt16
        let isEncrypted: Bool
        /// Extended attributes a TAR stored, the resource fork among them.
        var attributes: [(name: String, value: [UInt8])] = []
        /// A ZIP's `__MACOSX` entry for this one, which the library matches up, in AppleDouble form.
        var appleDouble: [UInt8]?
    }

    private let handle: OpaquePointer
    private let singleName: String?

    init(_ url: URL) throws(ArchiveError) {
        guard let handle = archive_read_new() else { throw .unreadable("out of memory") }
        self.handle = handle
        singleName = ArchivePath.isSingleFile(url.lastPathComponent) ? ArchivePath.stem(url.lastPathComponent) : nil
        archive_read_support_filter_all(handle)
        if singleName == nil {
            archive_read_support_format_all(handle)
        } else {
            archive_read_support_format_raw(handle)
        }
        hasPassword = ArchivePasswords.password(for: url).map { archive_read_add_passphrase(handle, $0) == ARCHIVE_OK } ?? false
        guard archive_read_open_filename(handle, url.path, 64 * 1024) == ARCHIVE_OK else { throw problem() }
    }

    /// Whether a typed password was handed to the library, so a failure to decrypt means it's wrong.
    let hasPassword: Bool

    deinit {
        archive_read_free(handle)
    }

    private func problem() -> ArchiveError {
        let text = archive_error_string(handle).map { String(cString: $0) } ?? "unknown error"
        let lower = text.lowercased()
        // Encryption the library can't undo says so, and no password would help.
        if lower.contains("unsupported") || lower.contains("not supported") { return .unreadable(text) }
        if lower.contains("incorrect passphrase") || hasPassword && (lower.contains("passphrase") || lower.contains("decrypt")) {
            return .wrongPassword
        }
        return lower.contains("passphrase") || lower.contains("encrypted") ? .passwordProtected : .unreadable(text)
    }

    /// How far through the file reading has got, for progress.
    var bytesRead: Int64 { archive_filter_bytes(handle, -1) }

    func next() throws(ArchiveError) -> Header? {
        var entry: OpaquePointer?
        var status = archive_read_next_header(handle, &entry)
        while status == ARCHIVE_RETRY { status = archive_read_next_header(handle, &entry) }
        if status == ARCHIVE_EOF { return nil }
        guard status == ARCHIVE_OK || status == ARCHIVE_WARN, let entry else { throw problem() }

        let type = Int32(archive_entry_filetype(entry))
        let kind: Kind
        if let hardLink = archive_entry_hardlink(entry) {
            kind = .hardLink(Self.text(hardLink))
        } else if type == AE_IFREG || type == 0 {
            // Old tools leave the type out. It's written as a plain file, so this can't make anything special.
            kind = .file
        } else if type == AE_IFDIR {
            kind = .folder
        } else if type == AE_IFLNK {
            kind = .link(Self.text(archive_entry_symlink_utf8(entry) ?? archive_entry_symlink(entry)))
        } else {
            kind = .other
        }
        let time = archive_entry_mtime(entry)
        var attributes: [(name: String, value: [UInt8])] = []
        if archive_entry_xattr_reset(entry) > 0 {
            var name: UnsafePointer<CChar>?
            var value: UnsafeRawPointer?
            var size = 0
            while archive_entry_xattr_next(entry, &name, &value, &size) == ARCHIVE_OK, let name {
                attributes.append((String(cString: name), value.map { Array(UnsafeRawBufferPointer(start: $0, count: size)) } ?? []))
            }
        }
        var doubleSize = 0
        let double = archive_entry_mac_metadata(entry, &doubleSize).map { Array(UnsafeRawBufferPointer(start: $0, count: doubleSize)) }
        return Header(
            path: singleName ?? Self.text(archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry)),
            kind: kind,
            size: archive_entry_size_is_set(entry) != 0 ? archive_entry_size(entry) : nil,
            modified: time > 0 ? Date(timeIntervalSince1970: TimeInterval(time)) : nil,
            permissions: UInt16(archive_entry_perm(entry)),
            isEncrypted: archive_entry_is_encrypted(entry) != 0,
            attributes: attributes,
            appleDouble: double
        )
    }

    /// Repairs names that aren't valid UTF-8, which old archives often have.
    private static func text(_ pointer: UnsafePointer<CChar>?) -> String {
        pointer.map { String(cString: $0) } ?? ""
    }

    /// Passes the current entry's data along a block at a time, with each block's place in the file.
    func readData(_ write: (UnsafeRawBufferPointer, Int64) throws(OperationError) -> Void) throws(OperationError) {
        while true {
            var block: UnsafeRawPointer?
            var size = 0
            var offset: Int64 = 0
            let status = archive_read_data_block(handle, &block, &size, &offset)
            if status == ARCHIVE_EOF { return }
            if status == ARCHIVE_RETRY { continue }
            guard status == ARCHIVE_OK || status == ARCHIVE_WARN else {
                throw .unsupported(problem().message)
            }
            if size > 0 { try write(UnsafeRawBufferPointer(start: block, count: size), offset) }
        }
    }
}
