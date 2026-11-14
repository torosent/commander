import CryptoKit
import Darwin
import Foundation

public enum Checksum {
    /// The hashes a checksum file can hold, told apart by length.
    enum Kind: CaseIterable {
        case md5, sha1, sha256, sha512

        /// Hex digits in one of these hashes.
        var length: Int {
            switch self {
            case .md5: 32
            case .sha1: 40
            case .sha256: 64
            case .sha512: 128
            }
        }

        init?(length: Int) {
            guard let kind = Self.allCases.first(where: { $0.length == length }) else { return nil }
            self = kind
        }
    }

    /// A file's SHA-256 in lowercase hex.
    static func sha256(_ url: URL, control: JobControl) -> String? {
        digest(url, .sha256, control: control)
    }

    /// A file's hash in lowercase hex, read a block at a time so any size works. Nil if it can't be read,
    /// is in iCloud only, or `control` stops it.
    static func digest(_ url: URL, _ kind: Kind, control: JobControl) -> String? {
        switch kind {
        case .md5: hash(url, Insecure.MD5(), control: control)
        case .sha1: hash(url, Insecure.SHA1(), control: control)
        case .sha256: hash(url, SHA256(), control: control)
        case .sha512: hash(url, SHA512(), control: control)
        }
    }

    private static func hash<H: HashFunction>(_ url: URL, _ start: H, control: JobControl) -> String? {
        // A link is read through, as only reading happens here.
        let file = open(url.path, O_RDONLY | O_NONBLOCK)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var info = stat()
        // Reading a placeholder would download it, and a pipe has no end.
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, !FileFinder.isPlaceholder(info) else { return nil }
        var hasher = start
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

    /// One line of a checksum file: `hash  name` as shasum and md5sum write it, with `*` before a name
    /// read in binary mode, or `SHA256 (name) = hash` as BSD tools do.
    static func entry(_ line: String) -> (hash: String, name: String)? {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !text.hasPrefix("#") else { return nil }
        if let open = text.firstIndex(of: "("), let close = text.range(of: ") = ", options: .backwards), open < close.lowerBound {
            let hash = String(text[close.upperBound...]).trimmingCharacters(in: .whitespaces)
            return (hash.lowercased(), String(text[text.index(after: open)..<close.lowerBound]))
        }
        guard let space = text.firstIndex(where: { $0 == " " || $0 == "\t" }) else { return nil }
        var name = text[space...].drop { $0 == " " || $0 == "\t" }
        if name.hasPrefix("*") { name = name.dropFirst() }
        return (String(text[..<space]).lowercased(), String(name))
    }

    /// Checks every file a checksum file lists against the files beside it. A name can't lead out of that folder.
    static func verify(_ list: URL, control: JobControl) -> String {
        // A checksum file is small, and anything else on the cursor shouldn't be read whole into memory.
        let size = (try? list.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= 16 * 1024 * 1024 else { return "\(list.lastPathComponent) is too large to be a checksum file.\n" }
        guard let text = try? String(contentsOf: list, encoding: .utf8) else { return "\(list.lastPathComponent) can't be read as text.\n" }
        let folder = list.deletingLastPathComponent()
        var lines: [String] = []
        var counts = (ok: 0, failed: 0, missing: 0)
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            guard !control.isCancelled else { break }
            guard let (hash, name) = entry(line) else { continue }
            guard hash.allSatisfy(\.isHexDigit), let kind = Kind(length: hash.count) else { continue }
            guard let parts = ArchivePath.safe(name), !parts.isEmpty else {
                lines.append("BLOCKED  \(name)  (it leads outside this folder)")
                counts.failed += 1
                continue
            }
            let file = parts.reduce(folder) { $0.appending(path: $1) }
            guard FileNames.exists(file) else {
                lines.append("MISSING  \(name)")
                counts.missing += 1
                continue
            }
            guard let found = digest(file, kind, control: control) else {
                if control.isCancelled { break }
                lines.append("FAILED   \(name)  (it can't be read)")
                counts.failed += 1
                continue
            }
            if found == hash {
                lines.append("OK       \(name)")
                counts.ok += 1
            } else {
                lines.append("FAILED   \(name)")
                counts.failed += 1
            }
        }
        guard counts.ok + counts.failed + counts.missing > 0 else { return "No checksums were found in \(list.lastPathComponent).\n" }
        let summary = "\(counts.ok) OK, \(counts.failed) failed, \(counts.missing) missing"
        return ([summary, ""] + lines).joined(separator: "\n") + "\n"
    }
}
