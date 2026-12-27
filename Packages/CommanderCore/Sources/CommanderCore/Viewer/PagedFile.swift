import Darwin
import Foundation

public enum ViewerError: Error, Equatable, Sendable {
    case unreadable(Int32)
    case notAFile
    case notDownloaded
}

/// Reads a file of any size a window at a time. Nothing scans the whole file, so a multi-GB log opens
/// at once. Plain reads rather than a memory map, because a mapped file that shrinks or whose volume
/// goes away kills the process, and logs get rotated while they're being read.
public final class PagedFile: Sendable {
    public struct Row: Equatable, Sendable {
        public let offset: Int64
        public let text: String
        /// Where the row after this one starts.
        public let next: Int64
    }

    private static let tabWidth = 4
    /// How far back to look for the start of a line. Longer lines are entered part-way through.
    private static let lineSearch: Int64 = 64 * 1024
    /// A jump further than this into a line stays where it landed rather than going back to the line's start.
    private static let snapLimit: Int64 = 4 * 1024

    private let descriptor: Int32

    public init(_ url: URL) throws(ViewerError) {
        // Non-blocking, because opening a pipe would otherwise wait for a writer forever.
        descriptor = open(url.path, O_RDONLY | O_NONBLOCK)
        guard descriptor >= 0 else { throw .unreadable(errno) }
        var info = stat()
        // No closing on the way out: `deinit` still runs, and closing twice could close another thread's file.
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw .notAFile }
        // Reading a cloud placeholder downloads it, and a moving cursor shouldn't fetch every file it passes.
        if info.st_flags & UInt32(SF_DATALESS) != 0 { throw .notDownloaded }
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    /// Asked each time, so a growing log shows its new lines.
    public var size: Int64 {
        var info = stat()
        return fstat(descriptor, &info) == 0 ? Int64(info.st_size) : 0
    }

    private func bytes(at offset: Int64, count: Int) -> [UInt8] {
        guard count > 0 else { return [] }
        return [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
            filled = max(pread(descriptor, buffer.baseAddress, count, off_t(offset)), 0)
        }
    }

    /// A NUL, or text that isn't UTF-8, in the first few KB.
    public var looksBinary: Bool {
        var sample = bytes(at: 0, count: 8 * 1024)
        if sample.contains(0) { return true }
        // A character cut off by the end of the sample doesn't count.
        if sample.count == 8 * 1024 {
            while let last = sample.last, last & 0x80 != 0 { sample.removeLast() }
        }
        return String(validating: sample, as: UTF8.self) == nil
    }

    // MARK: Text

    /// Read from the same descriptor as the paged view, even if the path was replaced.
    func previewText(size: Int64) -> String? {
        guard size > 0, size <= ViewerPreview.inputLimit else { return nil }
        let data = bytes(at: 0, count: Int(size))
        guard data.count == size, self.size == size, !data.contains(0) else { return nil }
        return String(validating: data, as: UTF8.self)
    }

    /// Rows starting at `offset`, wrapped at `columns`.
    public func rows(from offset: Int64, count: Int, columns: Int) -> [Row] {
        let window = bytes(at: offset, count: count * (columns * 4 + 1))
        var rows: [Row] = []
        var start = 0
        while rows.count < count, start < window.count {
            var index = start
            var width = 0
            while index < window.count, window[index] != 0x0A {
                // Continuation bytes take no width, so a wrap never lands inside a character.
                let needed = window[index] & 0xC0 == 0x80 ? 0 : window[index] == 0x09 ? Self.tabWidth : 1
                if width + needed > columns, width > 0 { break }
                width += needed
                index += 1
            }
            let next = index < window.count && window[index] == 0x0A ? index + 1 : index
            rows.append(Row(offset: offset + Int64(start), text: Self.display(window[start..<index]), next: offset + Int64(next)))
            start = next
        }
        return rows
    }

    /// How many columns the bytes from `start` to `end` take when drawn, for marking a match.
    public static func displayWidth(_ file: PagedFile, from start: Int64, to end: Int64) -> Int {
        guard end > start else { return 0 }
        return display(file.bytes(at: start, count: Int(end - start))[...]).count
    }

    private static func display(_ bytes: ArraySlice<UInt8>) -> String {
        let text = String(decoding: bytes, as: UTF8.self)
        guard bytes.contains(where: { $0 < 0x20 }) else { return text }
        var shown = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\t": shown += String(repeating: " ", count: tabWidth)
            case "\r": continue
            case _ where scalar.value < 0x20: shown += "·"
            default: shown.unicodeScalars.append(scalar)
            }
        }
        return shown
    }

    /// Where the row `count` rows above `offset` starts.
    public func start(rowsBefore offset: Int64, count: Int, columns: Int) -> Int64 {
        var starts: [Int64] = []
        var end = min(offset, size)
        while starts.count < count, end > 0 {
            let line = lineStart(before: end)
            let span = Int((end - line) / Int64(columns)) * 4 + 2
            starts = rows(from: line, count: span, columns: columns).map(\.offset).filter { $0 < end } + starts
            end = line
        }
        return starts.suffix(count).first ?? 0
    }

    /// The nearest row start at or before `offset`, for jumping by the scroller.
    public func rowStart(near offset: Int64) -> Int64 {
        guard offset > 0 else { return 0 }
        let target = min(offset, size - 1)
        let line = lineStart(before: target + 1)
        if target - line <= Self.snapLimit { return line }
        let boundary = bytes(at: target, count: 4).firstIndex { $0 & 0xC0 != 0x80 } ?? 0
        return target + Int64(boundary)
    }

    /// The start of the line holding the byte before `end`.
    private func lineStart(before end: Int64) -> Int64 {
        let from = max(end - 1 - Self.lineSearch, 0)
        let window = bytes(at: from, count: Int(end - 1 - from))
        if let newline = window.lastIndex(of: 0x0A) { return from + Int64(newline) + 1 }
        guard from > 0 else { return 0 }
        let boundary = window.firstIndex { $0 & 0xC0 != 0x80 } ?? 0
        return from + Int64(boundary)
    }

    // MARK: Selection

    /// The byte at a column of a text row, counted the way `rows` lays the row out. Past the end, the row's end.
    public func offset(in row: Row, column: Int) -> Int64 {
        let window = bytes(at: row.offset, count: Int(row.next - row.offset))
        var width = 0
        for (index, byte) in window.enumerated() {
            if byte == 0x0A { return row.offset + Int64(index) }
            let needed = byte & 0xC0 == 0x80 ? 0 : byte == 0x09 ? Self.tabWidth : 1
            // Continuation bytes belong to the character before them, so a column never splits one.
            if needed > 0, width + needed > column { return row.offset + Int64(index) }
            width += needed
        }
        return row.next
    }

    /// The byte at a column of a hex row, from either the hex or the text part.
    public static func hexOffset(in row: Row, column: Int, width: Int) -> Int64 {
        let count = Int(row.next - row.offset)
        let textStart = 14 + width * 3 + (width - 1) / 8 + 2
        let index: Int
        if column >= textStart {
            index = column - textStart
        } else {
            let inside = max(column - 14, 0)
            let group = inside / 25
            index = group * 8 + min((inside - group * 25) / 3, 7)
        }
        return row.offset + Int64(min(max(index, 0), max(count - 1, 0)))
    }

    /// The bytes from `start` to `end` as text to copy, or as hex pairs. Stops at `limit` bytes, and says if it did.
    public func copyText(from start: Int64, to end: Int64, hex: Bool, limit: Int = 64 * 1024 * 1024) -> (text: String, isCut: Bool) {
        let from = min(max(start, 0), size)
        let length = min(max(end, from), size) - from
        let taken = Int(min(length, Int64(limit)))
        var data = bytes(at: from, count: taken)
        if hex {
            // Built as bytes, since a String per byte would mean millions of them for a large copy.
            let digits = Array("0123456789abcdef".utf8)
            var text = [UInt8]()
            text.reserveCapacity(data.count * 3)
            for (index, byte) in data.enumerated() {
                if index > 0 { text.append(0x20) }
                text.append(digits[Int(byte >> 4)])
                text.append(digits[Int(byte & 0x0F)])
            }
            return (String(decoding: text, as: UTF8.self), Int64(taken) < length)
        }
        // A character cut off by the limit doesn't count, but a whole one at the end stays.
        if Int64(taken) < length, let lead = data.lastIndex(where: { $0 & 0xC0 != 0x80 }) {
            let needed = data[lead] >= 0xF0 ? 4 : data[lead] >= 0xE0 ? 3 : data[lead] >= 0xC0 ? 2 : 1
            if data.count - lead < needed { data.removeSubrange(lead...) }
        }
        return (String(decoding: data, as: UTF8.self), Int64(taken) < length)
    }

    // MARK: Search

    /// The offset of the next match at or after `offset`, or before it when `backward`, wrapping round
    /// the end once. ASCII letters match either case. Read a block at a time, so any size works, and
    /// `isCancelled` is asked between blocks.
    public func find(_ text: String, from offset: Int64, backward: Bool = false, isCancelled: () -> Bool = { false }) -> Int64? {
        let needle = Self.fold(Array(text.utf8))
        guard !needle.isEmpty else { return nil }
        let size = self.size
        let block: Int64 = 1024 * 1024
        let start = min(max(offset, 0), size)
        // Forward from the offset to the end, then from the start up to it. Backward, the other way round.
        let spans: [(from: Int64, to: Int64)] = backward ? [(Int64(0), start), (start, size)] : [(start, size), (Int64(0), start)]
        for (from, to) in spans {
            if backward {
                var end = to
                while end > from {
                    if isCancelled() { return nil }
                    let begin = max(end - block, from)
                    let window = Self.fold(bytes(at: begin, count: Int(min(end + Int64(needle.count) - 1, size) - begin)))
                    if let hit = Self.lastIndex(of: needle, in: window, before: Int(end - begin)) { return begin + Int64(hit) }
                    end = begin
                }
            } else {
                var begin = from
                while begin < to {
                    if isCancelled() { return nil }
                    let window = Self.fold(bytes(at: begin, count: Int(min(begin + block + Int64(needle.count) - 1, size) - begin)))
                    if let hit = Self.firstIndex(of: needle, in: window), begin + Int64(hit) < to { return begin + Int64(hit) }
                    begin += block
                }
            }
        }
        return nil
    }

    private static func fold(_ bytes: [UInt8]) -> [UInt8] {
        bytes.map { $0 >= 65 && $0 <= 90 ? $0 + 32 : $0 }
    }

    private static func firstIndex(of needle: [UInt8], in window: [UInt8]) -> Int? {
        guard window.count >= needle.count else { return nil }
        return window.withUnsafeBytes { bytes in
            let base = bytes.baseAddress!
            return memmem(base, bytes.count, needle, needle.count).map { UnsafeRawPointer($0) - base }
        }
    }

    /// The last match starting before `limit`.
    private static func lastIndex(of needle: [UInt8], in window: [UInt8], before limit: Int) -> Int? {
        window.withUnsafeBytes { bytes in
            let base = bytes.baseAddress!
            var found: Int?
            var from = 0
            while from < limit, bytes.count - from >= needle.count,
                  let hit = memmem(base + from, bytes.count - from, needle, needle.count).map({ UnsafeRawPointer($0) - base }), hit < limit {
                found = hit
                from = hit + 1
            }
            return found
        }
    }

    // MARK: Hex

    /// How many bytes fit on a hex row of `columns`, in whole groups of eight.
    public static func hexWidth(columns: Int) -> Int {
        // Offset and gap take 14, each byte 3 plus 1 in the text column, and each group a gap and the bars 3.
        columns >= 83 ? 16 : 8
    }

    /// Rows of offset, bytes and text.
    public func hexRows(from offset: Int64, count: Int, width: Int) -> [Row] {
        let window = bytes(at: offset, count: count * width)
        return stride(from: 0, to: window.count, by: width).map { start in
            let line = window[start..<min(start + width, window.count)]
            let at = offset + Int64(start)
            var hex = ""
            for (index, byte) in line.enumerated() {
                if index > 0, index % 8 == 0 { hex += " " }
                hex += Self.pair(byte) + " "
            }
            let padding = width * 3 + (width - 1) / 8 - hex.count
            let text = String(line.map { (0x20...0x7E).contains($0) ? Character(UnicodeScalar($0)) : "." })
            let label = String(repeating: "0", count: max(12 - String(at, radix: 16).count, 0)) + String(at, radix: 16)
            return Row(offset: at, text: "\(label)  \(hex)\(String(repeating: " ", count: max(padding, 0))) |\(text)|", next: at + Int64(line.count))
        }
    }

    private static func pair(_ byte: UInt8) -> String {
        byte < 0x10 ? "0" + String(byte, radix: 16) : String(byte, radix: 16)
    }
}
