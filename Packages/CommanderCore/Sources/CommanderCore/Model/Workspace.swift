import Foundation
import Observation

/// The two panels and everything shared between them.
@MainActor
@Observable
public final class Workspace {
    public let panels: [Panel]
    public private(set) var activeIndex = 0
    public private(set) var showHidden = false
    public var message: String?
    public var isGoingToPath = false
    /// What the Go to bar starts with, such as `smb://` for Connect to Server.
    public private(set) var goToStart = ""
    public private(set) var patternBar: PatternBar?
    public private(set) var pending: PendingOperation?
    /// These stay until dismissed, oldest first, because a failure shouldn't vanish on a timer or to a later job.
    public private(set) var reports: [JobReport] = []
    public var report: JobReport? { reports.first }
    /// True while the command line has focus, so commands don't take its keystrokes.
    public var isCommandLineFocused = false
    public let jobs = JobQueue()
    /// Shown in the panel opposite the active one.
    public private(set) var viewer: Viewer?
    /// The multi-rename screen, which takes the place of the panels while open.
    public private(set) var renameSession: RenameSession?
    /// The compare screen, which also takes the place of the panels.
    public private(set) var compareSession: CompareSession?
    /// The cleanup screen, which also takes the place of the panels.
    public private(set) var cleanupSession: CleanupSession?
    /// The latest search. Its bar can close while the search runs on.
    public private(set) var find: FindSession?
    /// The two tabs about to be compared, while they're being chosen.
    public private(set) var compareChoice: CompareChoice?
    public private(set) var isPaletteOpen = false
    /// The panel whose filter is being typed in the status bar.
    public private(set) var filterPanel: Panel?
    /// Columns shown besides the usual four, in one order. Kept by the app between launches.
    public private(set) var columns: [ExtraColumn] = []
    /// Folders to jump to, in the order added. Kept by the app between launches.
    public private(set) var bookmarks: [URL] = []
    /// The bookmarks list while it's open in the status bar.
    public private(set) var bookmarkBar: BookmarkBar?
    /// The job queue's list while it's open in the status bar: which waiting job is chosen.
    public private(set) var queueChosen: Int?
    /// Shell lines kept under a name, from Settings. Kept by the app between launches.
    public private(set) var userCommands: [UserCommand] = []
    /// The commands list while it's open in the status bar: which one is chosen.
    public private(set) var userCommandChosen: Int?
    /// True while opening a folder in one panel opens the folder of the same name in the other.
    public private(set) var isBrowsingTogether = false
    /// The archive whose password is being typed in the status bar.
    public private(set) var passwordArchive: URL?
    /// The Get Info card, over the panels.
    public private(set) var infoSession: InfoSession?
    /// The command line command still running.
    public private(set) var runningCommand: String?
    /// Bumped to hand keyboard focus to the viewer, or to the command line.
    public private(set) var viewerFocusTick = 0
    public private(set) var commandLineTick = 0
    public private(set) var volumes: [Place] = []
    /// Bumped to hand keyboard focus back to the active table.
    public private(set) var focusTick = 0

    @ObservationIgnored public var openFile: @MainActor (URL) -> Void = { _ in }
    @ObservationIgnored public var desktop = Desktop()
    @ObservationIgnored public var saveBookmarks: ([URL]) -> Void = { _ in }
    @ObservationIgnored public var saveColumns: ([ExtraColumn]) -> Void = { _ in }
    @ObservationIgnored public var saveUserCommands: ([UserCommand]) -> Void = { _ in }
    /// Set while the other panel follows a step, so its own move isn't taken for a jump.
    @ObservationIgnored private var isFollowing = false
    /// The other panel's steps, one after another, as each may wait for a listing.
    @ObservationIgnored private var following: Task<Void, Never>?
    /// How long a step waits for the other panel to finish listing before the pairing ends. Tests shorten it.
    @ObservationIgnored var followLimit = Duration.seconds(3)
    @ObservationIgnored private var bookmarkCheck: Task<Void, Never>?
    /// The window's, handed over by the table.
    @ObservationIgnored public weak var undoManager: UndoManager?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var wasStopped = false
    @ObservationIgnored private var commandTask: Task<Void, Never>?
    @ObservationIgnored private var messageTask: Task<Void, Never>?
    @ObservationIgnored private var patternOpens = 0
    @ObservationIgnored private var planning: Task<Void, Never>?
    /// Stops a checksum, which shows in the status bar like a running command.
    @ObservationIgnored private var checksumControl: JobControl?

    public init(left: URL, right: URL, source: any FileSource = RoutedSource()) {
        panels = [Panel(tabs: [TabState(location: left)], source: source), Panel(tabs: [TabState(location: right)], source: source)]
        connect()
    }

    /// Restores a saved session. Hidden files come from settings rather than the session.
    public init(session: Session?, fallback: URL, showHidden: Bool = false, source: any FileSource = RoutedSource()) {
        let saved = session?.panels ?? []
        panels = (0..<2).map { index in
            let state = saved.indices.contains(index) ? saved[index] : nil
            let tabs = state?.tabs.map(\.restored) ?? []
            let panel = Panel(tabs: tabs.isEmpty ? [TabState(location: fallback)] : tabs, source: source)
            panel.restoreTab(state?.tabIndex ?? 0)
            return panel
        }
        activeIndex = session?.activeIndex == 1 ? 1 : 0
        self.showHidden = showHidden
        connect()
    }

    private func connect() {
        for panel in panels { panel.workspace = self }
        jobs.onFinish = { [weak self] report in self?.finished(report) }
    }

    private func finished(_ report: JobReport) {
        for panel in panels { panel.refresh(following: report.renames) }
        if report.kind == .sync { compareSession?.reload(keepingSkips: true) }
        if report.kind == .trash || report.kind == .delete { cleanupSession?.reload() }
        let isUndoable = (!report.renames.isEmpty || !report.transfers.isEmpty || !report.redates.isEmpty) && !report.isUndo
        if isUndoable, !report.redates.isEmpty { registerUndo(ofDates: report.redates, undoing: true) }
        if isUndoable, !report.renames.isEmpty { registerUndo(of: report.renames) }
        if isUndoable, !report.transfers.isEmpty { registerUndo(of: report.kind, report.transfers, undoing: true) }
        if report.needsAttention {
            reports.append(report)
        } else {
            say(isUndoable ? "\(report.summary) Press ⌘Z to undo." : report.summary)
        }
    }

    /// True while a bar or an inline edit is open, which another bar shouldn't open on top of.
    /// The keys reach these even when `isTyping` holds the menus back.
    private var hasOpenField: Bool {
        patternBar != nil || isGoingToPath || isFindBarOpen || compareChoice != nil || passwordArchive != nil || filterPanel != nil || bookmarkBar != nil || queueChosen != nil || userCommandChosen != nil || panels.contains { $0.edit != nil }
    }

    public var isFindBarOpen: Bool { find?.isBarOpen == true }

    public var isTyping: Bool {
        hasOpenField || isCommandLineFocused || isPaletteOpen || infoSession != nil
            || renameSession != nil || compareSession != nil || cleanupSession != nil
    }

    public var session: Session {
        Session(panels: panels.map(\.session), activeIndex: activeIndex)
    }

    public var active: Panel { panels[activeIndex] }

    public func start() {
        refreshVolumes()
        for panel in panels { panel.loadSaved() }
    }

    public func refreshVolumes() {
        volumes = Places.volumes()
    }

    public func activate(_ index: Int) {
        activeIndex = index
    }

    /// With the viewer open, the other side is the viewer, so focus goes there instead.
    public func switchPanel() {
        if viewer != nil {
            viewerFocusTick += 1
        } else {
            activeIndex = 1 - activeIndex
        }
    }

    public func returnFocus() {
        focusTick += 1
    }

    public func toggleHidden() {
        showHidden.toggle()
        for panel in panels { panel.rebuildRows() }
    }

    // MARK: Columns

    /// Restores the saved choice. Panels list again later, at `start`, with whatever these need.
    public func loadColumns(_ saved: [ExtraColumn]) {
        columns = ExtraColumn.allCases.filter(saved.contains)
    }

    /// Shows a column in both panels, or hides it. A tab sorted by a column that goes is sorted by name instead,
    /// so an order is never set by something that isn't on screen.
    public func toggleColumn(_ column: ExtraColumn) {
        let showing = !columns.contains(column)
        columns = ExtraColumn.allCases.filter { $0 == column ? showing : columns.contains($0) }
        saveColumns(columns)
        for panel in panels {
            if !showing { panel.forgetSort(column.sortKey) }
            // Its values weren't read for the listing on show.
            // The table reloads by itself when its columns change, so nothing else needs rebuilding.
            if showing, !column.details.isEmpty { panel.refresh() }
        }
    }

    /// What listings read besides the basics.
    var listingDetails: ListingDetails {
        columns.reduce(into: []) { $0.formUnion($1.details) }
    }

    // MARK: Pattern marking

    public func beginPattern(marks: Bool) {
        let panel = active
        let ext = panel.cursorEntry?.ext ?? ""
        isGoingToPath = false
        patternBar?.panel.preview(nil, marks: true)
        patternOpens += 1
        patternBar = PatternBar(id: patternOpens, panel: panel, marks: marks, text: ext.isEmpty ? "*" : "*.\(ext)")
        previewPattern()
    }

    public func beginGoTo() {
        if patternBar != nil { cancelPattern() }
        goToStart = ""
        isGoingToPath = true
    }

    /// The Go to bar with `smb://` typed, since a server address goes there too.
    public func beginConnect() {
        beginGoTo()
        goToStart = "smb://"
    }

    public func updatePattern(_ text: String) {
        patternBar?.text = text
        previewPattern()
    }

    public func applyPattern() {
        patternBar?.panel.commitPreview()
        patternBar = nil
        returnFocus()
    }

    public func cancelPattern() {
        patternBar?.panel.preview(nil, marks: true)
        patternBar = nil
        returnFocus()
    }

    /// A preview means nothing once its folder has gone from the panel.
    func folderChanged(in panel: Panel) {
        if patternBar?.panel === panel { cancelPattern() }
        // The filter went with the folder, so the bar typing it goes too.
        if filterPanel === panel { keepFilter() }
        if let pending, pending.source === panel || pending.destination === panel { cancelOperation() }
        if renameSession?.panel === panel { cancelRename() }
        if compareSession != nil { closeCompare() }
        if compareChoice != nil { cancelCompareChoice() }
        if let find, find.isBarOpen, find.panel === panel, panel.tab.results?.id != find.id {
            find.closeBar()
            // Nothing was searched for, so there's nothing to keep.
            if find.query.isEmpty { panel.closeResults(find.id) }
            // The field had focus and is going away, which would leave the keyboard with nothing.
            returnFocus()
        }
    }

    // MARK: Operations

    /// Plans an operation on the selection, or on `entries` if given. Nothing happens until it's run.
    public func begin(_ kind: OperationKind, entries: [FileEntry]? = nil, into folder: URL? = nil) {
        guard pending == nil, planning == nil, !hasOpenField else { return }
        let other = panels[1 - activeIndex]
        // Bulk changes to files from all over are too easy to get wrong without seeing their folders.
        // Duplicates are listed to be trashed, and their folders are on show in the Folder column.
        let isDuplicates = active.tab.results?.duplicates != nil
        if active.isResults, [.move, .trash, .delete].contains(kind), !(kind == .trash && isDuplicates) {
            return say("Press Return to open the folder first, then move or trash from there.")
        }
        if folder == nil, other.isResults, [.copy, .move, .extract].contains(kind) { return say(Self.resultsInTheWay) }
        let home = entries?.first.flatMap { FileNames.realPath($0.url.deletingLastPathComponent()) }
        // Rows handed over from a results tab are its own, though they live in many folders.
        let source = entries == nil || active.isResults ? active : [active, other].first { FileNames.realPath($0.location) == home }
        let isTransfer = kind == .copy || kind == .move || kind == .extract
        let target = isTransfer ? folder ?? other.location : nil
        let destination = isTransfer ? panels.first { $0.location.path == target?.path } : nil
        let sources = entries ?? active.selectionEntries
        let origin = source?.location
        planning = Task {
            let plan = await Task.detached(priority: .userInitiated) { () -> Result<OperationPreview, OperationRefusal> in
                do throws(OperationRefusal) {
                    return .success(try OperationPreview.plan(kind, sources: sources, into: target))
                } catch {
                    return .failure(error)
                }
            }.value
            planning = nil
            // A panel that moved on while this ran no longer shows what the plan describes.
            guard source?.location == origin, destination == nil || destination?.location.path == target?.path else { return }
            switch plan {
            case .success(let preview):
                // A transfer previews in the other panel, so it has to be showing.
                if isTransfer, viewer != nil { closeViewer() }
                pending = PendingOperation(preview: preview, source: source, destination: destination, choice: preview.defaultChoice)
                showPending(scroll: true)
            case .failure(let refusal):
                say(refusal.message)
            }
        }
    }

    /// Waits for a plan to appear. Used by tests.
    public func planned() async {
        await planning?.value
    }

    public func choose(_ choice: ConflictChoice) {
        pending?.choice = choice
        showPending(scroll: false)
    }

    /// Packs the selection into a new archive in the other panel, named in the status bar.
    public func beginCompress() {
        guard pending == nil, planning == nil, !hasOpenField else { return }
        let sources = active.selectionEntries
        guard !sources.isEmpty else { return say("Move the cursor to a file, or mark some first.") }
        let other = panels[1 - activeIndex]
        guard !active.isInsideArchive, !other.isInsideArchive else { return say(OperationRefusal.readOnlyArchive.message) }
        guard !other.isResults else { return say(Self.resultsInTheWay) }
        // Files from different folders can share a name, which one archive folder can't hold.
        var names = Set<String>()
        for source in sources where !names.insert(source.fileName.precomposedStringWithCanonicalMapping).inserted {
            return say(OperationRefusal.sharedName(source.fileName).message)
        }
        // The archive would be built inside something it's reading.
        let destination = FileNames.realPath(other.location) ?? other.location.path
        let isInside = sources.contains { source in
            guard source.isDirectory, !source.isSymlink, let real = FileNames.realPath(source.url) else { return false }
            return destination == real || destination.hasPrefix(real + "/")
        }
        guard !isInside else { return say(OperationRefusal.folderIntoItself.message) }
        if viewer != nil { closeViewer() }
        let name = sources.count == 1 ? sources[0].name : active.location.lastPathComponent
        var draft = ArchiveDraft(name: name)
        if FileNames.exists(other.location.appending(path: draft.fileName)) {
            draft.name = FileNames.free(other.location.appending(path: draft.fileName)).lastPathComponent
            draft.name = String(draft.name.dropLast(draft.format.ext.count + 1))
        }
        pending = PendingOperation(
            preview: OperationPreview.compress(sources, to: other.location.appending(path: draft.fileName)),
            source: active, destination: other, choice: .replace, archive: draft
        )
        showPending(scroll: true)
    }

    public func updateArchive(_ draft: ArchiveDraft) {
        guard let current = pending, current.archive != nil, let folder = current.preview.folder else { return }
        let sources = current.preview.items.map(\.source)
        pending = PendingOperation(
            preview: OperationPreview.compress(sources, to: folder.appending(path: draft.name.isEmpty ? "untitled" : draft.fileName)),
            source: current.source, destination: current.destination, choice: current.choice, archive: draft
        )
        showPending(scroll: false)
    }

    /// What's stopping this compress, if anything.
    public var archiveProblem: String? {
        guard let draft = pending?.archive, let folder = pending?.preview.folder else { return nil }
        if let problem = FileNames.problem(with: draft.name) { return problem }
        return FileNames.exists(folder.appending(path: draft.fileName)) ? "\(draft.fileName) already exists there." : nil
    }

    /// Opens the dates bar for the selection, with both fields blank and the cursor's modified date as a hint.
    /// A filled field would change that date for every marked file, even one only the other field was meant for.
    public func beginSetDates() {
        guard pending == nil, planning == nil, !hasOpenField else { return }
        guard !active.isInsideArchive else { return say(OperationRefusal.readOnlyArchive.message) }
        guard !active.isResults else { return say("Press Return to open the folder first, then set dates from there.") }
        let sources = active.selectionEntries
        guard !sources.isEmpty else { return say(OperationRefusal.nothingSelected.message) }
        if viewer != nil { closeViewer() }
        let start = (active.cursorEntry?.isParent == false ? active.cursorEntry?.modified : nil) ?? sources[0].modified ?? .now
        let draft = DateDraft(hint: FileDates.format(start))
        pending = PendingOperation(preview: Self.datesPreview(sources, draft, in: active.location), source: active, destination: nil, choice: .replace, dates: draft)
        showPending(scroll: true)
    }

    public func updateDates(_ draft: DateDraft) {
        guard let current = pending, current.dates != nil else { return }
        let sources = current.preview.items.map(\.source)
        pending = PendingOperation(
            preview: Self.datesPreview(sources, draft, in: current.preview.folder), source: current.source, destination: nil, choice: .replace, dates: draft
        )
        showPending(scroll: false)
    }

    private static func datesPreview(_ sources: [FileEntry], _ draft: DateDraft, in folder: URL?) -> OperationPreview {
        let dates = NewDates(created: FileDates.parse(draft.created), modified: FileDates.parse(draft.modified))
        return OperationPreview.setDates(sources.map { ($0, dates) }, in: folder)
    }

    /// What's stopping Set Dates, if anything.
    public var datesProblem: String? {
        guard let draft = pending?.dates else { return nil }
        let fields = [draft.created, draft.modified].map { $0.trimmingCharacters(in: .whitespaces) }
        if fields.allSatisfy(\.isEmpty) { return "Enter a date to set." }
        if fields.contains(where: { !$0.isEmpty && FileDates.parse($0) == nil }) { return "Type dates like 2024-03-12 14:30." }
        return nil
    }

    /// Unpacks the selected archives into the other panel. Inside an archive, it takes out the selection.
    public func beginExtract() {
        if active.isInsideArchive { return begin(.extract) }
        let archives = active.selectionEntries.filter(\.isArchive)
        guard !archives.isEmpty else { return say("Move the cursor to an archive, or mark some first.") }
        begin(.extract, entries: archives)
    }

    public func cancelOperation() {
        pending?.source?.clearPreview()
        pending?.destination?.clearPreview()
        // The name field had focus and is going away, which would leave the keyboard with nothing.
        if pending?.archive != nil || pending?.dates != nil { returnFocus() }
        pending = nil
    }

    public func runOperation() {
        guard let pending, archiveProblem == nil, datesProblem == nil else { return }
        cancelOperation()
        guard pending.preview.runCount(pending.choice) > 0 else {
            return say("Nothing to do: every item was skipped.")
        }
        pending.source?.unmark(pending.preview.items.map(\.source))
        jobs.add(pending.preview, choice: pending.choice)
    }

    public func dismissReport() {
        if !reports.isEmpty { reports.removeFirst() }
    }

    private func showPending(scroll: Bool) {
        guard let pending else { return }
        let (preview, choice) = (pending.preview, pending.choice)
        // Only these take the files away. Compress and extract leave the originals where they are.
        if preview.kind == .setDates {
            let source = pending.source
            let states = Dictionary(preview.items.map { (source?.previewKey($0.source.url) ?? FileNames.key($0.source.url), RowPreview.redating($0.dates ?? NewDates())) }) { first, _ in first }
            source?.showPreview(states: states, ghosts: [], kind: .setDates, scroll: scroll)
            return
        }
        if [.move, .trash, .delete].contains(preview.kind) {
            let source = pending.source
            let leaving = Dictionary(preview.items.map { (source?.previewKey($0.source.url) ?? FileNames.key($0.source.url), RowPreview.leaving) }) { first, _ in first }
            pending.source?.showPreview(states: leaving, ghosts: [], kind: preview.kind, scroll: false)
        }
        guard let destination = pending.destination else { return }
        var states: [String: RowPreview] = [:]
        var ghosts: [FileEntry] = []
        for item in preview.items {
            guard let target = item.target else { continue }
            if let existing = item.existing, choice != .keepBoth {
                states[FileNames.key(target)] = choice == .skip ? .skipped
                    : existing.isDirectory ? .merging : .replacing(existing.age)
            } else if let final = preview.destination(of: item, choice) {
                let isCompress = preview.kind == .compress
                ghosts.append(FileEntry(
                    url: final, fileName: final.lastPathComponent, size: isCompress || item.source.isArchive ? nil : item.source.size,
                    modified: item.source.modified, isDirectory: item.unpacksArchive || (item.source.isDirectory && !isCompress),
                    isPackage: item.source.isPackage
                ))
                states[FileNames.key(final)] = .incoming
            }
        }
        destination.showPreview(states: states, ghosts: ghosts, kind: preview.kind, scroll: scroll)
    }

    // MARK: Viewer

    public var viewerIndex: Int { 1 - activeIndex }

    public func toggleViewer() {
        if viewer == nil {
            let opened = Viewer()
            opened.follow(active.cursorEntry)
            viewer = opened
        } else {
            closeViewer()
        }
    }

    public func closeViewer() {
        viewer?.stopOpening()
        viewer = nil
        returnFocus()
    }

    // MARK: Compare and sync

    /// Compares the two tabs on show. With other tabs to choose from, it asks first, starting from those two.
    public func beginCompare() {
        guard pending == nil, planning == nil, renameSession == nil, compareSession == nil, cleanupSession == nil, !hasOpenField else { return }
        let (left, right) = (panels[0].tab, panels[1].tab)
        let tabs = comparableTabs
        guard panels.contains(where: { $0.tabs.count > 1 }), tabs.count > 1 else {
            compare(left, right)
            return
        }
        let first = tabs.contains { $0.id == left.id } ? left.id : tabs[0].id
        let second = tabs.contains { $0.id == right.id && right.id != first } ? right.id : tabs.first { $0.id != first }?.id
        compareChoice = second.map { CompareChoice(first: first, second: $0) }
    }

    /// Every tab with a real folder, left panel first.
    public var comparableTabs: [TabState] {
        panels.flatMap(\.tabs).filter { $0.results == nil && ArchivePath.split($0.location) == nil }
    }

    public func chooseCompare(_ choice: CompareChoice) {
        compareChoice = choice
    }

    /// Steps one side of the choice through the tabs, for the keyboard.
    public func stepCompare(first isFirst: Bool, by delta: Int) {
        guard var choice = compareChoice else { return }
        let tabs = comparableTabs
        guard let index = tabs.firstIndex(where: { $0.id == (isFirst ? choice.first : choice.second) }) else { return }
        let next = tabs[(index + delta + tabs.count) % tabs.count].id
        if isFirst { choice.first = next } else { choice.second = next }
        compareChoice = choice
    }

    public func cancelCompareChoice() {
        compareChoice = nil
        returnFocus()
    }

    /// A tab that's gone can't be compared, and one not on show closes without the panel changing folder.
    func tabClosed(_ id: UUID) {
        if compareChoice?.first == id || compareChoice?.second == id { cancelCompareChoice() }
    }

    /// Stays open if the two can't be compared, with the reason in the bar, so another tab can be picked.
    public func runCompareChoice() {
        guard let choice = compareChoice else { return }
        let tabs = comparableTabs
        guard let first = tabs.first(where: { $0.id == choice.first }), let second = tabs.first(where: { $0.id == choice.second }) else { return }
        if compare(first, second) { compareChoice = nil }
    }

    /// Takes tabs rather than panels, so any two can be compared, even two in the same panel.
    @discardableResult
    private func compare(_ first: TabState, _ second: TabState) -> Bool {
        func refuse(_ text: String) -> Bool {
            say(text)
            return false
        }
        guard ArchivePath.split(first.location) == nil, ArchivePath.split(second.location) == nil else {
            return refuse(OperationRefusal.readOnlyArchive.message)
        }
        guard first.results == nil, second.results == nil else { return refuse("Compare needs two folders.") }
        guard let one = FileNames.realPath(first.location), let two = FileNames.realPath(second.location) else {
            return refuse("One of the folders can't be read.")
        }
        guard one != two else { return refuse("Both show the same folder.") }
        // A sync between them would copy a folder into itself. The root is inside nothing but holds everything.
        guard one != "/", two != "/", !one.hasPrefix(two + "/"), !two.hasPrefix(one + "/") else { return refuse("One folder is inside the other.") }
        if viewer != nil { closeViewer() }
        compareSession = CompareSession(left: first.location, right: second.location, showHidden: showHidden)
        return true
    }

    public func closeCompare() {
        compareSession?.stop()
        compareSession = nil
        returnFocus()
    }

    /// Runs what the compare screen shows. There's no other way in, so a sync can't skip its preview.
    public func runSync() {
        guard let session = compareSession, session.canSync, jobs.current == nil else { return }
        jobs.add(session.preview, choice: .replace)
    }

    // MARK: Cleanup

    /// Suggests what can go, and finds the largest items in the active panel's folder.
    public func beginCleanup() {
        guard pending == nil, planning == nil, renameSession == nil, compareSession == nil, cleanupSession == nil, !hasOpenField else { return }
        if viewer != nil { closeViewer() }
        let home = FileManager.default.homeDirectoryForCurrentUser
        cleanupSession = CleanupSession(here: active.isInsideArchive ? home : active.location, home: home, volumes: volumes.map(\.url))
    }

    public func closeCleanup() {
        guard cleanupSession != nil else { return }
        if pending != nil { cancelOperation() }
        cleanupSession?.stop()
        cleanupSession = nil
        returnFocus()
    }

    /// Trashes what the cleanup screen has chosen. There's no other way in, so it can't skip its preview.
    public func runCleanup() {
        guard let session = cleanupSession, pending == nil, !session.chosenItems.isEmpty, jobs.current == nil else { return }
        jobs.add(session.preview, choice: .replace)
    }

    /// Leaves the screen for the folder holding the cursor's item, with the cursor on it.
    public func showCleanupItem() {
        guard let session = cleanupSession, session.rows.indices.contains(session.cursor), pending == nil else { return }
        let url = session.rows[session.cursor].url
        closeCleanup()
        active.navigate(to: url.deletingLastPathComponent(), cursor: url)
    }

    /// Asks before emptying, in the status bar, like any permanent delete.
    public func emptyTrash() {
        guard let session = cleanupSession, pending == nil, !session.trash.isEmpty, jobs.current == nil else { return }
        pending = PendingOperation(preview: session.trashPreview, source: nil, destination: nil, choice: .replace)
    }

    // MARK: Moving tabs

    /// A preview, a bar or a screen is tied to the panel it opened on, so tabs stay put while one is open.
    public var canMoveTabs: Bool {
        pending == nil && planning == nil && renameSession == nil && compareSession == nil && cleanupSession == nil && !hasOpenField
    }

    /// Moves a tab to sit before `position` in a panel. In the other panel, it's shown and that panel takes over.
    public func moveTab(_ id: UUID, toPanel index: Int, before position: Int) {
        guard canMoveTabs else { return say("Finish what's open first, then move the tab.") }
        guard let source = panels.first(where: { panel in panel.tabs.contains { $0.id == id } }) else { return }
        let target = panels[index]
        guard source !== target else { return source.reorderTab(id, before: position) }
        // The viewer takes the other panel's place, so a tab moving there wouldn't be seen.
        if viewer != nil { closeViewer() }
        guard let tab = source.giveUpTab(id) else { return }
        // A search finds its tab through this, and carries on filling it.
        if let results = tab.results, find?.id == results.id { find?.panel = target }
        target.take(tab, before: position)
        activate(index)
        returnFocus()
    }

    public func moveTabToOtherPanel() {
        let other = 1 - activeIndex
        moveTab(active.tab.id, toPanel: other, before: panels[other].tabIndex + 1)
    }

    /// Moves the current tab along its strip.
    public func shiftTab(by delta: Int) {
        moveTab(active.tab.id, toPanel: activeIndex, before: active.tabIndex + (delta > 0 ? delta + 1 : delta))
    }

    // MARK: Find Files

    private static let resultsInTheWay = "Switch the other panel away from the results first."

    /// Opens a results tab in the active panel, and the bar that fills it.
    public func beginFind() {
        guard pending == nil, planning == nil, renameSession == nil, compareSession == nil, cleanupSession == nil, !hasOpenField else { return }
        find?.stop()
        if viewer != nil { closeViewer() }
        let panel = active
        let session = FindSession(panel: panel, folder: panel.searchFolder, volumes: volumes.map(\.url), showHidden: showHidden)
        panel.openResults(session.id)
        find = session
    }

    /// Everything below the folder in one flat list, as Total Commander's branch view has it. It's a search
    /// for every name, so it follows the same rules: hidden files as the panel shows them, packages closed.
    public func showAllFiles() {
        guard pending == nil, planning == nil, renameSession == nil, compareSession == nil, cleanupSession == nil, !hasOpenField else { return }
        guard !active.isInsideArchive else { return say("Archives can't be listed flat. Extract it first.") }
        guard !active.isResults else { return say("Open a folder first.") }
        find?.stop()
        if viewer != nil { closeViewer() }
        let panel = active
        let session = FindSession(panel: panel, folder: panel.location, volumes: volumes.map(\.url), showHidden: showHidden)
        session.title = "All in \(panel.location.lastPathComponent)"
        panel.openResults(session.id)
        find = session
        session.scope = .folder
        session.query = FindQuery(name: "*")
        session.closeBar()
    }

    /// Files with the same contents in the active folder, or on its volume, as a results tab in groups.
    public func findDuplicates(onVolume: Bool = false) {
        guard pending == nil, planning == nil, renameSession == nil, compareSession == nil, cleanupSession == nil, !hasOpenField else { return }
        guard !active.isInsideArchive else { return say("Archives can't be searched for duplicates. Extract it first.") }
        guard !active.isResults else { return say("Open a folder first.") }
        find?.stop()
        if viewer != nil { closeViewer() }
        let panel = active
        let session = FindSession(panel: panel, folder: panel.location, volumes: volumes.map(\.url), showHidden: showHidden, findsDuplicates: true)
        let volume = (try? panel.location.resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? "this volume"
        session.title = onVolume ? "Duplicates on \(volume)" : "Duplicates in \(panel.location.lastPathComponent)"
        panel.openResults(session.id)
        find = session
        session.scope = onVolume ? .volume : .folder
        session.query = FindQuery(name: "*")
        session.closeBar()
    }

    /// Free Up Space's way in: copies of one file anywhere in the home folder.
    public func findDuplicatesInHome() {
        closeCleanup()
        active.navigate(to: FileManager.default.homeDirectoryForCurrentUser)
        findDuplicates()
    }

    /// Leaves the bar and keeps the tab, with the search still running if it hasn't finished.
    public func keepFind() {
        guard let find else { return }
        guard !find.query.isEmpty else { return cancelFind() }
        find.closeBar()
        returnFocus()
    }

    public func cancelFind() {
        guard let find else { return }
        find.stop()
        find.closeBar()
        find.panel.closeResults(find.id)
        returnFocus()
    }

    /// Esc in a results tab: a running search stops first, and then the tab closes. Marks clear before either.
    public func escape(in panel: Panel) {
        guard panel.tab.marked.isEmpty else { return panel.clearMarks() }
        if !panel.tab.filter.isEmpty { return panel.setFilter("") }
        guard let id = panel.tab.results?.id else { return }
        if find?.id == id, find?.isSearching == true {
            find?.stop()
        } else {
            panel.closeResults(id)
        }
    }

    // MARK: Multi-rename

    /// Opens on the marked files, or the cursor's. Folders are left out, but packages count as files.
    public func beginRename() {
        guard pending == nil, planning == nil, renameSession == nil, cleanupSession == nil, !hasOpenField else { return }
        let files = active.selectionEntries.filter { !$0.opensAsFolder }
        guard !active.isInsideArchive else { return say(OperationRefusal.readOnlyArchive.message) }
        guard !active.isResults else { return say(Panel.openFolderToRename) }
        guard !files.isEmpty else {
            // The Rename key leads here too, so a lone folder on the cursor is renamed in place.
            let chosen = active.selectionEntries
            if chosen.count == 1, chosen.first?.id == active.cursorEntry?.id { return active.beginRename() }
            return say("Mark the files to rename first.")
        }
        if viewer != nil { closeViewer() }
        renameSession = RenameSession(panel: active, files: files)
    }

    public func cancelRename() {
        renameSession?.stop()
        renameSession = nil
        returnFocus()
    }

    public func runRename() {
        guard let session = renameSession, session.canRun else { return }
        cancelRename()
        // Marks stay for now. If this fails the set is still marked, and if not, the refresh drops them.
        jobs.add(session.preview, choice: .replace)
    }

    fileprivate func registerUndo(of renames: [FileRename]) {
        undoManager?.registerUndo(withTarget: self) { workspace in
            MainActor.assumeIsolated { workspace.reverse(renames) }
        }
        undoManager?.setActionName(renames.count == 1 ? "Rename" : "Multi-Rename")
    }

    /// Runs in the queue like any rename, so it waits for a job using these files and shows its progress.
    /// Redo is registered here, because the undo manager only takes it during the undo.
    private func reverse(_ renames: [FileRename]) {
        let back = renames.map { FileRename(from: $0.to, to: $0.from) }
        registerUndo(of: back)
        let items = back.map { rename in
            let file = FileEntry(url: rename.from, fileName: rename.from.lastPathComponent, size: nil, modified: nil, isDirectory: false)
            return PlannedItem(source: file, target: rename.to, existing: nil)
        }
        var preview = OperationPreview(kind: .rename, folder: back.first?.to.deletingLastPathComponent(), items: items, alreadyThere: 0)
        preview.isUndo = true
        jobs.add(preview, choice: .replace)
    }

    // MARK: Undoing copies and moves

    /// Registers the step that would reverse the last one: the undo of a copy or move, or its redo.
    fileprivate func registerUndo(of kind: OperationKind, _ transfers: [FileRename], undoing: Bool) {
        registerStep(kind == .copy ? "Copy" : "Move") { $0.replay(kind, transfers, undoing: undoing) }
    }

    /// For anything that finishes outside the event that started it, such as a job.
    private func registerStep(_ name: String, _ step: @escaping @MainActor (Workspace) -> Void) {
        guard let undoManager else { return }
        // A job ends outside any event, and a manager that doesn't group by event would refuse it without a group.
        let needsGroup = !undoManager.groupsByEvent && undoManager.groupingLevel == 0 && !undoManager.isUndoing && !undoManager.isRedoing
        if needsGroup { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: self) { workspace in
            MainActor.assumeIsolated { step(workspace) }
        }
        undoManager.setActionName(name)
        if needsGroup { undoManager.endUndoGrouping() }
    }

    // MARK: Undoing dates

    fileprivate func registerUndo(ofDates changes: [DateChange], undoing: Bool) {
        registerStep("Set Dates") { $0.replayDates(changes, undoing: undoing) }
    }

    /// Puts each item's old dates back, or for a redo, the new ones again.
    private func replayDates(_ changes: [DateChange], undoing: Bool) {
        registerUndo(ofDates: changes, undoing: !undoing)
        let items = changes.compactMap { change in LocalSource.entry(change.url).map { ($0, undoing ? change.old : change.new) } }
        guard !items.isEmpty else { return say("Nothing to \(undoing ? "undo" : "redo"): those files have gone.") }
        var preview = OperationPreview.setDates(items, in: items[0].0.url.deletingLastPathComponent())
        preview.isUndo = true
        jobs.add(preview, choice: .replace)
    }

    /// A date typed in Get Info, which changes at once, as permissions do there, and can be undone.
    public func setInfoDate(_ text: String, isCreated: Bool) {
        guard let session = infoSession else { return }
        // The field shows minutes only, so Return on an untouched one would quietly drop the seconds.
        let current = isCreated ? session.info.created : session.info.modified
        if let current, FileDates.format(current) == text.trimmingCharacters(in: .whitespaces) { return }
        guard let date = FileDates.parse(text) else { return session.report("Type the date like 2024-03-12 14:30.") }
        if let change = session.setDates(isCreated ? NewDates(created: date) : NewDates(modified: date)) {
            registerUndo(ofDates: [change], undoing: true)
            for panel in panels { panel.refresh() }
        }
    }

    /// Undoing a copy trashes the copies, and undoing a move moves the files back. Nothing is replaced on
    /// the way: an item whose old place has been filled, or a copy changed since, is left and reported.
    private func replay(_ kind: OperationKind, _ transfers: [FileRename], undoing: Bool) {
        registerUndo(of: kind, transfers, undoing: !undoing)
        let items: [PlannedItem] = transfers.compactMap { step in
            let (from, to) = undoing ? (step.to, step.from) : (step.from, step.to)
            guard let entry = LocalSource.entry(from) else { return nil }
            // A trashed copy carries its original along, to check it against.
            return PlannedItem(source: entry, target: to, existing: nil)
        }
        guard !items.isEmpty else { return say("Nothing to \(undoing ? "undo" : "redo"): those files have gone.") }
        let isTrash = kind == .copy && undoing
        var preview = OperationPreview(kind: isTrash ? .trash : kind, folder: isTrash ? nil : items[0].target?.deletingLastPathComponent(), items: items, alreadyThere: 0)
        preview.isUndo = true
        jobs.add(preview, choice: .skip)
    }

    // MARK: Get Info

    /// About the cursor's item, or the folder itself on the `..` row.
    public func beginInfo() {
        guard infoSession == nil, !hasOpenField else { return }
        guard !active.isInsideArchive else { return say("Copy this out of the archive to see its details.") }
        let url = active.cursorEntry.map { $0.isParent ? active.location : $0.url } ?? active.location
        guard let info = FileInfo.read(url) else { return say("That item can't be read.") }
        infoSession = InfoSession(info)
    }

    public func closeInfo() {
        infoSession?.stop()
        infoSession = nil
        returnFocus()
    }

    /// AirDrop, Mail, Messages and the rest, through the system's share picker.
    public func share() {
        guard !active.isInsideArchive else { return say("Copy files out of the archive to share them.") }
        let urls = active.selectionEntries.map(\.url)
        guard !urls.isEmpty else { return say(OperationRefusal.nothingSelected.message) }
        desktop.share(urls)
    }

    // MARK: Volumes

    /// The volume holding a folder, unless that's the startup disk, which can't be ejected.
    public func volume(of folder: URL) -> URL? {
        let real = ArchivePath.split(folder)?.archive ?? folder
        guard let volume = (try? real.resourceValues(forKeys: [.volumeURLKey]))?.volume, volume.path != "/" else { return nil }
        return volume
    }

    /// Whether the active panel is on a volume that can be ejected. From the mounted list, so drawing a menu
    /// never waits on a sleeping network volume.
    public var canEject: Bool {
        volumes.contains { $0.url.path != "/" && FileNames.isInside(active.location, $0.url) }
    }

    /// Ejects a volume, or the active panel's. Panels showing it move to the home folder first, so they don't hold it.
    public func eject(_ volume: URL? = nil) {
        guard let volume = volume ?? self.volume(of: active.location) else { return say("The startup disk can't be ejected.") }
        // A job could be reading or writing there, and stopping it halfway is the job's own decision.
        guard jobs.current == nil, runningCommand == nil else { return say("Wait for what's running to finish, then eject.") }
        let name = (try? volume.resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? volume.lastPathComponent
        let home = FileManager.default.homeDirectoryForCurrentUser
        let moved = panels.filter { FileNames.isInside($0.location, volume) }.map { ($0, $0.location) }
        for (panel, _) in moved { panel.navigate(to: home) }
        if let viewer, let url = viewer.url, FileNames.isInside(url, volume) { closeViewer() }
        say("Ejecting \(name)…")
        Task {
            if let problem = await desktop.eject(volume) {
                // Still mounted, so the panels go back to where they were.
                for (panel, location) in moved where panel.location == home { panel.navigate(to: location) }
                say(problem)
            } else {
                refreshVolumes()
                say("Ejected \(name).")
            }
        }
    }

    // MARK: iCloud

    /// Downloads the selection, or with `evict`, removes the downloaded copy and leaves it in iCloud.
    public func download(evict: Bool = false) {
        guard !active.isInsideArchive else { return say(OperationRefusal.readOnlyArchive.message) }
        let urls = active.selectionEntries.map(\.url)
        guard !urls.isEmpty else { return say(OperationRefusal.nothingSelected.message) }
        let panel = active
        Task {
            let problems = await Task.detached(priority: .userInitiated) { evict ? CloudFiles.evict(urls) : CloudFiles.download(urls) }.value
            let done = urls.count - problems.count
            let items = "\(done) item\(done == 1 ? "" : "s")"
            if let first = problems.first {
                say(done > 0 ? "\(evict ? "Removed the download of" : "Downloading") \(items). \(first)" : first)
            } else {
                say(evict ? "Removed the download of \(items). They stay in iCloud." : "Downloading \(items).")
            }
            panel.refresh()
        }
    }

    // MARK: Palette

    public func openPalette() {
        guard renameSession == nil, compareSession == nil, cleanupSession == nil else { return }
        isPaletteOpen = true
    }

    public func closePalette() {
        isPaletteOpen = false
        returnFocus()
    }

    // MARK: Hand-offs

    public func edit() {
        guard let entry = active.cursorEntry, !entry.isParent, !entry.isDirectory else {
            return say("Move the cursor to a file to edit it.")
        }
        if active.isInsideArchive { return say(OperationRefusal.readOnlyArchive.message) }
        desktop.edit(entry.url)
    }

    public func openTerminal() {
        desktop.openTerminal(active.realFolder)
    }

    /// Copies the selection's paths, or the folder's if nothing is selected.
    public func copyPath() {
        let paths = active.selectionEntries.map(\.url.path)
        desktop.copyText((paths.isEmpty ? [active.location.path] : paths).joined(separator: "\n"))
        say(paths.count > 1 ? "Copied \(paths.count) paths." : "Copied the path.")
    }

    // MARK: Command line

    public func focusCommandLine() {
        commandLineTick += 1
    }

    /// `cd` moves the active panel. Anything else runs in its folder, and any output opens in the viewer.
    public func runCommandLine(_ line: String) {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        if let path = Self.cdTarget(text) {
            commandTask = Task {
                if let problem = await goTo(path: path) { say(problem) }
            }
            return
        }
        runShell(text, arguments: ["-lc", text], environment: nil)
    }

    /// Runs through the login shell in the active panel's folder, and shows any output in the viewer.
    /// `text` names it while it runs and afterwards.
    private func runShell(_ text: String, arguments: [String], environment: [String: String]?) {
        guard runningCommand == nil else { return say("A command is already running.") }
        let output = FileManager.default.temporaryDirectory.appending(path: "commander-output-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: output.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: output) else {
            return say("The command couldn't start.")
        }
        let process = Process()
        process.executableURL = URL(filePath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        // A login shell, because an app started from the Dock doesn't get the user's PATH.
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.currentDirectoryURL = active.realFolder
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = handle
        self.process = process
        wasStopped = false
        runningCommand = text
        commandTask = Task {
            let status = await withCheckedContinuation { (finished: CheckedContinuation<Int32, Never>) in
                process.terminationHandler = { finished.resume(returning: $0.terminationStatus) }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    finished.resume(returning: 127)
                }
            }
            try? handle.close()
            commandFinished(text, status: status, output: output)
        }
    }

    public func stopCommand() {
        checksumControl?.cancel()
        guard let process, process.isRunning else { return }
        wasStopped = true
        process.terminate()
    }

    /// The folder a plain `cd` asks for. Anything using shell syntax is left to the shell.
    private static func cdTarget(_ text: String) -> String? {
        guard text == "cd" || text.hasPrefix("cd "),
              text.rangeOfCharacter(from: CharacterSet(charactersIn: ";&|<>$`()*?")) == nil else { return nil }
        let path = text.dropFirst(2).trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .replacingOccurrences(of: "\\ ", with: " ")
        return path.isEmpty ? "~" : path
    }

    /// Waits for a command line entry to finish, including cleanup when stopping.
    public func commandDone() async {
        await commandTask?.value
    }

    private func commandFinished(_ text: String, status: Int32, output: URL) {
        process = nil
        runningCommand = nil
        for panel in panels { panel.refresh() }
        say(wasStopped ? "Stopped \(text)." : status == 0 ? "Finished \(text)." : "\(text) exited with status \(status).")
        let size = (try? output.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if size > 0, pending == nil {
            let shown = viewer ?? Viewer()
            // The viewer keeps the file open, so its name can go right away.
            shown.pin(output, title: "Output of \(text)", cursor: active.cursorEntry)
            viewer = shown
        }
        try? FileManager.default.removeItem(at: output)
    }

    // MARK: Filter

    public func beginFilter() {
        guard !hasOpenField, pending == nil else { return }
        filterPanel = active
    }

    public func updateFilter(_ text: String) {
        filterPanel?.setFilter(text)
    }

    /// Return: the filter stays, and Esc in the panel ends it.
    public func keepFilter() {
        filterPanel = nil
        returnFocus()
    }

    /// Esc in the bar: the filter goes with it.
    public func cancelFilter() {
        filterPanel?.setFilter("")
        keepFilter()
    }

    // MARK: Bookmarks

    /// Restores the saved list. Paths, so a folder that has gone still shows.
    public func loadBookmarks(_ urls: [URL]) {
        bookmarks = urls
    }

    public func beginBookmarks() {
        guard !hasOpenField, pending == nil else { return }
        bookmarkBar = BookmarkBar(chosen: 0, missing: [])
        // Looked at once, off the main thread, as a bookmark on a sleeping server can take a while to answer.
        let paths = bookmarks.map(\.path)
        bookmarkCheck = Task {
            let missing = await Task.detached(priority: .userInitiated) { Set(paths.filter { !FileManager.default.fileExists(atPath: $0) }) }.value
            if !Task.isCancelled, bookmarkBar != nil { bookmarkBar?.missing = missing }
        }
    }

    /// Waits for the open list's look at its folders. Used by tests.
    public func bookmarksChecked() async {
        await bookmarkCheck?.value
    }

    public func stepBookmark(by delta: Int) {
        guard !bookmarks.isEmpty else { return }
        bookmarkBar?.chosen = ((bookmarkBar?.chosen ?? 0) + delta + bookmarks.count) % bookmarks.count
    }

    public func closeBookmarks() {
        bookmarkCheck?.cancel()
        bookmarkBar = nil
        returnFocus()
    }

    /// Goes to a bookmark, by its place in the list. One whose folder has gone says so and stays listed.
    public func goToBookmark(_ index: Int) {
        guard bookmarks.indices.contains(index) else { return }
        let url = bookmarks[index]
        closeBookmarks()
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else {
            return say("\(url.path) isn't there now. If it's on a drive, plug it in and try again.")
        }
        active.navigate(to: url)
    }

    /// A bookmark's name, with its enclosing folder when another bookmark shares the name.
    public func bookmarkTitle(_ index: Int) -> String {
        let name = bookmarks[index].lastPathComponent
        let isShared = bookmarks.indices.contains { $0 != index && bookmarks[$0].lastPathComponent == name }
        return isShared ? "\(name)  \(Places.folderText(of: bookmarks[index]))" : name
    }

    /// Adds the active panel's folder, or says why it can't be.
    public func addBookmark() {
        guard !active.isInsideArchive, !active.isResults else { return say("Only a folder can be bookmarked.") }
        let url = active.location.standardizedFileURL
        guard !bookmarks.contains(where: { $0.standardizedFileURL.path == url.path }) else { return say("\(url.lastPathComponent) is already bookmarked.") }
        bookmarks.append(url)
        saveBookmarks(bookmarks)
        bookmarkBar?.chosen = bookmarks.count - 1
        say("Bookmarked \(url.lastPathComponent).")
    }

    public func removeBookmark() {
        guard let index = bookmarkBar?.chosen, bookmarks.indices.contains(index) else { return }
        let gone = bookmarks.remove(at: index)
        saveBookmarks(bookmarks)
        bookmarkBar?.chosen = max(min(index, bookmarks.count - 1), 0)
        say("Removed the bookmark for \(gone.lastPathComponent).")
    }

    // MARK: User commands

    public func loadUserCommands(_ commands: [UserCommand]) {
        userCommands = commands
    }

    /// From Settings, as typed, since it saves on each keystroke.
    public func setUserCommands(_ commands: [UserCommand]) {
        userCommands = commands
        saveUserCommands(userCommands)
        if let chosen = userCommandChosen { userCommandChosen = min(chosen, max(userCommands.count - 1, 0)) }
    }

    public func beginUserCommands() {
        guard !hasOpenField, pending == nil else { return }
        userCommandChosen = 0
    }

    public func stepUserCommand(by delta: Int) {
        guard !userCommands.isEmpty else { return }
        userCommandChosen = ((userCommandChosen ?? 0) + delta + userCommands.count) % userCommands.count
    }

    public func closeUserCommands() {
        userCommandChosen = nil
        returnFocus()
    }

    /// Runs a command, by its place in the list. It's the user's own line, so nothing here can preview or undo it.
    public func runUserCommand(_ index: Int) {
        guard userCommands.indices.contains(index) else { return }
        if userCommandChosen != nil { closeUserCommands() }
        var command = userCommands[index]
        command.name = command.name.trimmingCharacters(in: .whitespaces)
        command.line = command.line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.line.isEmpty else { return say("\(command.name.isEmpty ? "That command" : command.name) has no line to run. Add one in Settings.") }
        guard !active.isInsideArchive else { return say("Files in an archive have no path a shell can use. Extract them first.") }
        let other = panels[1 - activeIndex]
        let file = active.cursorEntry.flatMap { $0.isParent ? nil : $0.url }
        // Inside an archive the other panel has no folder a shell could write to, and the archive's own folder would mislead.
        let launch = command.launch(file: file, folder: active.realFolder, other: other.isInsideArchive ? nil : other.realFolder, selection: active.selectionEntries.map(\.url))
        runShell(command.title, arguments: launch.arguments, environment: launch.environment)
    }

    // MARK: Browse Together

    public func toggleBrowseTogether() {
        if isBrowsingTogether { return stopBrowsingTogether("Browse Together is off.") }
        guard !panels.contains(where: \.isResults) else { return say("Browse Together needs a folder in both panels, not results.") }
        isBrowsingTogether = true
        say("Browse Together is on. Opening a folder here opens the one of the same name in the other panel.")
    }

    private func stopBrowsingTogether(_ reason: String) {
        isBrowsingTogether = false
        following?.cancel()
        following = nil
        say(reason)
    }

    /// Called whenever a panel shows another folder or tab. A step is followed by the other panel. Anything else
    /// is a jump, after which the two folders no longer correspond, so the pairing ends.
    func panelMoved(_ panel: Panel, step: PanelStep?) {
        guard isBrowsingTogether, !isFollowing else { return }
        guard let step else { return stopBrowsingTogether("Browse Together ended, because a panel went somewhere else.") }
        guard let other = panels.first(where: { $0 !== panel }) else { return }
        let previous = following
        following = Task {
            await previous?.value
            // The other panel may still be listing its last step, and the name is looked for in what it lists.
            // A sleeping network drive can take minutes, and the panels mustn't sit apart while the mark says they're paired.
            let deadline = ContinuousClock.now + followLimit
            while other.isLoading, isBrowsingTogether, !Task.isCancelled {
                guard ContinuousClock.now < deadline else {
                    return stopBrowsingTogether("Browse Together ended, because the other panel is taking too long to list its folder.")
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard isBrowsingTogether, !Task.isCancelled else { return }
            switch step {
            case .up:
                guard let parent = other.tab.parent else { return stopBrowsingTogether("Browse Together ended, because the other panel can't go up.") }
                follow { other.navigate(to: parent, cursor: other.location) }
            case .into(let name):
                guard let folder = other.folder(named: name) else {
                    return stopBrowsingTogether("Browse Together ended, because the other panel has no folder named \(name).")
                }
                follow { other.navigate(to: folder.url) }
            }
        }
    }

    private func follow(_ move: () -> Void) {
        isFollowing = true
        defer { isFollowing = false }
        move()
    }

    /// Waits for the other panel to follow. Used by tests.
    public func followed() async {
        await following?.value
        for panel in panels { await panel.loaded() }
    }

    // MARK: Job queue

    /// Lists the waiting jobs in the status bar, where one can go first or be cancelled before it starts.
    public func beginQueue() {
        guard !hasOpenField, pending == nil else { return }
        guard jobs.current != nil || !jobs.waiting.isEmpty else { return say("Nothing is running or waiting.") }
        queueChosen = 0
    }

    public func closeQueue() {
        queueChosen = nil
        returnFocus()
    }

    public func stepQueue(by delta: Int) {
        guard let chosen = queueChosen, !jobs.waiting.isEmpty else { return }
        queueChosen = (chosen + delta + jobs.waiting.count) % jobs.waiting.count
    }

    /// The chosen waiting job runs next.
    public func moveChosenJobToFront() {
        guard let chosen = queueChosen, jobs.waiting.indices.contains(chosen) else { return }
        let job = jobs.waiting[chosen]
        jobs.moveToFront(job.id)
        queueChosen = 0
        say("\(job.title) runs next.")
    }

    public func cancelChosenJob() {
        guard let chosen = queueChosen, jobs.waiting.indices.contains(chosen) else { return }
        let job = jobs.waiting[chosen]
        jobs.cancel(job.id)
        queueChosen = max(min(chosen, jobs.waiting.count - 1), 0)
        say("Cancelled \(job.title). Nothing was changed.")
    }

    /// Pauses the running job at its next safe point, or lets it carry on.
    public func togglePause() {
        guard let job = jobs.current else { return }
        if job.isPaused {
            jobs.resumeCurrent()
            say("Resumed \(job.title).")
        } else if !job.canPause {
            say("\(job.title) can't stop halfway, so it can't be paused. Stop it, or let it finish.")
        } else {
            jobs.pauseCurrent()
            say("Paused \(job.title). Nothing is left half written.")
        }
    }

    // MARK: Links

    /// Names a symbolic link in the other panel, pointing at the cursor's item by its full path.
    public func beginNewLink() {
        guard pending == nil, !hasOpenField else { return }
        guard let entry = active.cursorEntry, !entry.isParent else { return say("Move the cursor to the item to link to.") }
        let other = panels[1 - activeIndex]
        guard !active.isInsideArchive, !other.isInsideArchive else { return say(OperationRefusal.readOnlyArchive.message) }
        guard !other.isResults else { return say(Self.resultsInTheWay) }
        guard other.tab.failure == nil, other.edit == nil else { return say("The other panel's folder can't take a link right now.") }
        if viewer != nil { closeViewer() }
        activate(1 - activeIndex)
        other.beginLink(to: entry)
    }

    // MARK: Archive passwords

    /// Asks for the password of the archive the panel is inside, or the one on the cursor.
    public func beginPassword() {
        guard !hasOpenField, pending == nil else { return }
        let archive = ArchivePath.split(active.location)?.archive
            ?? active.selectionEntries.first(where: \.isArchive).map(\.url)
        guard let archive else { return say("Move the cursor to an archive, or open one, then enter its password.") }
        passwordArchive = archive
    }

    /// Kept for this session only. The panels list again, since an archive that hides its names can now be read.
    public func setPassword(_ password: String) {
        guard let archive = passwordArchive else { return }
        passwordArchive = nil
        returnFocus()
        guard !password.isEmpty else { return }
        ArchivePasswords.set(password, for: archive)
        for panel in panels where ArchivePath.split(panel.location)?.archive == archive || panel.location == archive.deletingLastPathComponent() {
            panel.refresh()
        }
        say("Password set for \(archive.lastPathComponent) until Commander quits. Extract again to use it.")
    }

    public func cancelPassword() {
        passwordArchive = nil
        returnFocus()
    }

    // MARK: Checksums

    /// SHA-256 of the selected files, opened in the viewer. Folders are left out.
    public func checksum() {
        guard !active.isInsideArchive else { return say("Copy files out of the archive to check them.") }
        let urls = active.selectionEntries.filter { !$0.isDirectory }.map(\.url)
        guard !urls.isEmpty else { return say("Move the cursor to a file, or mark some first.") }
        let title = "SHA-256 of \(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files")"
        showInViewer("SHA-256", title: title, done: urls.count == 1 ? "Checked 1 file." : "Checked \(urls.count) files.") { control in
            Checksum.report(urls, control: control)
        }
    }

    /// Checks the files a checksum file on the cursor lists, and shows which match.
    public func verifyChecksums() {
        guard !active.isInsideArchive else { return say("Copy the files out of the archive to check them.") }
        guard let list = active.cursorEntry, !list.isParent, !list.isDirectory else {
            return say("Move the cursor to a checksum file, such as SHA256SUMS or a .sha256 file.")
        }
        showInViewer("Verify Checksums", title: "Checking \(list.fileName)", done: "Checked \(list.fileName).") { control in
            Checksum.verify(list.url, control: control)
        }
    }

    /// Runs `work` off the main thread and shows its text in the viewer. It shows as a running command, so Stop works.
    private func showInViewer(_ name: String, title: String, done: String, _ work: @escaping @Sendable (JobControl) -> String) {
        guard runningCommand == nil else { return say("A command is already running.") }
        let control = JobControl()
        checksumControl = control
        runningCommand = name
        commandTask = Task {
            let text = await Task.detached(priority: .userInitiated) { work(control) }.value
            checksumControl = nil
            runningCommand = nil
            guard !control.isCancelled else { return say("Stopped \(name).") }
            let output = FileManager.default.temporaryDirectory.appending(path: "commander-output-\(UUID().uuidString)")
            guard (try? text.write(to: output, atomically: false, encoding: .utf8)) != nil else { return say("The result couldn't be shown.") }
            let shown = viewer ?? Viewer()
            shown.pin(output, title: title, cursor: active.cursorEntry)
            viewer = shown
            try? FileManager.default.removeItem(at: output)
            say(done)
        }
    }

    // MARK: Inside archives

    /// Opens a file inside an archive by unpacking it somewhere temporary first.
    /// shortcut: the temporary copy stays until the system clears it. Track and remove these if they pile up.
    fileprivate func openInArchive(_ entry: FileEntry) {
        guard let place = ArchivePath.split(entry.url) else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "commander-open-\(UUID().uuidString)", directoryHint: .isDirectory)
        let target = folder.appending(path: entry.fileName)
        say("Opening \(entry.fileName)…")
        Task {
            let problem = await Task.detached(priority: .userInitiated) { () -> String? in
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                } catch {
                    return error.localizedDescription
                }
                do throws(OperationError) {
                    _ = try ArchiveExtractor().extract(place.archive, inner: place.inner, to: target, conflict: .skip)
                    return nil
                } catch {
                    return error.message
                }
            }.value
            if let problem { say(problem) } else { openFile(target) }
        }
    }

    // MARK: Clipboard

    /// Puts files on the clipboard. What's in an archive has no real path for another app to read.
    public func copyFiles(_ entries: [FileEntry], in panel: Panel) {
        guard !panel.isInsideArchive else { return say("Copy files out of an archive with F5.") }
        guard !entries.isEmpty else { return }
        desktop.copyFiles(entries.map(\.url))
    }

    /// Starts a copy or move of files from the clipboard into the active panel.
    public func paste(_ urls: [URL], move: Bool) {
        guard !active.isResults else { return say("Open a folder first.") }
        let entries = urls.compactMap(LocalSource.entry)
        begin(move ? .move : .copy, entries: entries, into: active.location)
    }

    private func previewPattern() {
        guard let bar = patternBar else { return }
        bar.panel.preview(Glob(bar.text), marks: bar.marks)
    }

    public func say(_ text: String) {
        message = text
        messageTask?.cancel()
        messageTask = Task {
            try? await Task.sleep(for: .seconds(4.5))
            if !Task.isCancelled { message = nil }
        }
    }

    static let serverSchemes: Set<String> = ["smb", "cifs", "afp", "nfs", "ftp", "http", "https", "webdav"]

    /// Goes to a typed path, or mounts a typed server address and goes there. Returns what went wrong, if anything.
    public func goTo(path: String) async -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        if trimmed.contains("://") {
            guard let server = URL(string: trimmed), let scheme = server.scheme?.lowercased(), Self.serverSchemes.contains(scheme),
                  server.host?.isEmpty == false else {
                return "Type a server address, like smb://server/share."
            }
            switch await desktop.mount(server) {
            case .success(let folder):
                refreshVolumes()
                active.navigate(to: folder)
                return nil
            case .failure(let failure):
                return failure.message
            }
        }
        let typed = (trimmed as NSString).expandingTildeInPath
        guard !typed.isEmpty else { return "Enter a folder path." }
        let url = typed.hasPrefix("/")
            ? URL(filePath: typed, directoryHint: .isDirectory)
            : active.location.appending(path: typed, directoryHint: .isDirectory)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else {
            return "That folder does not exist."
        }
        active.navigate(to: url.standardizedFileURL)
        return nil
    }
}

/// One panel: its tabs and what the current tab shows.
@MainActor
@Observable
public final class Panel {
    public private(set) var tabs: [TabState]
    public private(set) var tabIndex = 0
    public private(set) var rows: [FileEntry] = []
    public private(set) var cursorIndex = 0
    /// Changes whenever `rows` does, so a table reloads only when it must.
    public private(set) var rowsVersion = 0
    public private(set) var freeSpace: Int64?
    public private(set) var isLoading = false
    /// Changes whenever a row's mark does, so a table redraws only its visible rows.
    public private(set) var marksVersion = 0
    public private(set) var markedCount = 0
    public private(set) var markedSize: Int64 = 0
    /// A Shift range under way: the row it began on, and what it marked itself.
    @ObservationIgnored private var range: (anchor: Int, added: Set<String>)?
    public private(set) var query = ""
    public private(set) var queryFailed = false
    /// True while folders are still being measured, so totals may grow.
    public private(set) var isMeasuring = false
    /// A row name being typed: a new folder, or a rename.
    public private(set) var edit: EditState?
    /// The kind of operation being previewed, which sets the colour of preview rows.
    public private(set) var previewKind: OperationKind?
    /// Bumped to ask the table to bring `scrollTarget` into view.
    public private(set) var scrollRequest = 0
    public private(set) var scrollTarget = 0

    @ObservationIgnored weak var workspace: Workspace?
    @ObservationIgnored private let source: any FileSource
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var watch: (any FileWatch)?
    @ObservationIgnored private var watchedURL: URL?
    @ObservationIgnored private var refreshDelay: Task<Void, Never>?
    @ObservationIgnored private var lastLoadDuration = Duration.zero
    /// What the listing on show read besides the basics, so a sort knows whether it has what it sorts by.
    @ObservationIgnored private var loadedDetails: ListingDetails = []
    @ObservationIgnored private var measuring: Task<Void, Never>?
    @ObservationIgnored private var measureQueue: [FileEntry] = []
    @ObservationIgnored private var measuringPath: String?
    @ObservationIgnored private var markPreview: MarkPreview?
    @ObservationIgnored private var markCounting: Task<Void, Never>?
    @ObservationIgnored private var rowStates: [String: RowPreview] = [:]
    @ObservationIgnored private var ghosts: [FileEntry] = []
    /// The row of a folder or file being named, which isn't on disk until the name is committed.
    @ObservationIgnored private var draft: FileEntry?
    var draftRow: FileEntry? { draft }
    @ObservationIgnored private var cursorBeforeDraft: URL?

    init(tabs: [TabState], source: any FileSource) {
        self.tabs = tabs
        self.source = source
    }

    func restoreTab(_ index: Int) {
        tabIndex = tabs.indices.contains(index) ? index : 0
    }

    var session: PanelSession {
        var saved = tabs
        saved[tabIndex].savedCursor = cursorEntry?.url
        return PanelSession(tabs: saved.map(TabSession.init), tabIndex: tabIndex)
    }

    public var tab: TabState { tabs[tabIndex] }
    public var location: URL { tab.location }
    public var cursorEntry: FileEntry? { rows.indices.contains(cursorIndex) ? rows[cursorIndex] : nil }
    /// What an action would apply to: the marks, or else the cursor's file.
    public var selectionCount: Int { markedCount > 0 ? markedCount : (cursorEntry?.isParent == false ? 1 : 0) }
    public var selectionSize: Int64 { markedCount > 0 ? markedSize : (cursorEntry?.isParent == false ? cursorEntry?.size ?? 0 : 0) }
    public var canGoBack: Bool { !tab.back.isEmpty }
    public var canGoForward: Bool { !tab.forward.isEmpty }
    public var hiddenCount: Int { (workspace?.showHidden ?? false) ? 0 : tab.entries.count { $0.isHidden } }
    public var visibleCount: Int { tab.entries.count - hiddenCount }
    /// Rows on show apart from `..`, which a filter makes fewer than `visibleCount`.
    public var shownCount: Int { rows.count { !$0.isParent } - (draftRow == nil ? 0 : 1) }

    /// Hides the rows that don't match. Marks on hidden rows are dropped by the rebuild, so nothing unseen is acted on.
    public func setFilter(_ text: String) {
        tabs[tabIndex].filter = text.trimmingCharacters(in: .whitespaces)
        rebuildRows()
    }
    public var visibleSize: Int64 {
        let showHidden = workspace?.showHidden ?? false
        return tab.entries.reduce(0) { $0 + (showHidden || !$1.isHidden ? $1.size ?? 0 : 0) }
    }

    // MARK: Loading

    /// Waits until the folder is loaded. Used by tests and at launch.
    /// It loops, because a change on disk can start a newer load that cancels the one being waited for.
    public func loaded() async {
        await loading?.value
        while isLoading {
            await Task.yield()
            await loading?.value
        }
    }

    public func refresh() {
        load(cursor: cursorEntry?.url)
    }

    /// Refreshes with the cursor staying on its file if a rename gave it a new name.
    func refresh(following renames: [FileRename]) {
        guard let cursor = cursorEntry?.url, let folder = renames.first?.from.deletingLastPathComponent(),
              FileNames.realPath(folder) == FileNames.realPath(location) else { return refresh() }
        // By name, because one folder can have several paths.
        let key = FileNames.key(cursor)
        load(cursor: renames.first { FileNames.key($0.from) == key }?.to ?? cursor)
    }

    func loadSaved() {
        load(cursor: tab.savedCursor)
    }

    private func load(cursor: URL?, followMissing: Bool = false) {
        generation += 1
        let current = generation
        let url = location
        let sort = tab.sort
        let details = (workspace?.listingDetails ?? []).union(ExtraColumn(sort.key)?.details ?? [])
        refreshDelay?.cancel()
        refreshDelay = nil
        loading?.cancel()
        if let results = tab.results, workspace?.find?.id == results.id, workspace?.find?.isSearching == true {
            // Still arriving, in the order they were found. The list is sorted once it's whole.
            isLoading = false
            loadedDetails = []
            tabs[tabIndex].entries = results.entries
            return rebuildRows(cursor: cursor)
        }
        isLoading = true
        let found = tab.results?.entries
        let duplicates = tab.results?.duplicates
        let started = ContinuousClock.now
        loading = Task { [source] in
            let result: Result<Listing, ListingError>
            var pruned: Duplicates?
            do throws(ListingError) {
                if let found {
                    let current = await Self.current(found, sort: sort, details: details, duplicates: duplicates)
                    pruned = current.duplicates
                    result = .success(current.listing)
                } else {
                    result = .success(try await source.list(url, sort: sort, details: details))
                }
            } catch {
                result = .failure(error)
            }
            guard current == generation else { return }
            isLoading = false
            lastLoadDuration = .now - started
            loadedDetails = details
            if let pruned { tabs[tabIndex].results?.duplicates = pruned }
            apply(result, cursor: cursor, followMissing: followMissing)
        }
    }

    /// Results as they are now. A file that has gone drops out, and one that changed shows its new size.
    /// A duplicate left on its own drops out too, as it's no longer a duplicate.
    private nonisolated static func current(
        _ found: [FileEntry], sort: FileSort, details: ListingDetails, duplicates: Duplicates?
    ) async -> (listing: Listing, duplicates: Duplicates?) {
        await Task.detached(priority: .userInitiated) {
            // New URLs, because each one remembers what it was last told about its file.
            let entries = found.compactMap { LocalSource.entry(URL(filePath: $0.url.path), details: details) }
            guard let duplicates else { return (Listing(entries: sort.sorted(entries), freeSpace: nil), nil) }
            let kept = duplicates.kept(entries)
            return (Listing(entries: kept.duplicates.sorted(kept.entries, by: sort), freeSpace: nil), kept.duplicates)
        }.value
    }

    private func apply(_ result: Result<Listing, ListingError>, cursor: URL?, followMissing: Bool) {
        switch result {
        case .success(let listing):
            tabs[tabIndex].entries = withKnownSizes(listing.entries)
            tabs[tabIndex].results?.entries = listing.entries
            tabs[tabIndex].failure = nil
            freeSpace = listing.freeSpace
            if let notice = listing.notice { workspace?.say(notice) }
            if !isResults { startWatching() }
            rebuildRows(cursor: cursor)
            measureMarkedFolders()
            return
        case .failure(let error):
            if error == .notFound, followMissing, let existing = nearestExisting() {
                workspace?.say("That folder is gone, so this panel moved to \(existing.lastPathComponent).")
                replaceLocation(with: existing)
                return
            }
            tabs[tabIndex].entries = []
            tabs[tabIndex].failure = error
            freeSpace = nil
            stopWatching()
        }
        rebuildRows(cursor: cursor)
    }

    private func nearestExisting() -> URL? {
        var url = location
        while url.path != "/" {
            url = url.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    private func withKnownSizes(_ entries: [FileEntry]) -> [FileEntry] {
        let sizes = tab.folderSizes
        guard !sizes.isEmpty else { return entries }
        return entries.map { entry in
            var entry = entry
            if let size = sizes[entry.url.path] { entry.size = size }
            return entry
        }
    }

    private func replaceLocation(with url: URL) {
        workspace?.panelMoved(self, step: nil)
        tabs[tabIndex].relocate(to: url)
        load(cursor: nil)
    }

    private func startWatching() {
        guard watchedURL != location else { return }
        watchedURL = location
        watch = source.watch(location) { [weak self] change in
            Task { @MainActor in self?.scheduleRefresh(after: change) }
        }
    }

    private func stopWatching() {
        watch = nil
        watchedURL = nil
    }

    /// Changes coalesce into one refresh, and a folder that never stops changing still updates.
    /// The wait scales with the last load, so a huge busy folder doesn't reload constantly.
    private func scheduleRefresh(after change: FolderChange) {
        if change == .folderReplaced { stopWatching() }
        guard refreshDelay == nil else { return }
        refreshDelay = Task {
            try? await Task.sleep(for: max(.milliseconds(150), lastLoadDuration))
            // A load still running finishes first. Cancelling it would mean that in a folder
            // being written to, a listing slower than this delay never completes at all.
            await loading?.value
            // A rename's own refresh puts the cursor on the new name. Listing halfway through
            // would look for the old one, miss it, and leave the cursor on a neighbouring file.
            if workspace?.jobs.current?.kind == .rename {
                refreshDelay = nil
            } else if !Task.isCancelled {
                load(cursor: cursorEntry?.url, followMissing: true)
            }
        }
    }

    /// Rebuilds rows from the listing. The cursor stays on its file, or at the same position if that file went.
    func rebuildRows(cursor: URL? = nil) {
        range = nil
        let keep = cursor ?? cursorEntry?.url
        let previous = cursorIndex
        // A preview's consequence shows first, so a row it would replace stays even if the filter would hide it.
        let states = rowStates
        rows = tab.rows(showHidden: workspace?.showHidden ?? false, keeping: states.isEmpty ? nil : { states[self.previewKey($0.url)] != nil })
        mergePreviewRows()
        cursorIndex = keep.flatMap(row(for:)) ?? min(previous, max(rows.count - 1, 0))
        rowsVersion += 1
        // Marks can't outlive their row, so nothing unseen is ever acted on, such as a file that was just hidden.
        if !tab.marked.isEmpty {
            tabs[tabIndex].marked.formIntersection(rows.map(\.url.path))
        }
        refreshMarks()
    }

    /// Rows match by name, because one folder can have several paths: /tmp is also /private/tmp.
    /// The ".." row goes first, or a file named like the parent folder would take its place.
    private func row(for url: URL) -> Int? {
        // Results are from many folders, so a name alone could be several rows.
        // By path, because a folder's URL can differ by a trailing slash. The cursor's row goes first,
        // as this runs for every batch of a search.
        if isResults {
            if rows.indices.contains(cursorIndex), rows[cursorIndex].url.path == url.path { return cursorIndex }
            return rows.firstIndex { $0.url.path == url.path }
        }
        if rows.first?.isParent == true, rows[0].url.path == url.path { return 0 }
        let key = FileNames.key(url)
        if rows.indices.contains(cursorIndex), !rows[cursorIndex].isParent, FileNames.key(rows[cursorIndex].url) == key { return cursorIndex }
        return rows.firstIndex { !$0.isParent && FileNames.key($0.url) == key }
    }

    /// Ghosts are placed by binary search, so a preview doesn't re-sort a huge folder,
    /// and the rows are rebuilt once, so a big preview doesn't shift them for every ghost.
    private func mergePreviewRows() {
        let start = tab.parent == nil ? 0 : 1
        if let draft { rows.insert(draft, at: start) }
        guard !ghosts.isEmpty else { return }
        var merged = Array(rows[..<start])
        merged.reserveCapacity(rows.count + ghosts.count)
        var next = start
        for ghost in ghosts.sorted(by: tab.sort.precedes) {
            var low = next
            var high = rows.count
            while low < high {
                let middle = (low + high) / 2
                if tab.sort.precedes(rows[middle], ghost) { low = middle + 1 } else { high = middle }
            }
            merged += rows[next..<low]
            merged.append(ghost)
            next = low
        }
        rows = merged + rows[next...]
    }

    // MARK: Operation previews

    public func previewState(of entry: FileEntry) -> RowPreview? {
        rowStates.isEmpty || entry.isParent ? nil : rowStates[previewKey(entry.url)]
    }

    /// What preview rows are matched by. Results come from many folders, where names repeat.
    func previewKey(_ url: URL) -> String {
        isResults ? url.path : FileNames.key(url)
    }

    func showPreview(states: [String: RowPreview], ghosts: [FileEntry], kind: OperationKind, scroll: Bool) {
        rowStates = states
        self.ghosts = ghosts
        previewKind = kind
        rebuildRows()
        guard scroll else { return }
        // A replacement matters most, so it's what the preview brings into view.
        let first = rows.firstIndex { if case .replacing = previewState(of: $0) { true } else { false } }
        if let row = first ?? rows.firstIndex(where: { previewState(of: $0) != nil }) {
            scrollTarget = row
            scrollRequest += 1
        }
    }

    func clearPreview() {
        guard previewKind != nil else { return }
        rowStates = [:]
        ghosts = []
        previewKind = nil
        rebuildRows()
    }

    /// The marked rows, or else the cursor's row.
    public var selectionEntries: [FileEntry] {
        if tab.marked.isEmpty {
            return cursorEntry.flatMap { $0.isParent ? nil : [$0] } ?? []
        }
        return rows.filter { tab.marked.contains($0.url.path) }
    }

    // MARK: New folders and renames

    /// True while showing the inside of an archive, which can be read but not changed.
    public var isInsideArchive: Bool { ArchivePath.split(location) != nil }

    /// True while showing search results, whose rows come from many folders.
    public var isResults: Bool { tab.results != nil }

    /// What a search from here starts from: the folder holding the archive, if inside one.
    var searchFolder: URL { ArchivePath.split(location)?.archive.deletingLastPathComponent() ?? location }

    /// Somewhere that really exists on disk. In results, that's where the cursor's file is.
    var realFolder: URL {
        isResults ? cursorEntry?.url.deletingLastPathComponent() ?? location : searchFolder
    }

    static let openFolderToRename = "Press Return to open the folder, then rename from there."

    public func beginNewFolder() {
        beginDraft(isFolder: true)
    }

    /// An empty file, named like a new folder is, which then opens in the editor.
    public func beginNewFile() {
        beginDraft(isFolder: false)
    }

    private func beginDraft(isFolder: Bool) {
        let url = isFolder ? FileNames.freeFolder(in: location) : FileNames.freeFile(in: location)
        beginDraft(FileEntry(url: url, fileName: url.lastPathComponent, size: isFolder ? nil : 0, modified: nil, isDirectory: isFolder),
                   kind: isFolder ? .newFolder : .newFile)
    }

    /// A link to `target` named like it, or with a number added if that name is taken here.
    func beginLink(to target: FileEntry) {
        let named = location.appending(path: target.fileName)
        let url = FileNames.exists(named) ? FileNames.free(named) : named
        var entry = FileEntry(url: url, fileName: url.lastPathComponent, size: nil, modified: nil, isDirectory: target.isDirectory, isSymlink: true)
        entry.isHidden = target.isHidden
        beginDraft(entry, kind: .link(target.url))
    }

    private func beginDraft(_ entry: FileEntry, kind: EditState.Kind) {
        guard tab.failure == nil, edit == nil, workspace?.pending == nil else { return }
        guard !isInsideArchive else { workspace?.say(OperationRefusal.readOnlyArchive.message); return }
        guard !isResults else { workspace?.say("Open a folder first."); return }
        draft = entry
        cursorBeforeDraft = cursorEntry?.url
        rebuildRows(cursor: entry.url)
        edit = EditState(kind: kind, text: entry.fileName)
    }

    public func beginRename() {
        guard let entry = cursorEntry, !entry.isParent, edit == nil, workspace?.pending == nil else { return }
        guard !isInsideArchive else { workspace?.say(OperationRefusal.readOnlyArchive.message); return }
        guard !isResults else { workspace?.say(Self.openFolderToRename); return }
        edit = EditState(kind: .rename(entry.url), text: entry.fileName)
    }

    public func cancelEdit() {
        edit = nil
        if draft != nil {
            draft = nil
            rebuildRows(cursor: cursorBeforeDraft)
        }
    }

    /// Finishes typing a name.
    public func commitEdit(_ text: String) throws(EditFailure) {
        guard let state = edit else { return }
        if let problem = FileNames.problem(with: text) { throw EditFailure(message: problem) }
        let target = location.appending(path: text)
        switch state.kind {
        case .newFolder:
            do {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            } catch {
                throw EditFailure(message: "\(text) already exists here, or this folder can't be changed.")
            }
            cancelEdit()
            loadShowing(target)
        case .newFile:
            // Exclusive, so an existing file is never emptied.
            let file = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o666)
            guard file >= 0 else {
                throw EditFailure(message: errno == EEXIST ? "\(text) already exists here." : "This folder can't be changed.")
            }
            close(file)
            cancelEdit()
            loadShowing(target)
            workspace?.desktop.edit(target)
        case .link(let source):
            // Never over an existing name, which symlink(2) refuses by itself.
            guard symlink(source.path, target.path) == 0 else {
                throw EditFailure(message: errno == EEXIST ? "\(text) already exists here." : String(cString: strerror(errno)))
            }
            cancelEdit()
            loadShowing(target)
        case .rename(let source):
            guard source.lastPathComponent != text else { return cancelEdit() }
            do throws(OperationError) {
                try FileNames.rename(source, to: target)
            } catch {
                throw EditFailure(message: error == .alreadyExists ? "\(text) already exists here." : error.message)
            }
            cancelEdit()
            loadShowing(target)
            workspace?.registerUndo(of: [FileRename(from: source, to: target)])
        }
    }

    /// Loads with the cursor on a new or renamed item, dropping a filter that would hide it.
    private func loadShowing(_ target: URL) {
        if !tab.filter.isEmpty, !FindQuery(name: tab.filter).nameMatcher()(target.lastPathComponent) {
            tabs[tabIndex].filter = ""
            workspace?.say("The filter was cleared, so \(target.lastPathComponent) shows.")
        }
        load(cursor: target)
    }

    // MARK: Cursor

    public func setCursor(_ index: Int) {
        endSearch()
        place(index)
    }

    private func place(_ index: Int) {
        range = nil
        guard !rows.isEmpty else { return }
        cursorIndex = min(max(index, 0), rows.count - 1)
    }

    public func moveCursor(by delta: Int) {
        setCursor(cursorIndex + delta)
    }

    // MARK: Navigation

    public func navigate(to url: URL, cursor: URL? = nil) {
        go(to: url, cursor: cursor, step: nil)
    }

    /// `step` says Browse Together may follow this move, rather than taking it for a jump.
    private func go(to url: URL, cursor: URL?, step: PanelStep?) {
        tabs[tabIndex].go(to: url, from: cursorEntry?.url)
        leaveFolder()
        show(cursor: cursor, step: step)
    }

    /// Marks and sizes belong to one visit, so nothing carries into another folder.
    private func leaveFolder() {
        tabs[tabIndex].marked = []
        tabs[tabIndex].filter = ""
        tabs[tabIndex].folderSizes = [:]
        stopMeasuring()
    }

    private func stopMeasuring() {
        measuring?.cancel()
        measuring = nil
        measureQueue = []
        measuringPath = nil
        isMeasuring = false
    }

    private func show(cursor: URL?, step: PanelStep? = nil) {
        endSearch()
        // A name being typed belongs to the folder it was started in.
        if edit != nil {
            cancelEdit()
            workspace?.returnFocus()
        }
        workspace?.folderChanged(in: self)
        workspace?.panelMoved(self, step: step)
        tabs[tabIndex].entries = []
        tabs[tabIndex].failure = nil
        rows = []
        cursorIndex = 0
        rowsVersion += 1
        refreshMarks()
        load(cursor: cursor)
    }

    /// Return on the cursor row. Packages open unless `asFolder` is set.
    public func openCursor(asFolder: Bool = false) {
        guard let entry = cursorEntry else { return }
        if isResults, !asFolder {
            navigate(to: entry.url.deletingLastPathComponent(), cursor: entry.url)
        } else if entry.isParent {
            goUp()
        } else if entry.opensAsFolder || (asFolder && entry.isDirectory) || (!isInsideArchive && entry.isArchive) {
            go(to: entry.url, cursor: nil, step: .into(entry.fileName))
        } else if isInsideArchive {
            workspace?.openInArchive(entry)
        } else {
            workspace?.openFile(entry.url)
        }
    }

    public func goUp() {
        guard let parent = tab.parent else { return }
        go(to: parent, cursor: location, step: .up)
    }

    /// A folder, or an archive that opens like one, here with this name, as this panel's volume matches names:
    /// exactly where case matters, and otherwise ignoring case. Inside an archive, case always matters, and
    /// an archive within it doesn't open.
    func folder(named name: String) -> FileEntry? {
        let folders = tab.entries.filter { !$0.isParent && ($0.isDirectory || !isInsideArchive && $0.isArchive) }
        if let exact = folders.first(where: { $0.fileName == name }) { return exact }
        let ignoresCase = !isInsideArchive && (try? location.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames == false
        return ignoresCase ? folders.first { $0.fileName.caseInsensitiveCompare(name) == .orderedSame } : nil
    }

    public func goBack() {
        guard let stop = tabs[tabIndex].goBack(from: cursorEntry?.url) else { return }
        leaveFolder()
        show(cursor: stop.cursor)
    }

    public func goForward() {
        guard let stop = tabs[tabIndex].goForward(from: cursorEntry?.url) else { return }
        leaveFolder()
        show(cursor: stop.cursor)
    }

    // MARK: Tabs

    public func newTab() {
        var tab = TabState(location: location)
        tab.sort = self.tab.sort.forFolders
        tab.savedCursor = cursorEntry?.url
        tabs.insert(tab, at: tabIndex + 1)
        selectTab(tabIndex + 1)
    }

    public func closeTab() {
        guard tabs.count > 1 else { return }
        removeTab(at: tabIndex, thenShow: tabIndex)
    }

    /// Takes a tab out. If it was on show, `next` is shown in its place.
    private func removeTab(at index: Int, thenShow next: Int) {
        let closed = tabs.remove(at: index).id
        if index == tabIndex {
            showTab(min(next, tabs.count - 1))
        } else if index < tabIndex {
            tabIndex -= 1
        }
        workspace?.tabClosed(closed)
    }

    /// For a tab's own close button, which needn't be the tab on show.
    public func closeTab(id: UUID) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        removeTab(at: index, thenShow: index)
    }

    public func selectTab(_ index: Int) {
        guard index != tabIndex else { return }
        tabs[tabIndex].savedCursor = cursorEntry?.url
        showTab(index)
    }

    private func showTab(_ index: Int) {
        tabIndex = index
        stopWatching()
        stopMeasuring()
        show(cursor: tab.savedCursor)
    }

    // MARK: Find results

    /// Opens beside the tab it was started from, which is where closing it comes back to.
    func openResults(_ id: UUID) {
        var results = TabState(location: searchFolder)
        results.sort = tab.sort.forResults
        results.results = FindResults(id: id)
        tabs[tabIndex].savedCursor = cursorEntry?.url
        tabs.insert(results, at: tabIndex + 1)
        showTab(tabIndex + 1)
    }

    private func resultsTab(_ id: UUID) -> Int? {
        tabs.firstIndex { $0.results?.id == id }
    }

    func resetResults(_ id: UUID, title: String, isEmpty: Bool) {
        guard let index = resultsTab(id) else { return }
        var results = FindResults(id: id)
        results.title = title
        results.isComplete = isEmpty
        tabs[index].results = results
        tabs[index].entries = []
        tabs[index].marked = []
        if index == tabIndex {
            // A load still running has the last search's files, which mustn't land on this one's.
            generation += 1
            loading?.cancel()
            isLoading = false
            rebuildRows()
        }
    }

    /// Returns false if the tab has gone, or has moved on to a folder.
    func addResults(_ batch: [FileEntry], to id: UUID) -> Bool {
        guard let index = resultsTab(id) else { return false }
        tabs[index].results?.entries += batch
        if index == tabIndex {
            tabs[index].entries += batch
            rebuildRows()
        }
        return true
    }

    func fillDuplicates(_ id: UUID, _ entries: [FileEntry], _ duplicates: Duplicates, _ outcome: FindOutcome, isComplete: Bool) {
        guard let index = resultsTab(id) else { return }
        tabs[index].results?.entries = entries
        tabs[index].results?.duplicates = duplicates
        finishResults(id, outcome, isComplete: isComplete)
    }

    func finishResults(_ id: UUID, _ outcome: FindOutcome, isComplete: Bool) {
        guard let index = resultsTab(id) else { return }
        tabs[index].results?.outcome = outcome
        tabs[index].results?.isComplete = isComplete
        if index == tabIndex { refresh() }
    }

    func closeResults(_ id: UUID) {
        guard let index = resultsTab(id) else { return }
        guard tabs.count > 1 else {
            tabs[index].leaveResults()
            if index == tabIndex { show(cursor: nil) }
            return
        }
        removeTab(at: index, thenShow: max(index - 1, 0))
    }

    /// What the footer should add about the search, if anything.
    public var findStatus: String? {
        guard let results = tab.results else { return nil }
        if workspace?.find?.id == results.id, workspace?.find?.isSearching == true { return "Searching…" }
        if results.outcome.reachedLimit { return "Stopped at \(FileFinder.limit.formatted()) results" }
        if !results.isComplete { return "Stopped" }
        let unreadable = results.outcome.unreadable > 0 ? "\(results.outcome.unreadable.formatted()) couldn't be read" : nil
        if let duplicates = results.duplicates {
            let groups = "\(duplicates.groupCount.formatted()) group\(duplicates.groupCount == 1 ? "" : "s") · \(FileSize.format(duplicates.total)) could be freed"
            return unreadable.map { "\(groups) · \($0)" } ?? groups
        }
        return results.outcome.unreadable > 0 ? "\(results.outcome.unreadable.formatted()) couldn't be read" : nil
    }

    // MARK: Moving tabs

    func reorderTab(_ id: UUID, before position: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        let selected = tab.id
        let moved = tabs.remove(at: from)
        tabs.insert(moved, at: min(max(position > from ? position - 1 : position, 0), tabs.count))
        tabIndex = tabs.firstIndex { $0.id == selected } ?? 0
    }

    /// Lets go of a tab. A panel can't be empty, so its only tab leaves a new one on the same folder.
    func giveUpTab(_ id: UUID) -> TabState? {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
        if index == tabIndex { tabs[index].savedCursor = cursorEntry?.url }
        let leaving = tabs[index]
        if tabs.count == 1 {
            var fresh = TabState(location: leaving.location)
            fresh.sort = leaving.sort.forFolders
            tabs = [fresh]
            showTab(0)
        } else {
            removeTab(at: index, thenShow: max(index - 1, 0))
        }
        return leaving
    }

    func take(_ arriving: TabState, before position: Int) {
        tabs[tabIndex].savedCursor = cursorEntry?.url
        let index = min(max(position, 0), tabs.count)
        tabs.insert(arriving, at: index)
        showTab(index)
    }

    public func nextTab(by delta: Int) {
        guard tabs.count > 1 else { return }
        selectTab((tabIndex + delta + tabs.count) % tabs.count)
    }

    // MARK: Marks

    public func isMarked(_ entry: FileEntry) -> Bool {
        Self.isMarked(entry, in: tab.marked, preview: markPreview)
    }

    private nonisolated static func isMarked(_ entry: FileEntry, in marked: Set<String>, preview: MarkPreview?) -> Bool {
        guard !entry.isParent else { return false }
        if let preview, !entry.opensAsFolder, preview.glob.matches(entry.fileName) {
            return preview.marks
        }
        return marked.contains(entry.url.path)
    }

    /// Marks the cursor's row and moves down. A folder also has its size measured.
    public func toggleMark(advancing: Bool = true) {
        guard let entry = cursorEntry else { return }
        if !entry.isParent {
            let marks = !tab.marked.contains(entry.url.path)
            setMark(entry, to: marks)
            marksChanged()
            if marks { measure([entry]) }
        }
        if advancing { moveCursor(by: 1) }
    }

    /// Shift+arrow and Shift+click: marks every row from where the range began to `index`, which takes
    /// the cursor. Pulling back unmarks only what the range marked, so earlier marks survive it.
    public func extendMarks(to index: Int) {
        endSearch()
        guard !rows.isEmpty else { return }
        let target = min(max(index, 0), rows.count - 1)
        let before = range.map { min($0.anchor, cursorIndex)...max($0.anchor, cursorIndex) }
        var current = range ?? (anchor: cursorIndex, added: [])
        let after = min(current.anchor, target)...max(current.anchor, target)
        // Only the rows that changed sides, so a held key stays quick in a huge folder.
        if let before {
            for row in before where !after.contains(row) && current.added.remove(rows[row].url.path) != nil {
                setMark(rows[row], to: false)
            }
        }
        var entered: [FileEntry] = []
        for row in after where before?.contains(row) != true {
            let entry = rows[row]
            guard !entry.isParent, !tab.marked.contains(entry.url.path) else { continue }
            setMark(entry, to: true)
            current.added.insert(entry.url.path)
            entered.append(entry)
        }
        marksChanged()
        measure(entered)
        place(target)
        range = current
    }

    /// One row at a time, so a huge folder needn't be recounted while a key is held down.
    private func setMark(_ entry: FileEntry, to isMarked: Bool) {
        if isMarked { tabs[tabIndex].marked.insert(entry.url.path) } else { tabs[tabIndex].marked.remove(entry.url.path) }
        guard markPreview == nil else { return }
        markedCount += isMarked ? 1 : -1
        markedSize += (isMarked ? 1 : -1) * (entry.size ?? 0)
    }

    private func marksChanged() {
        if markPreview == nil { marksVersion += 1 } else { refreshMarks() }
    }

    /// Space while searching continues the query if a name really has a space there. Otherwise it marks.
    public func markOrExtendSearch() {
        let extended = query + " "
        if !query.isEmpty, rows.contains(where: { matches($0, extended) }) {
            search(typing: " ")
        } else {
            endSearch()
            toggleMark()
        }
    }

    public func markAll() {
        tabs[tabIndex].marked = Set(rows.filter { !$0.isParent }.map(\.url.path))
        refreshMarks()
        measureMarkedFolders()
    }

    public func clearMarks() {
        tabs[tabIndex].marked = []
        refreshMarks()
    }

    func unmark(_ entries: [FileEntry]) {
        tabs[tabIndex].marked.subtract(entries.map(\.url.path))
        refreshMarks()
    }

    /// Marks every copy but one in each duplicate group, so trashing the marks leaves one of each.
    /// The oldest stays, or with `keepNewest`, the newest. Only rows on show count.
    public func markExtraCopies(keepNewest: Bool = false) {
        guard let duplicates = tab.results?.duplicates else { return }
        tabs[tabIndex].marked = Set(duplicates.extraCopies(in: rows, keepNewest: keepNewest))
        refreshMarks()
    }

    /// For a duplicates tab's row: whether it starts a group, what to note beside its name, and what to say.
    public func duplicateNote(at row: Int) -> (startsGroup: Bool, note: String?, spoken: String)? {
        guard let duplicates = tab.results?.duplicates, rows.indices.contains(row), let group = duplicates.group[rows[row].url.path] else { return nil }
        let startsGroup = row == 0 || duplicates.group[rows[row - 1].url.path] != group
        var notes: [String] = []
        if startsGroup { notes.append("frees \(FileSize.format(duplicates.frees[group] ?? 0))") }
        if duplicates.clones.contains(rows[row].url.path) { notes.append("clone, frees nothing") }
        let note = notes.isEmpty ? nil : notes.joined(separator: " · ")
        return (startsGroup, note, "group \(group + 1)" + (note.map { ", \($0)" } ?? ""))
    }

    /// Flips files only, so folders aren't swept up in a bulk action.
    public func invertMarks() {
        for entry in rows where !entry.isParent && !entry.opensAsFolder {
            if tabs[tabIndex].marked.remove(entry.url.path) == nil {
                tabs[tabIndex].marked.insert(entry.url.path)
            }
        }
        refreshMarks()
    }

    /// Shows what a pattern would mark without marking anything yet.
    public func preview(_ glob: Glob?, marks: Bool) {
        markPreview = glob.map { MarkPreview(glob: $0, marks: marks) }
        refreshMarks()
    }

    /// Waits for a preview's total. Used by tests.
    public func marksCounted() async {
        await markCounting?.value
    }

    public func commitPreview() {
        var marked = tab.marked
        for entry in rows {
            if isMarked(entry) { marked.insert(entry.url.path) } else { marked.remove(entry.url.path) }
        }
        tabs[tabIndex].marked = marked
        markPreview = nil
        refreshMarks()
        measureMarkedFolders()
    }

    /// Dots update at once. A preview's total is counted off the main actor, since it runs on every keystroke.
    private func refreshMarks() {
        range = nil
        marksVersion += 1
        markCounting?.cancel()
        guard let preview = markPreview else {
            if tab.marked.isEmpty {
                (markedCount, markedSize) = (0, 0)
            } else {
                (markedCount, markedSize) = Self.total(rows, tab.marked, nil)
            }
            return
        }
        let (rows, marked) = (rows, tab.marked)
        markCounting = Task {
            let total = await Task.detached(priority: .userInitiated) { Self.total(rows, marked, preview) }.value
            if !Task.isCancelled { (markedCount, markedSize) = total }
        }
    }

    private nonisolated static func total(_ rows: [FileEntry], _ marked: Set<String>, _ preview: MarkPreview?) -> (Int, Int64) {
        rows.reduce(into: (0, Int64(0))) { total, entry in
            guard isMarked(entry, in: marked, preview: preview) else { return }
            total.0 += 1
            total.1 += entry.size ?? 0
        }
    }

    private func measureMarkedFolders() {
        guard !tab.marked.isEmpty else { return }
        measure(rows.filter { tab.marked.contains($0.url.path) })
    }

    /// Folders are measured one at a time, however many are marked, and sizes land in batches.
    private func measure(_ entries: [FileEntry]) {
        let waiting = Set(measureQueue.map(\.url.path) + [measuringPath].compactMap(\.self))
        measureQueue += entries.filter {
            $0.isDirectory && !$0.isSymlink && $0.size == nil && !waiting.contains($0.url.path)
        }
        guard measuring == nil, !measureQueue.isEmpty else { return }
        isMeasuring = true
        measuring = Task { [source] in
            var found: [String: Int64] = [:]
            var flushed = ContinuousClock.now
            while !measureQueue.isEmpty {
                let entry = measureQueue.removeFirst()
                measuringPath = entry.url.path
                let size = await source.folderSize(entry.url)
                guard !Task.isCancelled else { return }
                found[entry.url.path] = size
                guard measureQueue.isEmpty || .now - flushed > .milliseconds(250) else { continue }
                tabs[tabIndex].folderSizes.merge(found) { $1 }
                found = [:]
                flushed = .now
                // shortcut: a size sort isn't redone when a size arrives. Sort again to include it.
                tabs[tabIndex].entries = withKnownSizes(tab.entries)
                rebuildRows()
            }
            measuring = nil
            measuringPath = nil
            isMeasuring = false
        }
    }

    /// Every tab sorted by `key` goes back to sorting by name, once its column has been hidden.
    func forgetSort(_ key: FileSort.Key) {
        let wasSorted = tab.sort.key == key
        for index in tabs.indices where tabs[index].sort.key == key { tabs[index].sort = FileSort() }
        if wasSorted { refresh() }
    }

    // MARK: Quick search

    public func search(typing text: String) {
        query += text
        findQuery()
    }

    /// Returns false when there was nothing to erase.
    public func eraseSearch() -> Bool {
        guard !query.isEmpty else { return false }
        query.removeLast()
        if query.isEmpty { endSearch() } else { findQuery() }
        return true
    }

    public func endSearch() {
        query = ""
        queryFailed = false
    }

    private func matches(_ entry: FileEntry, _ text: String) -> Bool {
        !entry.isParent && entry.fileName.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    private func findQuery() {
        let match = rows.firstIndex { matches($0, query) }
        queryFailed = match == nil
        if let match { place(match) }
    }

    // MARK: Sorting

    public func sort(by key: FileSort.Key) {
        // Sorting by a column that's hidden shows it, so the order on screen can be seen to be right.
        if let column = ExtraColumn(key), workspace?.columns.contains(column) == false {
            workspace?.toggleColumn(column)
        }
        tabs[tabIndex].sort = tab.sort.toggled(isResults && key == .ext ? .folder : key)
        // The values it sorts by may not be in the listing yet.
        if let column = ExtraColumn(key), !loadedDetails.isSuperset(of: column.details) { return load(cursor: cursorEntry?.url) }
        // A load in flight has the old order, so restart it with the new one.
        guard !isLoading else { return load(cursor: cursorEntry?.url) }
        generation += 1
        let current = generation
        let (entries, sort, cursor) = (tab.entries, tab.sort, cursorEntry?.url)
        isLoading = true
        loading = Task {
            let duplicates = tab.results?.duplicates
            let sorted = await Task.detached(priority: .userInitiated) { duplicates?.sorted(entries, by: sort) ?? sort.sorted(entries) }.value
            guard current == generation else { return }
            isLoading = false
            tabs[tabIndex].entries = sorted
            rebuildRows(cursor: cursor)
        }
    }
}

/// A move Browse Together follows: into a folder of this name, or up to the enclosing one.
enum PanelStep {
    case into(String)
    case up
}
