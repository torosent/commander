import Darwin
import Foundation
import Observation

/// One running or waiting operation.
@MainActor
@Observable
public final class Job: Identifiable {
    public let id = UUID()
    public let kind: OperationKind
    public let itemCount: Int
    public fileprivate(set) var itemsDone = 0
    public fileprivate(set) var bytesDone: Int64 = 0
    public fileprivate(set) var totalBytes: Int64 = 0
    public fileprivate(set) var currentName = ""
    public fileprivate(set) var isPaused = false

    fileprivate let control = JobControl()
    fileprivate let preview: OperationPreview
    fileprivate let choice: ConflictChoice
    /// Taken from the setting when the job is queued, so changing it can't alter a job halfway.
    fileprivate let verifies: Bool

    /// False for a job that only has a safe point before it starts: a rename, whose files would wait under
    /// temporary names, a compress, and an extract from one archive, which pauses only between archives.
    /// Worked out once, since every redraw of the job bar asks.
    public let canPause: Bool

    init(preview: OperationPreview, choice: ConflictChoice, verifies: Bool) {
        kind = preview.kind
        itemCount = preview.runCount(choice)
        self.preview = preview
        self.choice = choice
        self.verifies = verifies
        canPause = switch preview.kind {
        case .rename, .compress: false
        case .extract: Set(preview.items.compactMap { ArchivePath.split($0.source.url)?.archive }).count > 1
        default: true
        }
    }

    /// What it will do, for the queue list, such as "Copy 12 items to Docs".
    public var title: String {
        let items = "\(itemCount) item\(itemCount == 1 ? "" : "s")"
        let folder = preview.folder?.lastPathComponent ?? ""
        return switch kind {
        case .copy: "Copy \(items) to \(folder)"
        case .move: "Move \(items) to \(folder)"
        case .trash: "Trash \(items)"
        case .delete: "Delete \(items)"
        case .rename: "Rename \(items)"
        case .extract: "Extract to \(folder)"
        case .compress: "Compress \(items)"
        case .sync: "Sync \(items)"
        case .setDates: "Set the dates of \(items)"
        }
    }

    public var fraction: Double {
        if totalBytes > 0 { return min(Double(bytesDone) / Double(totalBytes), 1) }
        return itemCount > 0 ? Double(itemsDone) / Double(itemCount) : 0
    }
}

/// How a finished job went.
public struct JobReport: Sendable {
    public var kind: OperationKind
    public var succeeded = 0
    public var skipped = 0
    public var keptNewer = 0
    public var failures: [(name: String, reason: String)] = []
    public var wasStopped = false
    /// What a finished rename did, so it can be undone.
    public var renames: [FileRename] = []
    /// What a copy or move made, from where, so it can be undone. Empty unless every item landed at a
    /// new name and nothing failed, because an undo that half works would be harder to trust than none.
    public var transfers: [FileRename] = []
    /// What Set Dates changed, so it can be undone.
    public var redates: [DateChange] = []
    public var isUndo = false

    /// Anything the user should see and dismiss rather than a passing note.
    public var needsAttention: Bool { !failures.isEmpty || keptNewer > 0 || wasStopped }

    public var summary: String {
        let verb = switch kind {
        case .copy: "Copied"
        case .move: "Moved"
        case .trash: "Moved to Trash:"
        case .delete: "Deleted"
        case .rename: "Renamed"
        case .extract: "Extracted"
        case .compress: "Compressed"
        case .sync: "Synced"
        case .setDates: "Changed the dates of"
        }
        var text = kind == .rename && succeeded == 0 ? "Nothing was renamed." : "\(verb) \(succeeded) item\(succeeded == 1 ? "" : "s")."
        if wasStopped { text = "Stopped. " + text }
        if skipped > 0 { text += " \(skipped) skipped." }
        if keptNewer > 0 { text += " \(keptNewer) newer file\(keptNewer == 1 ? "" : "s") kept." }
        if let first = failures.first {
            text += " \(failures.count) failed: \(first.name): \(first.reason)"
        }
        return text
    }
}

extension JobReport {
    init(_ result: RenameResult) {
        self.init(kind: .rename)
        renames = result.done
        succeeded = result.done.count
        wasStopped = result.wasStopped
        if let failure = result.failure { failures.append(failure) }
        failures += result.stranded.map { ($0.name, "It's now called \($0.now).") }
    }
}

/// Runs operations one at a time, so a second one waits rather than fighting the first for the disk.
@MainActor
@Observable
public final class JobQueue {
    public private(set) var current: Job?
    public private(set) var waiting: [Job] = []

    @ObservationIgnored public var onFinish: (JobReport) -> Void = { _ in }
    /// The Verify Copies setting, read as each job is queued.
    @ObservationIgnored public var verifiesCopies: () -> Bool = { false }

    public init() {}

    public func add(_ preview: OperationPreview, choice: ConflictChoice) {
        waiting.append(Job(preview: preview, choice: choice, verifies: verifiesCopies()))
        startNext()
    }

    public func stopCurrent() {
        current?.control.cancel()
        current?.isPaused = false
    }

    public func stopAll() {
        waiting.removeAll()
        stopCurrent()
    }

    /// Holds the running job at its next safe point. Nothing waiting starts until it's resumed or stopped.
    public func pauseCurrent() {
        guard current?.canPause == true else { return }
        current?.control.pause()
        current?.isPaused = true
    }

    public func resumeCurrent() {
        current?.control.resume()
        current?.isPaused = false
    }

    /// Takes a waiting job out before it starts.
    public func cancel(_ id: UUID) {
        waiting.removeAll { $0.id == id }
    }

    /// Makes a waiting job the next to run.
    public func moveToFront(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.insert(waiting.remove(at: index), at: 0)
    }

    /// Waits for everything queued, including any cleanup of a stopped job.
    public func finished() async {
        while current != nil || !waiting.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func startNext() {
        guard current == nil, !waiting.isEmpty else { return }
        let job = waiting.removeFirst()
        current = job
        let (preview, choice, control, verifies) = (job.preview, job.choice, job.control, job.verifies)
        Task {
            let polling = Task {
                while !Task.isCancelled {
                    update(job, control.snapshot)
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            let report = await Task.detached(priority: .userInitiated) {
                Self.perform(preview, choice, control, verifies: verifies)
            }.value
            polling.cancel()
            update(job, control.snapshot)
            current = nil
            onFinish(report)
            startNext()
        }
    }

    private func update(_ job: Job, _ snapshot: JobControl.Snapshot) {
        job.bytesDone = snapshot.bytes
        job.totalBytes = snapshot.total
        job.itemsDone = snapshot.items
        job.currentName = snapshot.name
    }

    nonisolated static func perform(_ preview: OperationPreview, _ choice: ConflictChoice, _ control: JobControl, verifies: Bool = false) -> JobReport {
        // A rename can't pause halfway, since its files would wait under temporary names. It can wait to start.
        control.waitWhilePaused()
        if preview.kind == .rename {
            let steps = preview.items.compactMap { item in item.target.map { FileRename(from: item.source.url, to: $0) } }
            var report = JobReport(RenameEngine.run(steps, control: control))
            report.isUndo = preview.isUndo
            return report
        }
        if preview.kind == .compress { return compress(preview, control) }
        if preview.kind == .extract { return extract(preview, choice, control) }
        var report = JobReport(kind: preview.kind)
        report.isUndo = preview.isUndo
        var isUndoable = preview.kind == .copy || preview.kind == .move
        let engine = CopyEngine(control: control, verifies: verifies)
        // Each byte is written once and read back once, so the bar doesn't stall while the copies are checked.
        let passes: Int64 = verifies ? 2 : 1
        let sizes = measure(preview, choice, control).mapValues { $0 * passes }
        control.expect(bytes: sizes.values.reduce(0, +))
        var settled: Int64 = 0
        var moved = CopyEngine.Moves()
        for item in preview.items {
            control.waitWhilePaused()
            guard !control.isCancelled else {
                report.wasStopped = true
                break
            }
            let name = item.source.fileName
            control.begin(name)
            do {
                switch preview.kind {
                case .trash:
                    // Undoing a copy: the copy goes only if it still matches what it was copied from.
                    if preview.isUndo, let original = item.target { try Self.stillMatches(item.source.url, original) }
                    try FileManager.default.trashItem(at: item.source.url, resultingItemURL: nil)
                case .delete:
                    // Removes a link rather than what it points to.
                    try FileManager.default.removeItem(at: item.source.url)
                case .rename, .compress, .extract:
                    break
                case .setDates:
                    guard let dates = item.dates else { break }
                    let old = try FileDates.read(item.source.url)
                    try FileDates.set(dates, at: item.source.url)
                    // Only what was changed is put back.
                    let before = NewDates(created: dates.created == nil ? nil : old.created, modified: dates.modified == nil ? nil : old.modified)
                    report.redates.append(DateChange(url: item.source.url, old: before, new: dates))
                case .sync:
                    let result = try sync(item, engine)
                    report.keptNewer += result.keptNewer
                    report.failures += result.failures
                case .copy, .move:
                    guard let target = preview.destination(of: item, choice) else {
                        report.skipped += 1
                        continue
                    }
                    // An undo or redo puts things back only where nothing has appeared since, not even a folder to merge into.
                    if preview.isUndo, FileNames.exists(target) { throw OperationError.alreadyExists }
                    // Only a conflict the preview showed may be replaced, and only as it showed it.
                    let conflict = item.existing == nil ? ConflictChoice.skip : choice
                    let result = preview.kind == .copy
                        ? try engine.copy(item.source.url, to: target, conflict: conflict, expected: item.existing)
                        : try engine.transfer(item.source.url, to: target, conflict: conflict, expected: item.existing, moved: &moved)
                    report.keptNewer += result.keptNewer
                    report.failures += result.failures
                    // A replace or a merge changed what was already there, which undo can't give back.
                    if item.existing != nil, choice != .keepBoth { isUndoable = false }
                    report.transfers.append(FileRename(from: item.source.url, to: target))
                    if moved.items.count >= CopyEngine.settleBatch { report.failures += engine.settle(&moved).failures }
                }
                report.succeeded += 1
            } catch OperationError.cancelled {
                report.wasStopped = true
                break
            } catch {
                let reason = (error as? OperationError)?.message ?? error.localizedDescription
                report.failures.append((name, reason))
            }
            settled += sizes[item.source.url] ?? 0
            control.finishItem(settled: settled)
        }
        // After a stop as well, which mustn't leave finished files on both sides.
        report.failures += engine.settle(&moved).failures
        if !isUndoable || preview.isUndo || !report.failures.isEmpty || report.wasStopped || report.keptNewer > 0 {
            report.transfers = []
        }
        return report
    }

    /// A copy someone has changed since is theirs now, so undoing the copy leaves it alone.
    private nonisolated static func stillMatches(_ copy: URL, _ original: URL) throws(OperationError) {
        var made = stat()
        var source = stat()
        guard lstat(copy.path, &made) == 0 else { throw .system(errno) }
        // A folder's date moves as things are added, so only its kind is compared.
        if made.st_mode & S_IFMT == S_IFDIR, lstat(original.path, &source) == 0, source.st_mode & S_IFMT == S_IFDIR { return }
        guard lstat(original.path, &source) == 0, source.st_mode & S_IFMT == made.st_mode & S_IFMT, source.st_size == made.st_size,
              source.st_mtimespec.tv_sec == made.st_mtimespec.tv_sec else {
            throw .unsupported("It changed after the copy, so it was left alone.")
        }
    }

    /// One row of a sync. No target means it goes to Trash.
    private nonisolated static func sync(_ item: PlannedItem, _ engine: CopyEngine) throws -> EngineReport {
        try FileNames.unchanged(item.source.url, item.source.modified, item.source.size, isFolder: item.source.isDirectory, goesToTrash: item.target == nil)
        guard let target = item.target else {
            try FileManager.default.trashItem(at: item.source.url, resultingItemURL: nil)
            return EngineReport()
        }
        // The preview said what it would replace, so anything else there isn't overwritten.
        return try engine.copy(item.source.url, to: target, conflict: item.existing == nil ? .skip : .replace, expected: item.existing)
    }

    /// Goes through each archive once, however many items are coming out of it.
    private nonisolated static func extract(_ preview: OperationPreview, _ choice: ConflictChoice, _ control: JobControl) -> JobReport {
        var report = JobReport(kind: .extract)
        var groups: [URL: [(name: String, item: ArchiveExtractor.Item)]] = [:]
        for planned in preview.items {
            guard let target = preview.destination(of: planned, choice), let place = ArchivePath.split(planned.source.url) else {
                report.skipped += 1
                continue
            }
            // Only a conflict the preview showed may be replaced.
            let conflict = planned.existing == nil ? ConflictChoice.skip : choice
            groups[place.archive, default: []].append(
                (planned.source.fileName, ArchiveExtractor.Item(inner: place.inner, target: target, conflict: conflict, existing: planned.existing))
            )
        }
        let sizes = groups.keys.map { Int64((try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        control.expect(bytes: sizes.reduce(0, +))
        var settled: Int64 = 0
        for (index, group) in zip(sizes.indices, groups) {
            // Between archives only, since a folder being unpacked is already at its name.
            control.waitWhilePaused()
            guard !control.isCancelled else {
                report.wasStopped = true
                break
            }
            control.begin(group.key.lastPathComponent)
            do throws(OperationError) {
                let result = try ArchiveExtractor(control: control).extract(group.key, items: group.value.map(\.item))
                report.keptNewer += result.report.keptNewer
                report.failures += result.report.failures
                for (entry, problem) in zip(group.value, result.problems) {
                    if let problem {
                        report.failures.append((entry.name, problem.message))
                    } else {
                        report.succeeded += 1
                    }
                }
            } catch .cancelled {
                report.wasStopped = true
                break
            } catch {
                report.failures.append((group.key.lastPathComponent, error.message))
            }
            settled += sizes[index]
            control.finishItem(settled: settled)
        }
        return report
    }

    private nonisolated static func compress(_ preview: OperationPreview, _ control: JobControl) -> JobReport {
        var report = JobReport(kind: .compress)
        guard let target = preview.items.first?.target else { return report }
        let sizes = measure(preview, .replace, control)
        control.expect(bytes: sizes.values.reduce(0, +))
        control.begin(target.lastPathComponent)
        do throws(OperationError) {
            let format = target.lastPathComponent.lowercased().hasSuffix(".zip") ? ArchiveFormat.zip : .tarGz
            let result = try ArchiveWriter(control: control).compress(preview.items.map(\.source.url), to: target, format: format)
            report.succeeded = preview.items.count
            report.failures = result.failures
        } catch .cancelled {
            report.wasStopped = true
        } catch {
            report.failures.append((target.lastPathComponent, error.message))
        }
        return report
    }

    /// The bytes each item that will run has to copy. Trash and delete don't count bytes, so they have none,
    /// and their progress goes by items. Folders are walked here because listings don't size them.
    /// shortcut: Stop waits for the folder being walked. Check `control` inside the walk if that proves slow.
    private nonisolated static func measure(_ preview: OperationPreview, _ choice: ConflictChoice, _ control: JobControl) -> [URL: Int64] {
        var sizes: [URL: Int64] = [:]
        guard [.copy, .move, .compress, .sync].contains(preview.kind) else { return [:] }
        for item in preview.items where (preview.kind == .compress || item.target != nil && preview.destination(of: item, choice) != nil) && !control.isCancelled {
            let isFolder = item.source.isDirectory && !item.source.isSymlink
            sizes[item.source.url] = isFolder ? LocalSource.measure(item.source.url) ?? 0 : item.source.size ?? 0
        }
        return sizes
    }
}
