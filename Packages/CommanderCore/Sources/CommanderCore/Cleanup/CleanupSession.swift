import Foundation
import Observation

/// The cleanup screen, which is also its own Trash preview: what runs is exactly what's chosen on it.
@MainActor
@Observable
public final class CleanupSession {
    /// Where the largest items are looked for.
    public let folder: URL
    public private(set) var suggestions: [CleanupItem] = []
    /// The biggest things in `folder` that no suggestion already covers.
    public private(set) var largest: [CleanupItem] = []
    public private(set) var trash: [FileEntry] = []
    public private(set) var trashSize: Int64 = 0
    public private(set) var isScanning = true
    public private(set) var isMeasuring = true
    public private(set) var scanned = 0
    public private(set) var chosen: Set<URL> = []
    public var cursor = 0

    @ObservationIgnored private let home: URL
    @ObservationIgnored private var control = JobControl()
    @ObservationIgnored private var task: Task<Void, Never>?

    init(folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.folder = folder
        self.home = home
        scan(measuring: true)
    }

    public var rows: [CleanupItem] { suggestions + largest }

    /// Chosen rows, less any inside another chosen row, which goes with it.
    public var chosenItems: [CleanupItem] {
        let picked = rows.filter { chosen.contains($0.url) }
        let paths = picked.map(\.url.path)
        return picked.filter { item in !paths.contains { item.url.path.hasPrefix($0 + "/") } }
    }

    public var chosenSize: Int64 { chosenItems.reduce(0) { $0 + $1.size } }

    public var preview: OperationPreview {
        OperationPreview(kind: .trash, folder: nil, items: chosenItems.map { PlannedItem(source: $0.entry, target: nil, existing: nil) }, alreadyThere: 0)
    }

    /// Emptying the Trash removes what it held when last looked at, not whatever has landed there since.
    public var trashPreview: OperationPreview {
        OperationPreview(kind: .delete, folder: nil, items: trash.map { PlannedItem(source: $0, target: nil, existing: nil) }, alreadyThere: 0)
    }

    public func toggle() {
        guard rows.indices.contains(cursor) else { return }
        let url = rows[cursor].url
        if !chosen.insert(url).inserted { chosen.remove(url) }
    }

    public func moveCursor(by delta: Int) {
        cursor = min(max(cursor + delta, 0), max(rows.count - 1, 0))
    }

    func stop() {
        control.cancel()
    }

    /// Waits for the scan. Used by tests.
    public func finished() async {
        await task?.value
    }

    /// Looks again after a job, keeping what was chosen if it's still there.
    /// The largest items aren't walked again, which can take minutes, but anything gone drops out.
    func reload() {
        largest = largest.filter { FileNames.exists($0.url) }
        scan(measuring: false)
    }

    private func scan(measuring: Bool) {
        control.cancel()
        let control = JobControl()
        self.control = control
        isScanning = true
        isMeasuring = measuring
        let (folder, home) = (folder, home)
        let isFirst = suggestions.isEmpty && largest.isEmpty
        task = Task {
            let scanner = CleanupScanner(home: home, control: control)
            let (found, trash, trashSize) = await Task.detached(priority: .userInitiated) {
                let trash = scanner.trashContents()
                return (scanner.suggestions(), trash, scanner.size(of: trash))
            }.value
            guard control === self.control else { return }
            suggestions = found
            (self.trash, self.trashSize) = (trash, trashSize)
            let urls = Set(rows.map(\.url))
            chosen = isFirst ? Set(found.filter { $0.risk == .rebuilds }.map(\.url)) : chosen.intersection(urls)
            isScanning = false
            dropCovered()
            moveCursor(by: 0)
            guard measuring else { return }
            let watching = Task {
                while !Task.isCancelled {
                    scanned = control.snapshot.items
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            let big = await Task.detached(priority: .utility) { scanner.largest(in: folder) }.value
            watching.cancel()
            guard control === self.control else { return }
            largest = big
            dropCovered()
            isMeasuring = false
        }
    }

    /// A suggestion already says what a largest item is, or what holds it.
    private func dropCovered() {
        let paths = suggestions.map(\.url.path)
        largest = largest.filter { item in !paths.contains { item.url.path == $0 || item.url.path.hasPrefix($0 + "/") } }
    }
}
