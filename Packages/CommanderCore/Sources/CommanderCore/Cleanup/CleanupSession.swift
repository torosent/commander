import Foundation
import Observation

/// The cleanup screen, which is also its own Trash preview: what runs is exactly what's chosen on it.
@MainActor
@Observable
public final class CleanupSession {
    /// Where suggestions come from, and the default place to look for the largest items.
    public let home: URL
    /// The active panel's folder, the other place the largest items can be looked for.
    public let here: URL
    /// Suggestions always cover the home folder, so this only moves the largest list.
    public var isLargestInHome = true {
        didSet { if isLargestInHome != oldValue { measure() } }
    }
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

    @ObservationIgnored private var control = JobControl()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var measureControl = JobControl()
    @ObservationIgnored private var measureTask: Task<Void, Never>?

    /// Other volumes, whose Trash is emptied along with the home folder's.
    public let volumes: [URL]

    init(here: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser, volumes: [URL] = []) {
        self.here = here
        self.home = home
        self.volumes = volumes
        scan(measuring: true)
    }

    /// Where the largest items are looked for.
    public var folder: URL { isLargestInHome ? home : here }

    /// Whether there's a choice of where to look, which there isn't when the panel shows the home folder.
    public var hasScopeChoice: Bool { FileNames.realPath(here) != FileNames.realPath(home) }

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

    public func chooseAll() {
        chosen = Set(rows.map(\.url))
    }

    public func chooseNone() {
        chosen = []
    }

    public func invertChoice() {
        chosen = Set(rows.map(\.url)).subtracting(chosen)
    }

    /// Chooses all of a group, the cursor's by default, or none of it when it's all chosen already.
    public func toggleGroup(_ group: String? = nil) {
        guard let group = group ?? (rows.indices.contains(cursor) ? rows[cursor].group : nil) else { return }
        let urls = rows.filter { $0.group == group }.map(\.url)
        if urls.allSatisfy(chosen.contains) { chosen.subtract(urls) } else { chosen.formUnion(urls) }
    }

    public func moveCursor(by delta: Int) {
        cursor = min(max(cursor + delta, 0), max(rows.count - 1, 0))
    }

    func stop() {
        control.cancel()
        measureControl.cancel()
    }

    /// Waits for the scan. Used by tests.
    public func finished() async {
        await task?.value
        await measureTask?.value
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
        let (home, volumes) = (home, volumes)
        let isFirst = suggestions.isEmpty && largest.isEmpty
        task = Task {
            let scanner = CleanupScanner(home: home, control: control)
            let (found, trash, trashSize) = await Task.detached(priority: .userInitiated) {
                let trash = scanner.trashContents(volumes: volumes)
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
            // After the suggestions rather than alongside, so the quick part isn't slowed by the long walk.
            if measuring, measureTask == nil { measure() }
        }
    }

    /// Walks `folder` for the largest items, replacing any walk already under way.
    private func measure() {
        measureControl.cancel()
        let control = JobControl()
        measureControl = control
        largest = []
        isMeasuring = true
        scanned = 0
        moveCursor(by: 0)
        let (folder, home) = (folder, home)
        measureTask = Task {
            let watching = Task {
                while !Task.isCancelled {
                    scanned = control.snapshot.items
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            let big = await Task.detached(priority: .utility) { CleanupScanner(home: home, control: control).largest(in: folder) }.value
            watching.cancel()
            guard control === measureControl else { return }
            largest = big
            dropCovered()
            // What was chosen in the last list isn't on screen any more, so it mustn't be trashed.
            chosen.formIntersection(rows.map(\.url))
            isMeasuring = false
        }
    }

    /// A suggestion already says what a largest item is, or what holds it.
    private func dropCovered() {
        let paths = suggestions.map(\.url.path)
        largest = largest.filter { item in !paths.contains { item.url.path == $0 || item.url.path.hasPrefix($0 + "/") } }
    }
}
