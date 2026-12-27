import Foundation
import Observation
import Testing
@testable import CommanderCore

@Suite struct PagedFileTests {
    private func file(_ text: String, in temp: TempFolder) throws -> PagedFile {
        let url = temp.url.appending(path: "text")
        try Data(text.utf8).write(to: url)
        return try PagedFile(url)
    }

    /// `deinit` closes the file on every way out, and closing it here as well would close it twice.
    @Test func aRefusedFileIsClosedExactlyOnce() throws {
        let temp = try TempFolder()
        for _ in 0..<20_000 {
            #expect(throws: ViewerError.notAFile) { _ = try PagedFile(temp.url) }
        }
        let file = try temp.file("still-opens", bytes: 1)
        #expect(throws: Never.self) { _ = try PagedFile(file) }
    }

    @Test func readsRowsAndTheirOffsets() throws {
        let temp = try TempFolder()
        let rows = try file("one\ntwo\n\nfour", in: temp).rows(from: 0, count: 10, columns: 80)
        #expect(rows.map(\.text) == ["one", "two", "", "four"])
        #expect(rows.map(\.offset) == [0, 4, 8, 9])
        #expect(rows[3].next == 13)
    }

    @Test func wrapsLongLinesWithoutSplittingACharacter() throws {
        let temp = try TempFolder()
        let rows = try file("ééééé\n", in: temp).rows(from: 0, count: 5, columns: 2)
        #expect(rows.map(\.text) == ["éé", "éé", "é"])
    }

    @Test func expandsTabsAndHidesControlCharacters() throws {
        let temp = try TempFolder()
        let rows = try file("a\tb\r\nc\u{1}d", in: temp).rows(from: 0, count: 5, columns: 80)
        #expect(rows.map(\.text) == ["a    b", "c·d"])
    }

    @Test func stepsBackByRows() throws {
        let temp = try TempFolder()
        let paged = try file("one\ntwo\nthree\n", in: temp)
        #expect(paged.start(rowsBefore: 14, count: 1, columns: 80) == 8)
        #expect(paged.start(rowsBefore: 14, count: 2, columns: 80) == 4)
        #expect(paged.start(rowsBefore: 8, count: 9, columns: 80) == 0)
        #expect(paged.start(rowsBefore: 0, count: 1, columns: 80) == 0)
    }

    @Test func stepsBackThroughWrappedRows() throws {
        let temp = try TempFolder()
        let paged = try file("aaaabbbbcc\nd\n", in: temp)
        #expect(paged.start(rowsBefore: 11, count: 1, columns: 4) == 8)
        #expect(paged.start(rowsBefore: 11, count: 3, columns: 4) == 0)
    }

    @Test func aJumpLandsOnARowStart() throws {
        let temp = try TempFolder()
        let paged = try file("one\ntwo\nthree\n", in: temp)
        #expect(paged.rowStart(near: 6) == 4)
        #expect(paged.rowStart(near: 8) == 8)
        #expect(paged.rowStart(near: 500) == 8)
        #expect(paged.rowStart(near: 0) == 0)
    }

    @Test func aJumpDeepIntoALongLineStaysThere() throws {
        let temp = try TempFolder()
        let url = temp.url.appending(path: "minified")
        try Data(String(repeating: "é", count: 500_000).utf8).write(to: url)
        let paged = try PagedFile(url)
        #expect(paged.rowStart(near: 500_000) == 500_000)
        #expect(paged.rowStart(near: 500_001) == 500_002)
        #expect(paged.rows(from: 500_002, count: 1, columns: 3).first?.text == "ééé")
    }

    @Test func theLastRowsOfALongLastLineCanBeFound() throws {
        let temp = try TempFolder()
        let paged = try file(String(repeating: "x", count: 1_000), in: temp)
        let start = paged.start(rowsBefore: paged.size, count: 2, columns: 10)
        #expect(paged.rows(from: start, count: 2, columns: 10).last?.next == 1_000)
    }

    @Test func aHugeFileOpensAtOnceAndReadsAtBothEnds() throws {
        let temp = try TempFolder()
        let url = temp.url.appending(path: "huge.log")
        try Data("first line\n".utf8).write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        let end: UInt64 = 6 * 1024 * 1024 * 1024
        try handle.seek(toOffset: end)
        try handle.write(contentsOf: Data("\nnext to last\nlast line\n".utf8))
        try handle.close()

        let clock = ContinuousClock()
        var tail: [PagedFile.Row] = []
        let elapsed = try clock.measure {
            let paged = try PagedFile(url)
            #expect(paged.rows(from: 0, count: 1, columns: 80).first?.text == "first line")
            let start = paged.start(rowsBefore: paged.size, count: 2, columns: 80)
            tail = paged.rows(from: start, count: 2, columns: 80)
            #expect(paged.rowStart(near: Int64(end) + 16) == Int64(end) + 14)
        }
        #expect(tail.map(\.text) == ["next to last", "last line"])
        #expect(elapsed < .milliseconds(200))
    }

    @Test func aFileThatShrinksIsReadAsShorterRatherThanCrashing() throws {
        let temp = try TempFolder()
        let url = temp.url.appending(path: "log")
        try Data(repeating: 0x41, count: 100_000).write(to: url)
        let paged = try PagedFile(url)
        try Data().write(to: url)
        #expect(paged.rows(from: 50_000, count: 5, columns: 80).isEmpty)
        #expect(paged.start(rowsBefore: 50_000, count: 5, columns: 80) == 0)
    }

    @Test func aGrowingFileShowsItsNewSize() throws {
        let temp = try TempFolder()
        let url = temp.url.appending(path: "log")
        try Data("a\n".utf8).write(to: url)
        let paged = try PagedFile(url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("b\n".utf8))
        try handle.close()
        #expect(paged.size == 4)
    }

    @Test func aPipeIsRefusedInsteadOfHanging() throws {
        let temp = try TempFolder()
        let pipe = temp.url.appending(path: "pipe")
        #expect(mkfifo(pipe.path, 0o644) == 0)
        #expect(throws: ViewerError.notAFile) { _ = try PagedFile(pipe) }
    }

    @Test func tellsBinaryFromText() throws {
        let temp = try TempFolder()
        #expect(try !file("héllo\n", in: temp).looksBinary)
        let url = temp.url.appending(path: "binary")
        try Data([0x41, 0x00, 0x42]).write(to: url)
        #expect(try PagedFile(url).looksBinary)
        try Data([0xFF, 0xFE, 0x41]).write(to: url)
        #expect(try PagedFile(url).looksBinary)
    }

    @Test func aCharacterCutByTheSampleIsStillText() throws {
        let temp = try TempFolder()
        let url = temp.url.appending(path: "long")
        try Data((String(repeating: "a", count: 8191) + "é\n").utf8).write(to: url)
        #expect(try !PagedFile(url).looksBinary)
    }

    @Test func formatsHexRows() throws {
        let temp = try TempFolder()
        let url = temp.url.appending(path: "bytes")
        try Data("Hello, world!!!!Z".utf8).write(to: url)
        let rows = try PagedFile(url).hexRows(from: 0, count: 2, width: 16)
        #expect(rows[0].text == "000000000000  48 65 6c 6c 6f 2c 20 77  6f 72 6c 64 21 21 21 21  |Hello, world!!!!|")
        #expect(rows[1].offset == 16)
        #expect(rows[1].text.hasPrefix("000000000010  5a "))
        #expect(rows[1].text.hasSuffix(" |Z|"))
        #expect(rows[1].text.count - 1 == rows[0].text.count - 16)
    }

    @Test func hexRowsFitTheirColumns() throws {
        let temp = try TempFolder()
        let url = temp.url.appending(path: "bytes")
        try Data(repeating: 0, count: 64).write(to: url)
        let paged = try PagedFile(url)
        for columns in [60, 82, 83, 120] {
            let width = PagedFile.hexWidth(columns: columns)
            #expect(paged.hexRows(from: 0, count: 1, width: width)[0].text.count <= columns)
        }
    }
}

@MainActor
@Suite struct ViewerTests {
    private func entry(_ url: URL, isDirectory: Bool = false) -> FileEntry {
        FileEntry(url: url, fileName: url.lastPathComponent, size: 1, modified: .now, isDirectory: isDirectory)
    }

    @Test func picksAModeForEachKindOfFile() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        let text = temp.url.appending(path: "notes.txt")
        try Data("hello".utf8).write(to: text)
        viewer.follow(entry(text))
        await viewer.loaded()
        #expect(viewer.mode == .text)
        let binary = temp.url.appending(path: "tool")
        try Data([0, 1, 2]).write(to: binary)
        viewer.follow(entry(binary))
        await viewer.loaded()
        #expect(viewer.mode == .hex)
        let image = temp.url.appending(path: "photo.png")
        try Data([0, 1, 2]).write(to: image)
        viewer.follow(entry(image))
        await viewer.loaded()
        #expect(viewer.mode == .quickLook)
    }

    @Test func foldersAndEmptyFilesExplainThemselves() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        viewer.follow(entry(try temp.folder("tree"), isDirectory: true))
        await viewer.loaded()
        #expect(viewer.notice == "Move the cursor to a file to view it.")
        #expect(viewer.file == nil)
        viewer.follow(entry(try temp.file("empty", bytes: 0)))
        await viewer.loaded()
        #expect(viewer.notice == "This file is empty.")
    }

    @Test func aPackageExplainsItself() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        let package = FileEntry(url: try temp.folder("Thing.app"), fileName: "Thing.app", size: nil, modified: .now, isDirectory: true, isPackage: true)
        viewer.follow(package)
        await viewer.loaded()
        #expect(viewer.notice == "Move the cursor to a file to view it.")
    }

    @Test func documentPreviewsReturnFromHexAndSkipCloudPackages() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        for ext in ["doc", "DOCX", "xls", "xlsx", "ppt", "pptx", "rtf", "pdf", "pages", "numbers", "key"] {
            let url = temp.url.appending(path: "sample.\(ext)")
            let bytes: [UInt8] = switch ext {
            case "rtf": Array(#"{\rtf1 Hello}"#.utf8)
            case "doc", "xls", "ppt": [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]
            case "pdf": Array("%PDF-1.7".utf8)
            default: [0x50, 0x4b, 0x03, 0x04, 0x14, 0x00]
            }
            try Data(bytes).write(to: url)
            viewer.follow(entry(url))
            await viewer.loaded()
            #expect(viewer.mode == .quickLook)
            #expect(!viewer.canFind)
            viewer.toggleHex()
            #expect(viewer.mode == .hex)
            viewer.toggleHex()
            #expect(viewer.mode == .quickLook)
        }
        for ext in ["pages", "numbers", "key"] {
            let name = "bundle.\(ext)"
            let folder = try temp.folder(name)
            var item = FileEntry(url: folder, fileName: name, size: nil, modified: nil, isDirectory: true, isPackage: true)
            viewer.follow(item)
            await viewer.loaded()
            #expect(viewer.mode == .quickLook && viewer.url == folder)
            #expect(!viewer.canToggleHex)
            item.cloud = .inCloud
            viewer.follow(item)
            #expect(viewer.url == nil && viewer.notice != nil)
            viewer.follow(entry(folder, isDirectory: true))
            #expect(viewer.url == nil)
        }
    }

    @Test func textWithADocumentExtensionStaysSearchable() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        for name in ["server.key", "notes.doc"] {
            let url = temp.url.appending(path: name)
            try Data("plain text".utf8).write(to: url)
            viewer.follow(entry(url))
            await viewer.loaded()
            #expect(viewer.mode == .text && viewer.canFind)
            viewer.searchText = "text"
            viewer.findNext()
            await viewer.searched()
            #expect(viewer.hit == 6)
            viewer.toggleHex()
            viewer.toggleHex()
            #expect(viewer.mode == .text)
        }
    }

    @Test func jsonAcceptsUnboundedNumbersButNotMalformedTokens() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        for (index, value) in ["1e400", "-1.23000E+9999", "0.001e-900", String(repeating: "9", count: 410)].enumerated() {
            let url = temp.url.appending(path: "valid\(index).json")
            let source = index == 0 ? "\u{feff}\(value)" : "[\(value)]"
            try Data(source.utf8).write(to: url)
            viewer.follow(entry(url))
            await viewer.loaded()
            #expect(viewer.preview?.text == (index == 0 ? value : "[\n  \(value)\n]"))
        }
        for (index, value) in ["01", "+1", "-.5", "1.", "1e", "1e+", "1e400 2", "1e400,", #""\q""#].enumerated() {
            let url = temp.url.appending(path: "bad\(index).json")
            try Data("[\(value)]".utf8).write(to: url)
            viewer.follow(entry(url))
            await viewer.loaded()
            #expect(viewer.mode == .text && viewer.previewNotice == "Invalid JSON. Showing source.", "\(value)")
        }
    }

    @Test func exhaustingHighlightsStillFormatsAndSearchesTheEntireDocument() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        let url = temp.url.appending(path: "records.json")
        let row = #"{"a":1,"b":2,"c":3,"d":4,"e":5},"#
        let source = "[" + String(repeating: row, count: 3000) + #"{"last":true}]"#
        try Data(source.utf8).write(to: url)
        viewer.follow(entry(url))
        await viewer.loaded()
        let preview = try #require(viewer.preview)
        #expect(viewer.mode == .preview && viewer.previewNotice == nil)
        #expect(preview.text.hasPrefix("[\n  {\n"))
        #expect(preview.text.hasSuffix("    \"last\": true\n  }\n]"))
        #expect(preview.lineStarts.count > 21_000)
        viewer.searchText = "\"last\": true"
        viewer.findNext()
        await viewer.searched()
        #expect(viewer.previewHit == (preview.text as NSString).range(of: viewer.searchText))
    }

    @Test func largeMarkdownCanBeReadWhileRenderingAndNeverReplacesANewerFile() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        /// Runs `act` as soon as the source shows, which is always before the preview can replace it.
        func openSource(_ url: URL, then act: @escaping @MainActor () -> Void) async {
            await withCheckedContinuation { done in
                withObservationTracking { _ = viewer.url } onChange: {
                    Task { @MainActor in
                        #expect(viewer.url == url && viewer.mode == .text && viewer.canFind)
                        act()
                        done.resume()
                    }
                }
                viewer.follow(entry(url))
            }
        }
        let url = temp.url.appending(path: "CHANGELOG.md")
        let source = String(repeating: "## Release\n\nNotes for this build.\n\n", count: 8500)
        try Data(source.utf8).write(to: url)
        await openSource(url) { viewer.openSearch() }
        await viewer.loaded()
        #expect(viewer.mode == .text && viewer.isSearchOpen)
        #expect(viewer.preview?.text.hasPrefix("Release\nNotes") == true)
        viewer.closeSearch()
        viewer.togglePreview()
        #expect(viewer.mode == .preview)
        let next = temp.url.appending(path: "next.md")
        try Data(source.utf8).write(to: next)
        let final = temp.url.appending(path: "last.md")
        try Data("# Final".utf8).write(to: final)
        await openSource(next) { viewer.follow(entry(final)) }
        await viewer.loaded()
        #expect(viewer.url == final && viewer.preview?.text == "Final")
    }

    @Test func jsonFormattingOnlyChangesWhitespaceAndFindUsesTheDisplayedText() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        let url = temp.url.appending(path: "data.json")
        let original = #"{"z":"🍐, } \"[","a":[1.2000e+3,{},[]],"a":9007199254740993123}"#
        try Data(original.utf8).write(to: url)
        viewer.follow(entry(url))
        await viewer.loaded()
        let preview = try #require(viewer.preview)
        #expect(viewer.mode == .preview)
        #expect(preview.text == #"""
        {
          "z": "🍐, } \"[",
          "a": [
            1.2000e+3,
            {},
            []
          ],
          "a": 9007199254740993123
        }
        """#)
        #expect(preview.spans.filter { $0.style == .key }.count == 3)
        viewer.searchText = #""a": "#
        viewer.findNext()
        await viewer.searched()
        #expect(viewer.previewHit == (preview.text as NSString).range(of: viewer.searchText))
        viewer.findNext(backward: true)
        await viewer.searched()
        #expect(viewer.previewHit == (preview.text as NSString).range(of: viewer.searchText, options: .backwards))
        viewer.toggleHex()
        #expect(viewer.previewHit == nil)
        viewer.toggleHex()
        #expect(viewer.mode == .preview)
        viewer.togglePreview()
        viewer.findNext()
        await viewer.searched()
        #expect(viewer.hit == nil && viewer.searchNotice == "Not found.")
        viewer.toggleHex()
        viewer.toggleHex()
        #expect(viewer.mode == .text)
        #expect(try Data(contentsOf: url) == Data(original.utf8))
    }

    @Test func invalidOrOversizedFilesKeepThePagedReader() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        let url = temp.url.appending(path: "bad.json")
        try Data("[1,]".utf8).write(to: url)
        viewer.follow(entry(url))
        await viewer.loaded()
        #expect(viewer.previewNotice != nil && viewer.notice == nil)
        #expect(viewer.mode == .text && viewer.canFind)
        try Data("{\"fixed\":true}".utf8).write(to: url, options: .atomic)
        viewer.follow(entry(url))
        await viewer.loaded()
        #expect(viewer.mode == .preview && viewer.previewNotice == nil)
        viewer.togglePreview()
        try Data("[]".utf8).write(to: url, options: .atomic)
        viewer.follow(entry(url))
        await viewer.loaded()
        #expect(viewer.mode == .text && viewer.preview?.text == "[]")
        let large = temp.url.appending(path: "large.swift")
        try Data(repeating: 65, count: ViewerPreview.inputLimit + 1).write(to: large)
        viewer.follow(entry(large))
        await viewer.loaded()
        #expect(viewer.mode == .text && viewer.preview == nil && viewer.previewNotice == nil)
        let deep = temp.url.appending(path: "deep.json")
        let nested = String(repeating: "[", count: 100) + String(repeating: "0,", count: 22000) + "0" + String(repeating: "]", count: 100)
        try Data(nested.utf8).write(to: deep)
        viewer.follow(entry(deep))
        await viewer.loaded()
        #expect(viewer.previewNotice == "Preview too complex. Showing source.")
        #expect(viewer.mode == .text && viewer.file != nil)
    }

    @Test func markdownKeepsBlocksSeparateAndFindsOnlyVisibleText() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        let url = temp.url.appending(path: "README.md")
        let source = """
        # Status

        - First **item**
        - [Second](https://example.invalid)
          1. Nested **item**

        | A | B |
        |---|---|
        | x | y |
        |   | z |

        ```
        foo()
        ```
        """
        try Data(source.utf8).write(to: url)
        viewer.follow(entry(url))
        await viewer.loaded()
        let preview = try #require(viewer.preview)
        #expect(preview.text.contains("Status\n• First item\n• Second\n  1. Nested item\n\nA\tB\nx\ty\n\tz\n\nfoo()"))
        #expect(!preview.text.contains("example.invalid"))
        #expect(preview.spans.contains { $0.style == .heading(1) })
        #expect(preview.spans.contains { $0.style == .code })
        #expect(preview.lineStarts.isEmpty)
        try Data("One.\n\nTwo.\n\n> Quoted\n>\n> - inner\n>\n> > deeper\n\nAfter".utf8).write(to: url)
        viewer.follow(entry(url))
        await viewer.loaded()
        #expect(viewer.preview?.text == "One.\n\nTwo.\n\n│ Quoted\n│ • inner\n│ │ deeper\n\nAfter")
    }

    @Test func typeScriptIsTextUnlessItIsVideo() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        let source = temp.url.appending(path: "app.ts")
        try Data("export const a = 1\n".utf8).write(to: source)
        viewer.follow(entry(source))
        await viewer.loaded()
        #expect(viewer.mode == .preview && viewer.preview?.label == "Highlighted" && viewer.canFind)
        let video = temp.url.appending(path: "clip.ts")
        try Data([0x47, 0x40, 0x00, 0x10, 0x00, 0xff]).write(to: video)
        viewer.follow(entry(video))
        await viewer.loaded()
        #expect(viewer.mode == .quickLook)
    }

    @Test func onlyOverlongLinesLoseThePreview() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        func open(_ name: String, _ text: String) async throws {
            let url = temp.url.appending(path: name)
            try Data(text.utf8).write(to: url)
            viewer.follow(entry(url))
            await viewer.loaded()
        }
        for name in ["bundle.min.js", "bundle.md"] {
            try await open(name, String(repeating: "a", count: ViewerPreview.lineLimit + 1))
            #expect(viewer.mode == .text && viewer.previewNotice == "Preview too complex. Showing source.")
            try await open("fits-" + name, String(repeating: "a", count: ViewerPreview.lineLimit))
            #expect(viewer.mode == .preview)
        }
        try await open("numbers.json", "[" + String(repeating: "0,", count: 100_500) + "0]")
        #expect(viewer.mode == .preview && viewer.preview?.lineStarts.count == 100_503)
        try await open("list.md", String(repeating: "- **Fix** in `core`\n", count: ViewerPreview.spanLimit / 2 + 1) + "- last\n")
        #expect(viewer.mode == .preview && viewer.preview?.text.hasSuffix("• last") == true)
    }

    @Test func highlightingFollowsEachLanguagesQuotesAndComments() throws {
        func spans(_ source: String, _ ext: String) throws -> [String] {
            try Syntax.highlight(source, ext: ext).map { "\($0.style) \((source as NSString).substring(with: $0.range))" }
        }
        #expect(try spans("note: don't stop # why", "yaml") == ["key note", "comment # why"])
        #expect(try spans("url: http://x/#frag", "yaml") == ["key url"])
        #expect(try spans("a: 'it''s'", "yaml") == ["key a", "string 'it'", "string 's'"])
        #expect(try spans("<p>don't</p>", "html") == ["key <p", "key </p"])
        #expect(try spans("n=$#; echo hi # why", "sh") == ["key n", "keyword echo", "comment # why"])
        #expect(try spans("fn f<'a>(x: &'a str) { '\"'; '\\''; \"s\" }", "rs") == ["keyword fn", "string '\"'", "string '\\''", "string \"s\""])
        #expect(try spans("\"\"\"Doc\nimport \"this\"\n\"\"\"\ndef f", "py") == ["string \"\"\"Doc\nimport \"this\"\n\"\"\"", "keyword def"])
        #expect(try spans("f'if' # x", "py") == ["string 'if'", "comment # x"])
    }

    @Test func syntaxPreservesSourceAndSeparatesCommentsFromStrings() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        for (ext, source) in [("yml", "  name: \"# not a comment\" # note\n"), ("swift", "let s = \"// literal\" // note\n")] {
            let url = temp.url.appending(path: "sample.\(ext)")
            try Data(source.utf8).write(to: url)
            viewer.follow(entry(url))
            await viewer.loaded()
            let preview = try #require(viewer.preview)
            #expect(preview.text == source)
            #expect(preview.spans.map(\.style) == [ext == "yml" ? .key : .keyword, .string, .comment])
            #expect(preview.lineStarts == [0, source.utf16.count])
        }
        for (ext, token) in [("py", "def"), ("js", "const"), ("ts", "interface"), ("sh", "echo"), ("go", "func"),
                             ("rs", "fn"), ("c", "int"), ("cpp", "class"), ("java", "public"), ("cs", "using"),
                             ("html", "<div>"), ("xml", "<item/>"), ("css", "color: blue"), ("sql", "SELECT")] {
            let spans = try Syntax.highlight(token, ext: ext)
            #expect(spans.first?.range.location == 0, "Missing highlight for \(ext)")
        }
    }

    @Test func aSavedFileReloadsAndKeepsItsView() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        let url = temp.url.appending(path: "notes.txt")
        try Data("old".utf8).write(to: url)
        let before = FileEntry(url: url, fileName: "notes.txt", size: 3, modified: Date(timeIntervalSince1970: 1), isDirectory: false)
        viewer.follow(before)
        await viewer.loaded()
        viewer.toggleHex()
        try Data("newer".utf8).write(to: url, options: .atomic)
        var after = before
        after.size = 5
        after.modified = Date(timeIntervalSince1970: 2)
        viewer.follow(after)
        await viewer.loaded()
        #expect(viewer.file?.size == 5)
        #expect(viewer.mode == .hex)
    }

    @Test func aMissingFileSaysSo() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        viewer.follow(entry(temp.url.appending(path: "gone")))
        await viewer.loaded()
        #expect(viewer.notice == "This file can't be read.")
    }

    @Test func hexTogglesAndReturns() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        let text = temp.url.appending(path: "notes.txt")
        try Data("hello".utf8).write(to: text)
        viewer.follow(entry(text))
        await viewer.loaded()
        viewer.toggleHex()
        #expect(viewer.mode == .hex)
        viewer.toggleHex()
        #expect(viewer.mode == .text)
    }

    @Test func aBinaryFileCanStillBeReadAsText() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        let binary = temp.url.appending(path: "tool")
        try Data([0x41, 0, 0x42]).write(to: binary)
        viewer.follow(entry(binary))
        await viewer.loaded()
        #expect(viewer.mode == .hex)
        viewer.toggleHex()
        #expect(viewer.mode == .text)
    }

    @Test func onlyTheNewestFileShows() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        let first = entry(try temp.file("first", bytes: 1))
        let second = entry(try temp.file("second", bytes: 2))
        viewer.follow(first)
        viewer.follow(second)
        await viewer.loaded()
        #expect(viewer.title == "second")
        #expect(viewer.file?.size == 2)
        viewer.follow(first)
        viewer.pin(try temp.file("output", bytes: 3), title: "Output of ls", cursor: first)
        try await Task.sleep(for: .milliseconds(50))
        #expect(viewer.title == "Output of ls")
        #expect(viewer.file?.size == 3)
    }

    @Test func theTitleAndContentChangeTogether() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        viewer.follow(entry(try temp.file("first", bytes: 1)))
        await viewer.loaded()
        viewer.follow(entry(try temp.file("second", bytes: 2)))
        #expect(viewer.title == "first")
        #expect(viewer.file?.size == 1)
        await viewer.loaded()
        #expect(viewer.title == "second")
        #expect(viewer.file?.size == 2)
    }

    @Test func aPinnedFileStaysUntilTheCursorMoves() async throws {
        let temp = try TempFolder()
        let viewer = Viewer()
        let cursor = entry(try temp.file("cursor", bytes: 1))
        let other = entry(try temp.file("other", bytes: 1))
        viewer.follow(cursor)
        await viewer.loaded()
        viewer.pin(try temp.file("output", bytes: 1), title: "Output of ls", cursor: cursor)
        viewer.follow(cursor)
        await viewer.loaded()
        #expect(viewer.title == "Output of ls")
        viewer.follow(other)
        await viewer.loaded()
        #expect(viewer.title == "other")
    }
}

@MainActor
@Suite struct ChecksumTests {
    @Test func matchesShasum() throws {
        let temp = try TempFolder()
        let file = temp.url.appending(path: "hello.txt")
        try Data("hello\n".utf8).write(to: file)
        #expect(Checksum.sha256(file, control: JobControl()) == "5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03")
        let empty = try temp.file("empty", bytes: 0)
        #expect(Checksum.sha256(empty, control: JobControl()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    @Test func theReportOpensInTheViewer() async throws {
        let temp = try TempFolder()
        let folder = try temp.folder("a")
        try Data("hello\n".utf8).write(to: folder.appending(path: "hello.txt"))
        let app = Workspace(left: folder, right: try temp.folder("b"))
        app.panels[0].refresh()
        await app.panels[0].loaded()
        app.panels[0].setCursor(1)
        app.checksum()
        await app.commandDone()
        let viewer = try #require(app.viewer)
        let row = viewer.file?.rows(from: 0, count: 1, columns: 200).first?.text
        #expect(row == "5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03  hello.txt")
        #expect(app.runningCommand == nil)
    }
}

@MainActor
@Suite struct ViewerSearchTests {
    @Test func findsForwardBackwardAndWraps() throws {
        let temp = try TempFolder()
        let url = temp.url.appending(path: "log.txt")
        try Data("one Error two\nthree error\nfour".utf8).write(to: url)
        let file = try PagedFile(url)
        #expect(file.find("ERROR", from: 0) == 4)
        #expect(file.find("error", from: 5) == 20)
        #expect(file.find("error", from: 21) == 4)
        #expect(file.find("error", from: 20, backward: true) == 4)
        #expect(file.find("error", from: 4, backward: true) == 20)
        #expect(file.find("missing", from: 0) == nil)
    }

    @Test func findsAcrossABlockEdgeInAHugeFile() throws {
        let temp = try TempFolder()
        let url = temp.url.appending(path: "big")
        var bytes = Data(repeating: 46, count: 1024 * 1024 - 2)
        bytes.append(Data("needle".utf8))
        bytes.append(Data(repeating: 46, count: 3 * 1024 * 1024))
        bytes.append(Data("needle".utf8))
        try bytes.write(to: url)
        let file = try PagedFile(url)
        let first = Int64(1024 * 1024 - 2)
        #expect(file.find("needle", from: 0) == first)
        let second = first + 6 + 3 * 1024 * 1024
        #expect(file.find("needle", from: first + 1) == second)
        #expect(file.find("needle", from: Int64(bytes.count), backward: true) == second)
        #expect(file.find("needle", from: second, backward: true) == first)
    }

    @Test func theViewerStepsThroughMatches() async throws {
        let temp = try TempFolder()
        let url = temp.url.appending(path: "log.txt")
        try Data("a x b x".utf8).write(to: url)
        let viewer = Viewer()
        viewer.pin(url, title: "log", cursor: nil)
        viewer.searchText = "x"
        viewer.findNext()
        await viewer.searched()
        #expect(viewer.hit == 2)
        viewer.findNext()
        await viewer.searched()
        #expect(viewer.hit == 6)
        viewer.findNext()
        await viewer.searched()
        #expect(viewer.hit == 2)
        #expect(viewer.searchNotice == "Went round to the start.")
        viewer.searchText = "zzz"
        viewer.findNext()
        await viewer.searched()
        #expect(viewer.searchNotice == "Not found.")
    }
}

@Suite struct ViewerSearchSpeedTests {
    /// A match on every byte used to copy the block once per match going backward.
    @Test(.timeLimit(.minutes(1))) func backwardThroughDenseMatchesIsQuick() throws {
        let temp = try TempFolder()
        let url = temp.url.appending(path: "dense")
        try Data(repeating: 101, count: 4 * 1024 * 1024).write(to: url)
        let file = try PagedFile(url)
        let start = ContinuousClock.now
        #expect(file.find("e", from: Int64(4 * 1024 * 1024 - 1), backward: true) == Int64(4 * 1024 * 1024 - 2))
        #expect(file.find("e", from: 0, backward: true) == Int64(4 * 1024 * 1024 - 1))
        #expect(ContinuousClock.now - start < .seconds(5))
    }
}

@Suite struct ViewerSelectionTests {
    private func file(_ text: String) throws -> (PagedFile, TempFolder) {
        let temp = try TempFolder()
        let url = temp.url.appending(path: "t.txt")
        try Data(text.utf8).write(to: url)
        return (try PagedFile(url), temp)
    }

    @Test func aColumnFindsItsByteThroughTabsAndAccents() throws {
        let (file, temp) = try file("\tcafé x\nnext")
        _ = temp
        let row = try #require(file.rows(from: 0, count: 1, columns: 80).first)
        #expect(file.offset(in: row, column: 0) == 0)
        #expect(file.offset(in: row, column: 4) == 1)
        // The tab takes four columns and "é" two bytes, so column 8 is the space at byte 6.
        #expect(file.offset(in: row, column: 8) == 6)
        #expect(file.offset(in: row, column: 50) == 8)
    }

    @Test func copyingStopsAtTheLimitWithoutSplittingACharacter() throws {
        let (file, temp) = try file("aé€b")
        _ = temp
        #expect(file.copyText(from: 0, to: 9, hex: false).text == "aé€b")
        let cut = file.copyText(from: 0, to: 9, hex: false, limit: 5)
        #expect(cut.text == "aé")
        #expect(cut.isCut)
        #expect(file.copyText(from: 0, to: 2, hex: true).text == "61 c3")
    }

    @Test func aHexColumnFindsItsByte() {
        let row = PagedFile.Row(offset: 32, text: "", next: 48)
        #expect(PagedFile.hexOffset(in: row, column: 14, width: 16) == 32)
        #expect(PagedFile.hexOffset(in: row, column: 14 + 25 + 3, width: 16) == 32 + 9)
        let textStart = 14 + 16 * 3 + 1 + 2
        #expect(PagedFile.hexOffset(in: row, column: textStart + 15, width: 16) == 47)
    }
}

@Suite struct ChecksumVerifyTests {
    @Test func eachKindOfHashIsChecked() throws {
        let temp = try TempFolder()
        try Data("hello\n".utf8).write(to: temp.url.appending(path: "hello.txt"))
        try Data("x".utf8).write(to: temp.url.appending(path: "changed.txt"))
        let list = temp.url.appending(path: "SUMS")
        try """
        # made by hand
        5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03  hello.txt
        b1946ac92492d2347c6235b4d2611184 *hello.txt
        f572d396fae9206628714fb2ce00f72e94f2258f  hello.txt
        SHA256 (changed.txt) = 5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03
        5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03  gone.txt
        5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03  ../outside.txt
        """.write(to: list, atomically: false, encoding: .utf8)
        let report = Checksum.verify(list, control: JobControl())
        let lines = report.split(separator: "\n").map(String.init)
        #expect(lines.first == "3 OK, 2 failed, 1 missing")
        #expect(lines.filter { $0.hasPrefix("OK") }.count == 3)
        #expect(lines.contains("FAILED   changed.txt"))
        #expect(lines.contains("MISSING  gone.txt"))
        #expect(lines.contains { $0.hasPrefix("BLOCKED  ../outside.txt") })
    }

    @Test func aLargeFileIsntReadAsAChecksumList() throws {
        let temp = try TempFolder()
        let big = try temp.file("disk.img", bytes: 16 * 1024 * 1024 + 1)
        #expect(Checksum.verify(big, control: JobControl()).contains("too large"))
    }

    @Test func aFileWithNoChecksumsSaysSo() throws {
        let temp = try TempFolder()
        let list = temp.url.appending(path: "notes.txt")
        try "just words\n".write(to: list, atomically: false, encoding: .utf8)
        #expect(Checksum.verify(list, control: JobControl()).hasPrefix("No checksums"))
    }
}
