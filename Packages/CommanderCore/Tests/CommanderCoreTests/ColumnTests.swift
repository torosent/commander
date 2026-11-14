import Darwin
import Foundation
import Testing
@testable import CommanderCore

@Suite struct ColumnValueTests {
    @Test func extraValuesAreReadOnlyWhenAskedFor() async throws {
        let temp = try TempFolder()
        let file = try temp.file("notes.md")
        chmod(file.path, 0o640)
        let plain = try await LocalSource().list(temp.url, sort: FileSort()).entries[0]
        #expect(plain.created == nil)
        #expect(plain.permissions == nil)
        let full = try await LocalSource().list(temp.url, sort: FileSort(), details: [.created, .permissions]).entries[0]
        #expect(full.created != nil)
        #expect(full.permissions == 0o640)
    }

    @Test func aLinksOwnPermissionsAreShown() async throws {
        let temp = try TempFolder()
        let target = try temp.file("target")
        chmod(target.path, 0o600)
        try FileManager.default.createSymbolicLink(at: temp.url.appending(path: "link"), withDestinationURL: target)
        let entries = try await LocalSource().list(temp.url, sort: FileSort(), details: .permissions).entries
        let link = try #require(entries.first { $0.fileName == "link" })
        #expect(link.permissions != 0o600)
    }

    @Test func kindComesFromTheExtension() {
        func kind(_ name: String, folder: Bool = false, link: Bool = false) -> String {
            FileEntry(url: URL(filePath: "/x/\(name)"), fileName: name, size: nil, modified: nil, isDirectory: folder, isSymlink: link).kind
        }
        #expect(kind("photo.jpg") == "JPEG image")
        #expect(kind("docs", folder: true) == "Folder")
        #expect(kind("docs", folder: true, link: true) == "Alias")
        #expect(kind("README") == "Document")
        #expect(kind("thing.zzqx") == "ZZQX File")
        #expect(kind("backup.tar.gz") == kind("backup.gz"))
    }

    @Test func eachNewColumnSorts() {
        func entry(_ name: String, created: TimeInterval, mode: UInt16) -> FileEntry {
            var entry = FileEntry(url: URL(filePath: "/x/\(name)"), fileName: name, size: nil, modified: nil, isDirectory: false)
            entry.created = Date(timeIntervalSince1970: created)
            entry.permissions = mode
            return entry
        }
        let entries = [entry("b.txt", created: 3, mode: 0o644), entry("a.png", created: 1, mode: 0o755), entry("c.md", created: 2, mode: 0o600)]
        #expect(FileSort(key: .created).sorted(entries).map(\.fileName) == ["a.png", "c.md", "b.txt"])
        #expect(FileSort(key: .permissions).sorted(entries).map(\.fileName) == ["c.md", "b.txt", "a.png"])
        let byKind = FileSort(key: .kind).sorted(entries)
        #expect(byKind.map(\.kind) == byKind.map(\.kind).sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        // The same order as comparing one pair at a time, which previews use.
        #expect(byKind.map(\.fileName) == entries.sorted(by: FileSort(key: .kind).precedes).map(\.fileName))
        #expect(FileSort(key: .kind, ascending: false).sorted(entries).map(\.fileName) == byKind.reversed().map(\.fileName))
    }
}

@MainActor
@Suite struct ColumnWorkspaceTests {
    private func setup(_ temp: TempFolder) async throws -> Workspace {
        let app = Workspace(left: try temp.folder("a"), right: try temp.folder("b"))
        for panel in app.panels {
            panel.refresh()
            await panel.loaded()
        }
        return app
    }

    @Test func showingAColumnReadsItsValuesInBothPanels() async throws {
        let temp = try TempFolder()
        try temp.file("a/one")
        try temp.file("b/two")
        let app = try await setup(temp)
        var saved: [ExtraColumn] = []
        app.saveColumns = { saved = $0 }
        #expect(app.active.rows.last?.permissions == nil)
        app.toggleColumn(.permissions)
        for panel in app.panels {
            await panel.loaded()
            #expect(panel.rows.last?.permissions != nil)
        }
        app.toggleColumn(.created)
        #expect(app.columns == [.created, .permissions])
        #expect(saved == [.created, .permissions])
    }

    @Test func sortingByAHiddenColumnShowsItAndHidingItSortsByName() async throws {
        let temp = try TempFolder()
        let early = try temp.file("a/zzz")
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: early.path)
        try temp.file("a/aaa")
        let app = try await setup(temp)
        app.active.sort(by: .created)
        await app.active.loaded()
        #expect(app.columns == [.created])
        #expect(app.active.rows.dropFirst().map(\.fileName) == ["zzz", "aaa"])
        app.toggleColumn(.created)
        await app.active.loaded()
        #expect(app.active.tab.sort == FileSort())
        #expect(app.active.rows.dropFirst().map(\.fileName) == ["aaa", "zzz"])
    }

    @Test func resultsTabsReadTheValuesToo() async throws {
        let temp = try TempFolder()
        try temp.file("a/sub/found.md")
        let app = try await setup(temp)
        app.toggleColumn(.permissions)
        app.showAllFiles()
        await app.find?.finished()
        await app.active.loaded()
        #expect(app.active.rows.first { $0.fileName == "found.md" }?.permissions != nil)
    }
}
