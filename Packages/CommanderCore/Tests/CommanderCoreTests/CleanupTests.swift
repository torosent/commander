import Foundation
import Testing
@testable import CommanderCore

private let big = 2_000_000

private func suggestions(_ home: TempFolder) -> [CleanupItem] {
    CleanupScanner(home: home.url).suggestions()
}

@Suite struct CleanupScannerTests {
    @Test func appCachesAreSuggestedButNotApplesOwn() throws {
        let home = try TempFolder()
        try home.file("Library/Caches/Homebrew/bottle.tar.gz", bytes: big)
        try home.file("Library/Caches/com.apple.Safari/cache.db", bytes: big)
        try home.file("Library/Caches/tiny/a", bytes: 10)
        let found = suggestions(home)
        #expect(found.map(\.url.lastPathComponent) == ["Homebrew"])
        #expect(found.first?.risk == .rebuilds)
        #expect(found.first?.size ?? 0 >= Int64(big))
    }

    @Test func aBuildFolderCountsOnlyBesideWhatMadeIt() throws {
        let home = try TempFolder()
        try home.file("projects/app/package.json")
        try home.file("projects/app/node_modules/lib/index.js", bytes: big)
        try home.file("projects/app/dist/app.js", bytes: big)
        try home.file("projects/notes/node_modules/kept-by-hand", bytes: big)
        try home.file("projects/py/.venv/pyvenv.cfg", bytes: big)
        let found = suggestions(home)
        let paths = found.map { $0.url.path }
        #expect(paths.contains { $0.hasSuffix("app/node_modules") })
        #expect(paths.contains { $0.hasSuffix("py/.venv") })
        #expect(!paths.contains { $0.hasSuffix("notes/node_modules") })
        #expect(found.first { $0.url.lastPathComponent == "dist" }?.risk == .yours)
    }

    @Test func aBuildDeeperThanTheLimitIsLeftAlone() throws {
        let home = try TempFolder()
        try home.file("projects/a/b/c/d/package.json")
        try home.file("projects/a/b/c/d/node_modules/x", bytes: big)
        #expect(suggestions(home).isEmpty)
    }

    @Test func aLinkIsNeverSuggestedOrFollowed() throws {
        let home = try TempFolder()
        let elsewhere = try TempFolder()
        try elsewhere.file("precious/data", bytes: big)
        try FileManager.default.createDirectory(at: home.url.appending(path: "Library/Caches"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.url.appending(path: "Library/Caches/linked"), withDestinationURL: elsewhere.url.appending(path: "precious"))
        try home.file("Library/Caches/real/x", bytes: big)
        let found = suggestions(home)
        #expect(found.map(\.url.lastPathComponent) == ["real"])
    }

    @Test func theNewestVersionIsKept() throws {
        let home = try TempFolder()
        for version in ["1.9.0", "1.10.0", "1.2.0"] { try home.file(".copilot/pkg/darwin-arm64/\(version)/bin", bytes: big) }
        let found = suggestions(home)
        #expect(found.map(\.url.lastPathComponent).sorted() == ["1.2.0", "1.9.0"])
    }

    @Test func installersAreYoursAndOtherDownloadsAreLeftOut() throws {
        let home = try TempFolder()
        try home.file("Downloads/Tool.dmg", bytes: big)
        try home.file("Downloads/Thesis.pdf", bytes: big)
        let found = suggestions(home)
        #expect(found.map(\.url.lastPathComponent) == ["Tool.dmg"])
        #expect(found.first?.risk == .yours)
    }

    @Test func theLargestFolderListedIsTheOneThatExplainsTheSize() throws {
        let root = try TempFolder()
        try root.file("Movies/Trips/2024/a.mov", bytes: big)
        try root.file("Movies/Trips/2024/b.mov", bytes: big)
        try root.file("Music/one.mp3", bytes: big * 3)
        try root.file("Notes/small.txt", bytes: 10)
        let found = CleanupScanner(home: root.url).largest(in: root.url, floor: Int64(big))
        // Trips and Movies are only 2024, and Music is only its file, so none of them is listed.
        #expect(found.map(\.url.lastPathComponent) == ["one.mp3", "2024", "a.mov", "b.mov"])
    }
}

@MainActor
@Suite struct CleanupSessionTests {
    @Test func onlyRebuildableItemsStartChosen() async throws {
        let home = try TempFolder()
        try home.file("Library/Caches/Homebrew/x", bytes: big)
        try home.file("Downloads/Tool.pkg", bytes: big)
        let session = CleanupSession(here: home.url.appending(path: "Notes"), home: home.url)
        await session.finished()
        #expect(session.chosenItems.map(\.url.lastPathComponent) == ["Homebrew"])
    }

    @Test func somethingInsideAChosenFolderGoesWithIt() async throws {
        let home = try TempFolder()
        try home.file("Library/Caches/Homebrew/x", bytes: big)
        try home.file("Library/Caches/Homebrew/y", bytes: big)
        let session = CleanupSession(here: home.url.appending(path: "Library"), home: home.url)
        await session.finished()
        // The largest list mustn't repeat what a suggestion already covers.
        #expect(session.largest.allSatisfy { !$0.url.path.contains("Homebrew") })
        #expect(session.preview.items.count == 1)
    }

    @Test func aGroupIsChosenWholeAndThenClearedWhole() async throws {
        let home = try TempFolder()
        try home.file("Library/Caches/Homebrew/x", bytes: big)
        try home.file("Downloads/One.dmg", bytes: big)
        try home.file("Downloads/Two.pkg", bytes: big)
        let session = CleanupSession(here: home.url, home: home.url)
        await session.finished()
        session.cursor = session.rows.firstIndex { $0.group == "Your files" }!
        session.toggleGroup()
        #expect(session.chosen.count == 3)
        session.toggleGroup()
        #expect(session.chosenItems.map(\.url.lastPathComponent) == ["Homebrew"])
        session.invertChoice()
        #expect(session.chosen.count == 2)
        session.chooseNone()
        #expect(session.chosen.isEmpty)
        session.chooseAll()
        #expect(session.chosen.count == 3)
    }

    @Test func theLargestListCanLookInThePanelsFolderInstead() async throws {
        let home = try TempFolder()
        let here = try home.folder("projects")
        let session = CleanupSession(here: here, home: home.url)
        #expect(session.hasScopeChoice)
        #expect(session.folder == home.url)
        session.isLargestInHome = false
        #expect(session.folder == here)
        #expect(session.isMeasuring)
        await session.finished()
        #expect(!session.isMeasuring)
        #expect(!CleanupSession(here: home.url, home: home.url).hasScopeChoice)
    }

    @Test func emptyingTheTrashRemovesOnlyWhatWasShown() async throws {
        let home = try TempFolder()
        try home.file(".Trash/old/a", bytes: big)
        try home.file(".Trash/older.zip", bytes: big)
        let session = CleanupSession(here: home.url, home: home.url)
        await session.finished()
        #expect(session.trash.count == 2)
        #expect(session.trashSize >= Int64(big * 2))
        let late = try home.file(".Trash/arrived-later", bytes: 10)
        let jobs = JobQueue()
        jobs.add(session.trashPreview, choice: .replace)
        await jobs.finished()
        let left = try FileManager.default.contentsOfDirectory(atPath: home.url.appending(path: ".Trash").path)
        #expect(left == [late.lastPathComponent])
    }
}

@Suite struct VolumeTrashTests {
    @Test func theTrashIncludesThisUsersTrashOnOtherVolumes() throws {
        let home = try TempFolder()
        let volume = try TempFolder()
        try home.file(".Trash/old.txt", bytes: 5)
        try volume.file(".Trashes/\(getuid())/there.txt", bytes: 5)
        try volume.file(".Trashes/0/someone-else.txt", bytes: 5)
        let names = CleanupScanner(home: home.url).trashContents(volumes: [volume.url, URL(filePath: "/")]).map(\.fileName).sorted()
        #expect(names == ["old.txt", "there.txt"])
    }
}
