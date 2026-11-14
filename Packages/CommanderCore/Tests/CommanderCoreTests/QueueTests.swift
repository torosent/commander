import Foundation
import Testing
@testable import CommanderCore

private func hidden(in folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(".commander") }
}

@Suite struct PauseTests {
    @Test func aPausedCopyHoldsBetweenBlocksThenFinishesWhole() throws {
        let temp = try TempFolder()
        let data = random(3_000_000)
        let source = try temp.file("big")
        try data.write(to: source)
        let image = try DiskImage(format: "APFS")
        let target = image.mount.appending(path: "big")
        let control = JobControl()
        var engine = CopyEngine(control: control)
        let checked = Locked<(heldStill: Bool, nameFree: Bool, tempThere: Bool)?>(nil)
        let started = Locked(false)
        engine.onProgress = {
            guard !started.value else { return }
            started.set(true)
            control.pause()
            DispatchQueue.global().async {
                let before = control.snapshot.bytes
                Thread.sleep(forTimeInterval: 0.3)
                // Nothing at the real name while paused, and no bytes moving.
                checked.set((control.snapshot.bytes == before, !FileNames.exists(target), !hidden(in: image.mount).isEmpty))
                control.resume()
            }
        }
        _ = try engine.copy(source, to: target, conflict: .skip)
        let result = try #require(checked.value)
        #expect(result.heldStill)
        #expect(result.nameFree)
        #expect(result.tempThere)
        #expect(try Data(contentsOf: target) == data)
        #expect(hidden(in: image.mount).isEmpty)
    }

    @Test func stoppingAPausedCopyLeavesNothing() throws {
        let temp = try TempFolder()
        let source = try temp.file("big", bytes: 3_000_000)
        let image = try DiskImage(format: "APFS")
        let target = image.mount.appending(path: "big")
        let control = JobControl()
        var engine = CopyEngine(control: control)
        let started = Locked(false)
        engine.onProgress = {
            guard !started.value else { return }
            started.set(true)
            control.pause()
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { control.cancel() }
        }
        #expect(throws: OperationError.cancelled) { _ = try engine.copy(source, to: target, conflict: .skip) }
        #expect(!FileNames.exists(target))
        #expect(hidden(in: image.mount).isEmpty)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }
}

@MainActor
@Suite struct QueueTests {
    private func copy(_ temp: TempFolder, _ name: String, into folder: URL) throws -> OperationPreview {
        let file = try temp.file(name, bytes: 10)
        return try OperationPreview.plan(.copy, sources: [LocalSource.entry(file)!], into: folder)
    }

    @Test func aWaitingJobCanGoFirstOrBeCancelledWhileTheFirstIsPaused() async throws {
        let temp = try TempFolder()
        let out = try temp.folder("out")
        let queue = JobQueue()
        var finished: [String] = []
        queue.onFinish = { report in finished.append(report.transfers.first?.to.lastPathComponent ?? "") }
        queue.add(try copy(temp, "first", into: out), choice: .skip)
        queue.pauseCurrent()
        queue.add(try copy(temp, "second", into: out), choice: .skip)
        queue.add(try copy(temp, "third", into: out), choice: .skip)
        #expect(queue.current?.isPaused == true)
        #expect(queue.waiting.map(\.title) == ["Copy 1 item to out", "Copy 1 item to out"])
        let (second, third) = (queue.waiting[0].id, queue.waiting[1].id)
        queue.moveToFront(third)
        #expect(queue.waiting.map(\.id) == [third, second])
        queue.cancel(second)
        // Still paused, so nothing has been written.
        try await Task.sleep(for: .milliseconds(150))
        #expect(!FileNames.exists(out.appending(path: "first")))
        #expect(queue.current != nil)
        queue.resumeCurrent()
        await queue.finished()
        #expect(finished == ["first", "third"])
        #expect(!FileNames.exists(out.appending(path: "second")))
    }

    @Test func thePauseCommandAndTheQueueListWorkFromTheWorkspace() async throws {
        let temp = try TempFolder()
        let app = Workspace(left: try temp.folder("a"), right: try temp.folder("b"))
        app.beginQueue()
        #expect(app.queueChosen == nil)
        #expect(app.message == "Nothing is running or waiting.")
        app.jobs.add(try copy(temp, "one", into: temp.url.appending(path: "b")), choice: .skip)
        app.togglePause()
        #expect(app.jobs.current?.isPaused == true)
        app.jobs.add(try copy(temp, "two", into: temp.url.appending(path: "b")), choice: .skip)
        app.beginQueue()
        #expect(app.queueChosen == 0)
        #expect(app.isTyping)
        app.cancelChosenJob()
        #expect(app.jobs.waiting.isEmpty)
        app.closeQueue()
        app.togglePause()
        await app.jobs.finished()
        #expect(FileNames.exists(temp.url.appending(path: "b/one")))
        #expect(!FileNames.exists(temp.url.appending(path: "b/two")))
    }

    @Test func aJobWithoutSafePointsRefusesToPause() async throws {
        let temp = try TempFolder()
        let file = try temp.file("a/one", bytes: 10)
        let app = Workspace(left: try temp.folder("a"), right: try temp.folder("b"))
        let preview = OperationPreview.compress([LocalSource.entry(file)!], to: temp.url.appending(path: "b/one.zip"))
        app.jobs.add(preview, choice: .replace)
        #expect(app.jobs.current?.canPause == false)
        app.togglePause()
        #expect(app.jobs.current?.isPaused == false)
        #expect(app.message?.hasSuffix("can't stop halfway, so it can't be paused. Stop it, or let it finish.") == true)
        await app.jobs.finished()
    }

    @Test func stoppingAPausedJobEndsIt() async throws {
        let temp = try TempFolder()
        let queue = JobQueue()
        queue.add(try copy(temp, "one", into: try temp.folder("out")), choice: .skip)
        queue.pauseCurrent()
        queue.stopCurrent()
        await queue.finished()
        #expect(queue.current == nil)
        #expect(!FileNames.exists(temp.url.appending(path: "out/one")))
    }
}
