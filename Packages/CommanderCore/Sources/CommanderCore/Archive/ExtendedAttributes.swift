import Darwin
import Foundation

/// A file's extended attributes, the resource fork among them, read and written without following links.
enum ExtendedAttributes {
    /// Set by the system itself, which refuses to let anyone else write it.
    private static let systemOwned: Set<String> = ["com.apple.provenance"]

    static func read(_ url: URL) -> [(name: String, value: [UInt8])] {
        let size = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return [] }
        var names = [CChar](repeating: 0, count: size)
        guard listxattr(url.path, &names, size, XATTR_NOFOLLOW) == size else { return [] }
        return names.split(separator: 0).compactMap { raw in
            let name = String(decoding: raw.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard !systemOwned.contains(name) else { return nil }
            let length = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard length >= 0 else { return nil }
            var value = [UInt8](repeating: 0, count: length)
            guard length == 0 || getxattr(url.path, name, &value, length, 0, XATTR_NOFOLLOW) == length else { return nil }
            return (name, value)
        }
    }

    /// Returns false if any couldn't be written.
    @discardableResult
    static func write(_ attributes: [(name: String, value: [UInt8])], to url: URL) -> Bool {
        var isWritten = true
        for (name, value) in attributes where !systemOwned.contains(name) {
            if setxattr(url.path, name, value, value.count, 0, XATTR_NOFOLLOW) != 0 { isWritten = false }
        }
        return isWritten
    }

    /// The AppleDouble form Archive Utility keeps in `__MACOSX` beside a ZIP's files, or nil if there's nothing to keep.
    static func appleDouble(of url: URL) -> [UInt8]? {
        guard !read(url).isEmpty else { return nil }
        let packed = FileManager.default.temporaryDirectory.appending(path: "commander-pack-\(UUID().uuidString)")
        defer { unlink(packed.path) }
        guard copyfile(url.path, packed.path, nil, copyfile_flags_t(COPYFILE_PACK | COPYFILE_XATTR | COPYFILE_NOFOLLOW)) == 0 else { return nil }
        return (try? Data(contentsOf: packed)).map(Array.init)
    }

    /// Puts AppleDouble data back onto a file or folder. A link is left alone, since unpacking would go through it.
    @discardableResult
    static func unpack(_ data: [UInt8], onto url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { return false }
        let packed = FileManager.default.temporaryDirectory.appending(path: "commander-unpack-\(UUID().uuidString)")
        defer { unlink(packed.path) }
        guard FileManager.default.createFile(atPath: packed.path, contents: Data(data)) else { return false }
        return copyfile(packed.path, url.path, nil, copyfile_flags_t(COPYFILE_UNPACK | COPYFILE_XATTR | COPYFILE_NOFOLLOW)) == 0
    }
}
