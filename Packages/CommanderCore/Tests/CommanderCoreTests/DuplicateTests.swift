import Darwin
import Foundation
import Testing
@testable import CommanderCore

private func write(_ temp: TempFolder, _ name: String, _ data: Data) throws -> URL {
    let url = try temp.file(name)
    try data.write(to: url)
    return url
}

/// The path a walk reports, since the temporary folder is reached through a link.
private func real(_ url: URL) -> String {
    FileNames.realPath(url) ?? url.path
}

private func groups(_ root: URL, hidden: Bool = false) -> [[String]] {
    let found = DuplicateFinder(roots: [root], showHidden: hidden).run()
    var byGroup: [Int: [String]] = [:]
    for entry in found.entries {
        byGroup[found.duplicates.group[entry.url.path]!, default: []].append(entry.url.path.replacingOccurrences(of: real(root) + "/", with: ""))
    }
    return byGroup.values.map { $0.sorted() }.sorted { $0[0] < $1[0] }
}

@Suite struct DuplicateFinderTests {
    @Test func sameContentsGroupAndOtherFilesDont() throws {
        let temp = try TempFolder()
        let one = random(3000)
        try write(temp, "a.bin", one)
        try write(temp, "sub/b.bin", one)
        try write(temp, "other size.bin", one + Data([1]))
        try write(temp, "same size.bin", random(3000))
        let small = random(10)
        try write(temp, "x.txt", small)
        try write(temp, "deep/er/y.txt", small)
        #expect(groups(temp.url) == [["a.bin", "sub/b.bin"], ["deep/er/y.txt", "x.txt"]])
    }

    @Test func filesThatOnlyStartAlikeArentDuplicates() throws {
        let temp = try TempFolder()
        var one = random(DuplicateFinder.prefixSize + 5000)
        try write(temp, "one", one)
        one[one.count - 1] ^= 0xFF
        try write(temp, "two", one)
        #expect(groups(temp.url).isEmpty)
    }

    @Test func aGroupSplitsWhereTheContentsDiffer() throws {
        let temp = try TempFolder()
        let start = random(DuplicateFinder.prefixSize)
        let (endA, endB) = (random(100), random(100))
        for name in ["a1", "a2"] { try write(temp, name, start + endA) }
        for name in ["b1", "b2", "b3"] { try write(temp, name, start + endB) }
        #expect(groups(temp.url) == [["a1", "a2"], ["b1", "b2", "b3"]])
    }

    @Test func aLargeSetThatOnlyStartsAlikeIsSortedByWholeHash() throws {
        let temp = try TempFolder()
        let start = random(DuplicateFinder.prefixSize)
        let (endA, endB, endC) = (random(100), random(100), random(100))
        // Whichever file the first pass starts from, more than eight are left over, so those are hashed in full.
        for index in 0..<3 { try write(temp, "a\(index)", start + endA) }
        for index in 0..<5 { try write(temp, "b\(index)", start + endB) }
        for index in 0..<5 { try write(temp, "c\(index)", start + endC) }
        for index in 0..<3 { try write(temp, "d\(index)", start + random(100)) }
        let found = groups(temp.url)
        #expect(found.map(\.count).sorted() == [3, 5, 5])
        #expect(found.allSatisfy { group in group.allSatisfy { $0.hasPrefix(String(group[0].prefix(1))) } })
    }

    @Test func hardLinksAreOneFile() throws {
        let temp = try TempFolder()
        let data = random(500)
        let original = try write(temp, "original", data)
        #expect(link(original.path, temp.url.appending(path: "linked").path) == 0)
        #expect(groups(temp.url).isEmpty)
        try write(temp, "copy", data)
        let found = groups(temp.url)
        #expect(found.count == 1)
        #expect(found.first?.count == 2)
        #expect(found.first?.contains("copy") == true)
    }

    @Test func emptyFilesLinksAndPackagesAreLeftOut() throws {
        let temp = try TempFolder()
        try temp.file("empty one", bytes: 0)
        try temp.file("empty two", bytes: 0)
        let data = random(200)
        let real = try write(temp, "real", data)
        try FileManager.default.createSymbolicLink(at: temp.url.appending(path: "link"), withDestinationURL: real)
        try write(temp, "Thing.app/inside", data)
        #expect(groups(temp.url).isEmpty)
    }

    @Test func hiddenFilesCountOnlyWhenShown() throws {
        let temp = try TempFolder()
        let data = random(200)
        try write(temp, "seen", data)
        try write(temp, ".hidden", data)
        try write(temp, ".folder/inside", data)
        #expect(groups(temp.url).isEmpty)
        #expect(groups(temp.url, hidden: true) == [[".folder/inside", ".hidden", "seen"]])
    }

    @Test func clonesAreTaggedAndFreeNothing() throws {
        let temp = try TempFolder()
        let data = random(40_000)
        let original = try write(temp, "original", data)
        let clone = temp.url.appending(path: "clone")
        #expect(copyfile(original.path, clone.path, nil, copyfile_flags_t(COPYFILE_CLONE_FORCE)) == 0, "The temp folder needs APFS")
        var found = DuplicateFinder(roots: [URL(filePath: real(temp.url))], showHidden: false).run()
        #expect(found.entries.count == 2)
        #expect(found.duplicates.clones == [real(original), real(clone)])
        #expect(found.duplicates.total == 0)
        // A real copy is space that can be freed. The clones still share theirs.
        try write(temp, "copy", data)
        found = DuplicateFinder(roots: [URL(filePath: real(temp.url))], showHidden: false).run()
        #expect(found.entries.count == 3)
        #expect(found.duplicates.clones == [real(original), real(clone)])
        #expect(found.duplicates.total == 40_000)
    }

    @Test func aChangedCloneIsntAClone() throws {
        let temp = try TempFolder()
        let data = random(40_000)
        let original = try write(temp, "original", data)
        let clone = temp.url.appending(path: "clone")
        #expect(copyfile(original.path, clone.path, nil, copyfile_flags_t(COPYFILE_CLONE_FORCE)) == 0)
        // Rewritten with the same bytes, so it's still a duplicate but no longer shares its blocks.
        try data.write(to: clone)
        let found = DuplicateFinder(roots: [URL(filePath: real(temp.url))], showHidden: false).run()
        #expect(found.entries.count == 2)
        #expect(found.duplicates.clones.isEmpty)
        #expect(found.duplicates.total == 40_000)
    }

    @Test func theGroupThatFreesMostComesFirst() throws {
        let temp = try TempFolder()
        let small = random(100)
        for name in ["s1", "s2", "s3"] { try write(temp, name, small) }
        let big = random(5000)
        for name in ["b1", "b2"] { try write(temp, name, big) }
        let found = DuplicateFinder(roots: [URL(filePath: real(temp.url))], showHidden: false).run()
        let first = try #require(found.entries.first { found.duplicates.group[$0.url.path] == 0 })
        #expect(first.size == 5000)
        #expect(found.duplicates.frees == [0: 5000, 1: 200])
    }

    @Test func stoppingGivesNothing() throws {
        let temp = try TempFolder()
        let data = random(100)
        for name in ["a", "b"] { try write(temp, name, data) }
        let control = JobControl()
        control.cancel()
        #expect(DuplicateFinder(roots: [URL(filePath: real(temp.url))], showHidden: false, control: control).run().entries.isEmpty)
    }
}

@MainActor
@Suite struct DuplicateTabTests {
    private func setup(_ temp: TempFolder) async throws -> Workspace {
        let app = Workspace(left: try temp.folder("a"), right: try temp.folder("b"))
        for panel in app.panels {
            panel.refresh()
            await panel.loaded()
        }
        return app
    }

    private func dated(_ url: URL, _ seconds: TimeInterval) throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: seconds)], ofItemAtPath: url.path)
    }

    @Test func findDuplicatesOpensAGroupedTab() async throws {
        let temp = try TempFolder()
        let data = random(300)
        try write(temp, "a/x/same.txt", data)
        try write(temp, "a/y/same.txt", data)
        try write(temp, "a/alone.txt", random(300))
        let app = try await setup(temp)
        app.findDuplicates()
        await app.find?.finished()
        await app.active.loaded()
        #expect(app.active.tab.title == "Duplicates in a")
        #expect(app.active.rows.map(\.fileName) == ["same.txt", "same.txt"])
        #expect(app.active.findStatus == "1 group · \(FileSize.format(300)) could be freed")
        #expect(app.active.duplicateNote(at: 0)?.startsGroup == true)
        #expect(app.active.duplicateNote(at: 1)?.startsGroup == false)
        #expect(app.find?.summary?.hasPrefix("2 items found") == true)
    }

    @Test func extraCopiesAreMarkedKeepingTheOldest() async throws {
        let temp = try TempFolder()
        let data = random(300)
        let old = try write(temp, "a/old", data)
        let mid = try write(temp, "a/mid", data)
        let new = try write(temp, "a/new", data)
        try dated(old, 1_000_000)
        try dated(mid, 2_000_000)
        try dated(new, 3_000_000)
        let app = try await setup(temp)
        app.findDuplicates()
        await app.find?.finished()
        await app.active.loaded()
        app.active.markExtraCopies()
        #expect(Set(app.active.selectionEntries.map(\.url.path)) == [real(mid), real(new)])
        app.active.markExtraCopies(keepNewest: true)
        #expect(Set(app.active.selectionEntries.map(\.url.path)) == [real(old), real(mid)])
    }

    @Test func trashingExtraCopiesPreviewsByPathAndLeavesNoLoneGroup() async throws {
        let temp = try TempFolder()
        let data = random(300)
        let name = "commander-duplicate-\(UUID().uuidString)"
        let keep = try write(temp, "a/x/\(name)", data)
        let extra = try write(temp, "a/y/\(name)", data)
        try dated(keep, 1_000_000)
        try dated(extra, 2_000_000)
        let app = try await setup(temp)
        app.findDuplicates()
        await app.find?.finished()
        await app.active.loaded()
        app.active.markExtraCopies()
        app.begin(.trash)
        await app.planned()
        let pending = try #require(app.pending)
        #expect(pending.preview.items.map(\.source.url.path) == [real(extra)])
        // Both rows share a name, and only the marked one shows as leaving.
        let states = app.active.rows.map { app.active.previewState(of: $0) }
        #expect(states.count { $0 == .leaving } == 1)
        #expect(app.active.previewState(of: try #require(app.active.rows.first { $0.url.path == real(keep) })) == nil)
        app.runOperation()
        await app.jobs.finished()
        await app.active.loaded()
        try? FileManager.default.removeItem(at: FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash/\(name)"))
        #expect(FileManager.default.fileExists(atPath: keep.path))
        #expect(!FileManager.default.fileExists(atPath: extra.path))
        // One copy is left, which isn't a duplicate of anything now.
        #expect(app.active.rows.isEmpty)
    }

    @Test func aCopyChangedSinceTheSearchLeavesItsGroup() async throws {
        let temp = try TempFolder()
        let data = random(300)
        try write(temp, "a/one", data)
        let two = try write(temp, "a/two", data)
        let app = try await setup(temp)
        app.findDuplicates()
        await app.find?.finished()
        await app.active.loaded()
        #expect(app.active.rows.count == 2)
        // Edited since, so it may hold work the other copy doesn't, and nothing should offer to trash either.
        try (data + Data([1])).write(to: two)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)], ofItemAtPath: two.path)
        app.active.refresh()
        await app.active.loaded()
        #expect(app.active.rows.isEmpty)
        #expect(app.active.tab.results?.duplicates?.groupCount == 0)
    }

    @Test func trashFromTheRightClickMenuPreviewsItsRows() async throws {
        let temp = try TempFolder()
        let data = random(300)
        try write(temp, "a/x/same", data)
        try write(temp, "a/y/same", data)
        let app = try await setup(temp)
        app.findDuplicates()
        await app.find?.finished()
        await app.active.loaded()
        let row = try #require(app.active.rows.first)
        app.begin(.trash, entries: [row])
        await app.planned()
        #expect(app.pending?.source === app.active)
        #expect(app.active.rows.map { app.active.previewState(of: $0) }.count { $0 == .leaving } == 1)
        app.cancelOperation()
    }

    @Test func movingAndDeletingFromDuplicatesAreStillRefused() async throws {
        let temp = try TempFolder()
        let data = random(300)
        try write(temp, "a/one", data)
        try write(temp, "a/two", data)
        let app = try await setup(temp)
        app.findDuplicates()
        await app.find?.finished()
        await app.active.loaded()
        app.active.markAll()
        for kind in [OperationKind.move, .delete] {
            app.begin(kind)
            await app.planned()
            #expect(app.pending == nil)
        }
    }
}
