import Foundation

/// A bounded, read-only presentation. Ranges refer to the displayed UTF-16 text, never file offsets.
public final class ViewerPreview: Sendable {
    static let inputLimit = 2 * 1024 * 1024
    static let outputLimit = 4 * 1024 * 1024
    static let spanLimit = 30_000
    /// The text view lays out a whole line at once, so a minified file would freeze the app.
    static let lineLimit = 20_000

    public enum Style: Sendable, Equatable {
        case keyword, string, number, comment, key
        case heading(Int), strong, emphasis, code, table
    }

    public struct Span: Sendable {
        public let range: NSRange
        public let style: Style
    }

    public let text: String
    public let label: String
    public let spans: [Span]
    public let lineStarts: [Int]

    private init(text: String, label: String, spans: [Span], numbered: Bool) throws(Failure) {
        self.text = text
        self.label = label
        self.spans = spans
        var starts = [0]
        var previous: UInt16?
        for (index, unit) in text.utf16.enumerated() {
            if unit == 10, previous == 13 {
                starts[starts.count - 1] = index + 1
            } else if unit == 10 || unit == 13 {
                guard !Task.isCancelled else { throw .tooComplex }
                starts.append(index + 1)
            } else if index - starts[starts.count - 1] >= Self.lineLimit {
                throw .tooComplex
            }
            previous = unit
        }
        lineStarts = numbered ? starts : []
    }

    enum Failure: Error {
        case invalidJSON, invalidMarkdown, tooComplex

        var message: String {
            switch self {
            case .invalidJSON: "Invalid JSON. Showing source."
            case .invalidMarkdown: "Couldn’t render Markdown. Showing source."
            case .tooComplex: "Preview too complex. Showing source."
            }
        }
    }

    static func isMarkdown(_ ext: String) -> Bool {
        ["md", "markdown", "mdown"].contains(ext)
    }

    @concurrent
    static func make(file: PagedFile, size: Int64, ext: String) async throws(Failure) -> ViewerPreview? {
        let markdown = isMarkdown(ext)
        guard markdown || Syntax.supports(ext), !Task.isCancelled,
              let source = file.previewText(size: size) else { return nil }
        if markdown { return try await MarkdownRenderer.shared.render(source) }
        let json = ext == "json"
        let text = json ? try formattedJSON(source) : source
        let spans = try Syntax.highlight(text, ext: ext)
        return try ViewerPreview(text: text, label: json ? "Formatted" : "Highlighted", spans: spans, numbered: true)
    }

    func find(_ query: String, from offset: Int64, backward: Bool) -> NSRange? {
        let string = text as NSString
        let start = min(max(Int(offset), 0), string.length)
        let options: NSString.CompareOptions = backward ? [.backwards, .caseInsensitive] : [.caseInsensitive]
        let first = backward ? NSRange(location: 0, length: start) : NSRange(location: start, length: string.length - start)
        let match = string.range(of: query, options: options, range: first)
        if match.location != NSNotFound { return match }
        let wrapped = string.range(of: query, options: options)
        return wrapped.location == NSNotFound ? nil : wrapped
    }

    /// Foundation rejects valid numbers outside its numeric range. For validation alone, substitute
    /// zero for complete JSON number tokens, never for a prefix of a malformed number.
    private static func validateJSON(_ source: String) throws(Failure) {
        let number = #"(?<![^\[,: \t\n\r])-?(?:0|[1-9][0-9]*+)(?:\.[0-9]++)?(?:[eE][+-]?[0-9]++)?(?=[,\]} \t\r\n]|\z)"#
        let syntax = source.replacingOccurrences(of: number, with: "0", options: .regularExpression)
        do {
            _ = try JSONSerialization.jsonObject(with: Data(syntax.utf8), options: .fragmentsAllowed)
        } catch {
            throw .invalidJSON
        }
    }

    /// Never serialize the parsed object: that can reorder or drop keys and round numbers.
    private static func formattedJSON(_ source: String) throws(Failure) -> String {
        let input = source.hasPrefix("\u{feff}") ? String(source.dropFirst()) : source
        try validateJSON(input)
        var output: [UInt8] = []
        var quoted = false, escaped = false
        var depth = 0
        var previous: UInt8 = 0
        for byte in input.utf8 {
            if quoted {
                if !escaped && byte == 34 { quoted = false }
                escaped = !escaped && byte == 92
            } else {
                if byte == 9 || byte == 10 || byte == 13 || byte == 32 { continue }
                let closing = byte == 93 || byte == 125
                let afterOpen = previous == 91 || previous == 123
                if closing {
                    // Foundation also accepts trailing commas.
                    guard previous != 44, depth > 0 else { throw .invalidJSON }
                    depth -= 1
                }
                let emptyContainer = closing && afterOpen
                if !emptyContainer && (previous == 44 || closing || afterOpen) {
                    output.append(10)
                    output.append(contentsOf: repeatElement(32, count: depth * 2))
                } else if previous == 58 {
                    output.append(32)
                }
                if byte == 91 || byte == 123 { depth += 1 }
                quoted = byte == 34
            }
            output.append(byte)
            guard output.count <= outputLimit, !Task.isCancelled else { throw .tooComplex }
            previous = byte
        }
        return String(decoding: output, as: UTF8.self)
    }

    // Foundation's parser can't be interrupted. Serialize it and skip queued files the cursor left.
    private actor MarkdownRenderer {
        static let shared = MarkdownRenderer()

        func render(_ source: String) throws(Failure) -> ViewerPreview {
            guard !Task.isCancelled else { throw .tooComplex }
            return try renderMarkdown(source)
        }
    }

    private static func renderMarkdown(_ source: String) throws(Failure) -> ViewerPreview {
        let parsed: AttributedString
        do {
            parsed = try AttributedString(markdown: source, options: .init(allowsExtendedAttributes: false))
        } catch {
            throw .invalidMarkdown
        }
        // Keep only visible text and formatting. In particular, never pass image URLs, links or HTML to a web view.
        var output = ""
        var spans: [Span] = []
        var previousBlock: Int?
        var previousTop: Int?
        var afterHeading = false
        var previousItem: Int?
        var previousRow: Int?
        var previousColumn = 0
        var position = 0
        for run in parsed.runs {
            guard !Task.isCancelled else { throw .tooComplex }
            let blocks = run.presentationIntent?.components ?? []
            var styles: [Style] = []
            let newBlock = previousBlock != blocks.first?.identity
            var newLine = newBlock
            var isHeading = false
            var quoteDepth = 0
            var marker = ""
            var listDepth = 0
            var item: (id: Int, ordinal: Int)?
            var ordered = false
            for block in blocks {
                switch block.kind {
                case .header(let level):
                    styles.append(.heading(level))
                    isHeading = true
                case .blockQuote: quoteDepth += 1
                case .codeBlock: styles.append(.code)
                case .tableHeaderRow: styles.append(.strong)
                case .tableCell(let column):
                    if newBlock, blocks.count > 1 {
                        let row = blocks[1].identity
                        if previousRow == row { newLine = false } else { previousColumn = 0 }
                        marker += String(repeating: "\t", count: max(0, column - previousColumn))
                        previousRow = row
                        previousColumn = column
                    }
                    styles.append(.table)
                case .listItem(let ordinal):
                    if item == nil { item = (block.identity, ordinal) }
                    listDepth += 1
                case .orderedList where listDepth == 1: ordered = true
                default: break
                }
            }
            if let item, previousItem != item.id {
                marker += String(repeating: "  ", count: listDepth - 1)
                marker += ordered ? "\(item.ordinal). " : "• "
                previousItem = item.id
            }
            var prefix = ""
            if newLine {
                if !output.isEmpty {
                    // A blank line between blocks, but not under a heading or inside a list, quote or table.
                    let gap = previousTop != blocks.last?.identity && !afterHeading ? 2 : 1
                    prefix = String(repeating: "\n", count: output.hasSuffix("\n") ? gap - 1 : gap)
                }
                prefix += String(repeating: "│ ", count: quoteDepth)
            }
            prefix += marker
            previousBlock = blocks.first?.identity
            previousTop = blocks.last?.identity
            afterHeading = isHeading
            let inline = run.inlinePresentationIntent ?? []
            if inline.contains(.stronglyEmphasized) { styles.append(.strong) }
            if inline.contains(.emphasized) { styles.append(.emphasis) }
            if inline.contains(.code) { styles.append(.code) }
            let value = String(parsed[run.range].characters)
            position += prefix.utf16.count
            let range = NSRange(location: position, length: value.utf16.count)
            position += range.length
            output += prefix
            output += value
            guard output.utf8.count <= outputLimit else { throw .tooComplex }
            // As with code, the rest of the text stays when the styling budget runs out.
            if spans.count < spanLimit { spans += styles.map { Span(range: range, style: $0) } }
        }
        guard !output.isEmpty else { throw .invalidMarkdown }
        return try ViewerPreview(text: output, label: "Preview", spans: spans, numbered: false)
    }
}
