import CryptoKit
import Darwin
import Foundation

public enum Checksum {
    /// A file's SHA-256 in lowercase hex, read a block at a time so any size works. Nil if it can't be read,
    /// is in iCloud only, or `control` stops it.
    static func sha256(_ url: URL, control: JobControl) -> String? {
        // A link is read through, as only reading happens here.
        let file = open(url.path, O_RDONLY | O_NONBLOCK)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var info = stat()
        // Reading a placeholder would download it, and a pipe has no end.
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, !FileFinder.isPlaceholder(info) else { return nil }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        while !control.isCancelled {
            let count = read(file, &buffer, buffer.count)
            guard count >= 0 else { return nil }
            if count == 0 { return hasher.finalize().map { String(format: "%02x", $0) }.joined() }
            buffer.withUnsafeBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<count])) }
        }
        return nil
    }

    /// Lines as `shasum -a 256` writes them, so the output can be checked with `shasum -c`.
    static func report(_ urls: [URL], control: JobControl) -> String {
        urls.map { url in
            if let hash = sha256(url, control: control) { return "\(hash)  \(url.lastPathComponent)" }
            return control.isCancelled ? "" : "# \(url.lastPathComponent) can't be read"
        }.filter { !$0.isEmpty }.joined(separator: "\n") + "\n"
    }
}
