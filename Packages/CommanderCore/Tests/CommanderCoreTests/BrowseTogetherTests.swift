import Foundation
import Testing
@testable import CommanderCore

@MainActor
@Suite struct BrowseTogetherTests {
    private func setup(left: URL, right: URL) async -> Workspace {
        let app = Workspace(left: left, right: right)
        for panel in app.panels {
            panel.refresh()
            await panel.loaded()
        }
        app.toggleBrowseTogether()
        return app
    }

    private func open(_ name: String, in app: Workspace) async throws {
        let panel = app.active
        panel.setCursor(try #require(panel.rows.firstIndex { $0.fileName == name }))
        panel.openCursor()
        await app.followed()
    }

    private func path(_ panel: Panel) -> String? { FileNames.realPath(panel.location) }

    @Test func stepsInAndOutTogether() async throws {
        let temp = try TempFolder()
        try temp.folder("L/sub/inner")
        try temp.folder("R/sub/inner")
        let app = await setup(left: temp.url.appending(path: "L"), right: temp.url.appending(path: "R"))
        try await open("sub", in: app)
        try await open("inner", in: app)
        #expect(path(app.panels[1]) == FileNames.realPath(temp.url.appending(path: "R/sub/inner")))
        app.active.goUp()
        await app.followed()
        #expect(path(app.panels[1]) == FileNames.realPath(temp.url.appending(path: "R/sub")))
        // The other panel leads just as well.
        app.switchPanel()
        try await open("inner", in: app)
        #expect(path(app.panels[0]) == FileNames.realPath(temp.url.appending(path: "L/sub/inner")))
        #expect(app.isBrowsingTogether)
    }

    @Test func aMissingFolderEndsThePairingAndStays() async throws {
        let temp = try TempFolder()
        try temp.folder("L/only")
        try temp.folder("R")
        let app = await setup(left: temp.url.appending(path: "L"), right: temp.url.appending(path: "R"))
        try await open("only", in: app)
        #expect(!app.isBrowsingTogether)
        #expect(path(app.panels[1]) == FileNames.realPath(temp.url.appending(path: "R")))
        #expect(app.message?.contains("no folder named only") == true)
    }

    @Test func aJumpEndsThePairing() async throws {
        let temp = try TempFolder()
        try temp.folder("L/sub")
        try temp.folder("R/sub")
        let app = await setup(left: temp.url.appending(path: "L"), right: temp.url.appending(path: "R"))
        try await open("sub", in: app)
        app.active.goBack()
        await app.followed()
        #expect(!app.isBrowsingTogether)
        #expect(path(app.panels[1]) == FileNames.realPath(temp.url.appending(path: "R/sub")))
    }

    @Test func changingTabEndsThePairing() async throws {
        let temp = try TempFolder()
        try temp.folder("L")
        try temp.folder("R")
        let app = await setup(left: temp.url.appending(path: "L"), right: temp.url.appending(path: "R"))
        app.panels[1].newTab()
        #expect(!app.isBrowsingTogether)
    }

    @Test func caseMattersOnlyWhereTheOtherVolumeSaysSo() async throws {
        let temp = try TempFolder()
        let image = try DiskImage(format: "Case-sensitive APFS")
        try temp.folder("L/Docs")
        try FileManager.default.createDirectory(at: image.mount.appending(path: "docs"), withIntermediateDirectories: true)
        // Into the case-sensitive image, Docs doesn't find docs.
        let app = await setup(left: temp.url.appending(path: "L"), right: image.mount)
        try await open("Docs", in: app)
        #expect(!app.isBrowsingTogether)
        // Into the ordinary volume, docs finds Docs.
        let back = await setup(left: image.mount, right: temp.url.appending(path: "L"))
        try await open("docs", in: back)
        #expect(back.isBrowsingTogether)
        #expect(back.panels[1].location.lastPathComponent == "Docs")
    }

    private func zip(_ folder: URL, to archive: URL) throws {
        _ = try ArchiveWriter().compress([folder], to: archive, format: .zip)
    }

    @Test func followsIntoAnArchiveOfTheSameName() async throws {
        let temp = try TempFolder()
        try temp.file("src/inner/f")
        try temp.folder("L")
        try temp.folder("R")
        try zip(temp.url.appending(path: "src/inner"), to: temp.url.appending(path: "L/a.zip"))
        try zip(temp.url.appending(path: "src/inner"), to: temp.url.appending(path: "R/a.zip"))
        let app = await setup(left: temp.url.appending(path: "L"), right: temp.url.appending(path: "R"))
        try await open("a.zip", in: app)
        try await open("inner", in: app)
        #expect(app.isBrowsingTogether)
        #expect(app.panels[1].isInsideArchive)
        #expect(app.panels[1].location.lastPathComponent == "inner")
    }

    @Test func anArchiveInsideAnArchiveIsntFollowedInto() async throws {
        let temp = try TempFolder()
        try temp.file("src/inner/f")
        try temp.folder("L")
        try temp.folder("R")
        try temp.folder("pack")
        try zip(temp.url.appending(path: "src/inner"), to: temp.url.appending(path: "L/b.zip"))
        try zip(temp.url.appending(path: "src/inner"), to: temp.url.appending(path: "pack/b.zip"))
        try zip(temp.url.appending(path: "pack"), to: temp.url.appending(path: "R/outer.zip"))
        let app = Workspace(left: temp.url.appending(path: "L"), right: temp.url.appending(path: "R/outer.zip"))
        for panel in app.panels {
            panel.refresh()
            await panel.loaded()
        }
        app.panels[1].setCursor(try #require(app.panels[1].rows.firstIndex { $0.fileName == "pack" }))
        app.panels[1].openCursor()
        await app.panels[1].loaded()
        #expect(app.panels[1].rows.contains { $0.fileName == "b.zip" })
        app.toggleBrowseTogether()
        try await open("b.zip", in: app)
        #expect(!app.isBrowsingTogether)
        #expect(app.panels[1].location.lastPathComponent == "pack")
    }

    @Test func aPanelSlowToListEndsThePairing() async throws {
        let temp = try TempFolder()
        try temp.folder("L/sub/inner")
        try temp.folder("R/sub/inner")
        let app = Workspace(left: temp.url.appending(path: "L"), right: temp.url.appending(path: "R"), source: SleepySource(slow: "/R/sub"))
        for panel in app.panels {
            panel.refresh()
            await panel.loaded()
        }
        app.followLimit = .milliseconds(200)
        app.toggleBrowseTogether()
        // The other panel follows into R/sub, which takes a second to list, so the next step can't wait for it.
        app.active.setCursor(try #require(app.active.rows.firstIndex { $0.fileName == "sub" }))
        app.active.openCursor()
        await app.active.loaded()
        for _ in 0..<500 where app.panels[1].location.lastPathComponent != "sub" {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(app.panels[1].isLoading)
        app.active.setCursor(try #require(app.active.rows.firstIndex { $0.fileName == "inner" }))
        app.active.openCursor()
        await app.followed()
        #expect(!app.isBrowsingTogether)
        #expect(app.message == "Browse Together ended, because the other panel is taking too long to list its folder.")
    }

    @Test func notOfferedWithResults() async throws {
        let temp = try TempFolder()
        try temp.file("L/a")
        try temp.folder("R")
        let app = Workspace(left: temp.url.appending(path: "L"), right: temp.url.appending(path: "R"))
        app.panels[0].refresh()
        await app.panels[0].loaded()
        app.showAllFiles()
        app.toggleBrowseTogether()
        #expect(!app.isBrowsingTogether)
    }
}

/// Lists like the real thing, but takes a second over any folder whose path ends in `slow`, as a sleeping drive would.
private struct SleepySource: FileSource {
    let slow: String
    private let real = RoutedSource()

    func list(_ url: URL, sort: FileSort, details: ListingDetails) async throws(ListingError) -> Listing {
        if url.path.hasSuffix(slow) { try? await Task.sleep(for: .seconds(1)) }
        return try await real.list(url, sort: sort, details: details)
    }

    func watch(_ url: URL, onChange: @escaping @Sendable (FolderChange) -> Void) -> (any FileWatch)? { nil }
}
