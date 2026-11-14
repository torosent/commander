import Darwin
import Foundation
import Testing
@testable import CommanderCore

/// Changes a few bytes of a copy in place, as a bad drive or cable would.
private func spoil(_ url: URL) {
    let handle = try? FileHandle(forUpdating: url)
    try? handle?.seek(toOffset: 1000)
    try? handle?.write(contentsOf: Data([0xFF, 0x00, 0xFF]))
    try? handle?.close()
}

/// Verify Copies, against real files on disk images, since a copy within one volume is a clone and isn't checked.
@Suite struct VerifyTests {
    private func leftovers(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(".commander") }
    }

    @Test func aCopyToAnotherVolumeIsReadBackAndCounted() throws {
        let temp = try TempFolder()
        let source = temp.url.appending(path: "a")
        try random(3_000_000).write(to: source)
        let image = try DiskImage(format: "APFS")
        let target = image.mount.appending(path: "a")
        var engine = CopyEngine(verifies: true)
        let checked = Locked(false)
        engine.beforeCheck = { _ in checked.set(true) }
        _ = try engine.copy(source, to: target, conflict: .skip)
        #expect(checked.value)
        #expect(try Data(contentsOf: target) == Data(contentsOf: source))
        // Written once and read back once.
        #expect(engine.control.snapshot.bytes == 6_000_000)
    }

    @Test func aMoveBetweenTwoImagesIsCheckedBeforeTheSourceGoes() throws {
        let from = try DiskImage(format: "APFS")
        let into = try DiskImage(format: "Case-sensitive APFS")
        let source = from.mount.appending(path: "a")
        let bytes = random(2_000_000)
        try bytes.write(to: source)
        var engine = CopyEngine(verifies: true)
        let sourceThere = Locked(false)
        engine.beforeCheck = { _ in sourceThere.set(FileNames.exists(source)) }
        _ = try engine.move(source, to: into.mount.appending(path: "a"), conflict: .skip)
        #expect(sourceThere.value)
        #expect(!FileNames.exists(source))
        #expect(try Data(contentsOf: into.mount.appending(path: "a")) == bytes)
    }

    @Test func aCopyThatChangedIsRemovedAndTheOldFileKept() throws {
        let temp = try TempFolder()
        let source = temp.url.appending(path: "a")
        try random(100_000).write(to: source)
        let image = try DiskImage(format: "APFS")
        let target = image.mount.appending(path: "a")
        try Data("original".utf8).write(to: target)
        var engine = CopyEngine(verifies: true)
        engine.beforeCheck = { spoil($0) }
        #expect(throws: OperationError.self) { _ = try engine.copy(source, to: target, conflict: .replace) }
        #expect(try String(contentsOf: target, encoding: .utf8) == "original")
        #expect(leftovers(image.mount).isEmpty)
    }

    @Test func aMoveWhoseCopyChangedKeepsItsSource() throws {
        let temp = try TempFolder()
        let source = temp.url.appending(path: "a")
        let bytes = random(100_000)
        try bytes.write(to: source)
        let image = try DiskImage(format: "APFS")
        var engine = CopyEngine(verifies: true)
        engine.beforeCheck = { spoil($0) }
        #expect(throws: OperationError.self) { _ = try engine.move(source, to: image.mount.appending(path: "a"), conflict: .skip) }
        #expect(try Data(contentsOf: source) == bytes)
        #expect(!FileNames.exists(image.mount.appending(path: "a")))
        #expect(leftovers(image.mount).isEmpty)
    }

    @Test func aBadFileInAFolderFailsAloneAndTheRestCarryOn() throws {
        let temp = try TempFolder()
        let tree = try temp.folder("tree")
        try random(50_000).write(to: tree.appending(path: "bad"))
        try random(50_000).write(to: tree.appending(path: "good"))
        let image = try DiskImage(format: "APFS")
        var engine = CopyEngine(verifies: true)
        engine.beforeCheck = { url in
            // The copy waits under a temporary name, so the source being checked tells which file it is.
            if try! Data(contentsOf: url) == Data(contentsOf: tree.appending(path: "bad")) { spoil(url) }
        }
        let target = image.mount.appending(path: "tree", directoryHint: .isDirectory)
        let report = try engine.copy(tree, to: target, conflict: .skip)
        #expect(report.failures.map(\.name) == ["bad"])
        #expect(try Data(contentsOf: target.appending(path: "good")) == Data(contentsOf: tree.appending(path: "good")))
        #expect(!FileNames.exists(target.appending(path: "bad")))
    }

    @Test func aCloneIsNotReadBack() throws {
        let temp = try TempFolder()
        let source = try temp.file("a", bytes: 100_000)
        var engine = CopyEngine(verifies: true)
        let checked = Locked(false)
        engine.beforeCheck = { _ in checked.set(true) }
        _ = try engine.copy(source, to: temp.url.appending(path: "b"), conflict: .skip)
        #expect(!checked.value)
        #expect(engine.control.snapshot.bytes == 100_000)
    }

    @Test func aLinkIsNotFollowedToBeChecked() throws {
        let temp = try TempFolder()
        let file = try temp.file("file", bytes: 10)
        let link = temp.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let image = try DiskImage(format: "APFS")
        var engine = CopyEngine(verifies: true)
        let checked = Locked(false)
        engine.beforeCheck = { _ in checked.set(true) }
        _ = try engine.copy(link, to: image.mount.appending(path: "link"), conflict: .skip)
        #expect(!checked.value)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: image.mount.appending(path: "link").path) == file.path)
    }

    @Test func stoppingMidCheckLeavesTheFileNotCopied() throws {
        let temp = try TempFolder()
        let source = temp.url.appending(path: "a")
        let bytes = random(2_000_000)
        try bytes.write(to: source)
        let image = try DiskImage(format: "APFS")
        var engine = CopyEngine(verifies: true)
        let control = engine.control
        engine.beforeCheck = { _ in control.cancel() }
        #expect(throws: OperationError.cancelled) { _ = try engine.move(source, to: image.mount.appending(path: "a"), conflict: .skip) }
        #expect(try Data(contentsOf: source) == bytes)
        #expect(!FileNames.exists(image.mount.appending(path: "a")))
        #expect(leftovers(image.mount).isEmpty)
    }

    @Test func aVerifiedJobCountsEachByteTwice() throws {
        let temp = try TempFolder()
        let source = try temp.file("a", bytes: 1_000_000)
        let image = try DiskImage(format: "APFS")
        let entry = try #require(LocalSource.entry(source))
        let preview = try OperationPreview.plan(.copy, sources: [entry], into: image.mount)
        let control = JobControl()
        let report = JobQueue.perform(preview, .skip, control, verifies: true)
        #expect(report.succeeded == 1)
        #expect(control.snapshot.total == 2_000_000)
        #expect(control.snapshot.bytes == 2_000_000)
    }
}
