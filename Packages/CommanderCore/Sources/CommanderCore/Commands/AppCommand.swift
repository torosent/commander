import Foundation

/// One entry in the command palette.
public struct AppCommand: Identifiable {
    public let title: String
    public let keys: String
    public let symbol: String
    public let isEnabled: Bool
    public let run: @MainActor () -> Void

    public let id: String

    /// `id` is needed only where a title can repeat, as two drives can share a name.
    init(_ title: String, _ keys: String, _ symbol: String, enabled: Bool = true, id: String? = nil, run: @escaping @MainActor () -> Void) {
        self.id = id ?? title
        self.title = title
        self.keys = keys
        self.symbol = symbol
        isEnabled = enabled
        self.run = run
    }
}

public struct MountFailure: Error, Sendable {
    public let message: String
    public init(message: String) { self.message = message }
}

/// What only the app itself can do. The core asks, and stays free of UI imports.
@MainActor
public struct Desktop {
    public var edit: (URL) -> Void = { _ in }
    public var openTerminal: (URL) -> Void = { _ in }
    public var copyText: (String) -> Void = { _ in }
    public var copyFiles: ([URL]) -> Void = { _ in }
    public var pastedFiles: () -> [URL] = { [] }
    public var quickLook: () -> Void = {}
    public var showActions: () -> Void = {}
    public var share: ([URL]) -> Void = { _ in }
    /// Each returns what went wrong, if anything.
    public var eject: (URL) async -> String? = { _ in "Ejecting isn't available." }
    public var mount: (URL) async -> Result<URL, MountFailure> = { _ in .failure(MountFailure(message: "Connecting isn't available.")) }
    public var undo: () -> Void = {}
    public var openFullDiskAccess: () -> Void = {}

    public nonisolated init() {}
}

extension Workspace {
    /// Commands whose title or keys hold every typed word, with title matches at the start listed first.
    public func commands(matching query: String) -> [AppCommand] {
        let all = commands
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return all }
        let hits = all.filter { command in
            let text = "\(command.title) \(command.keys)".lowercased()
            return words.allSatisfy(text.contains)
        }
        let first = query.lowercased()
        return hits.filter { $0.title.lowercased().hasPrefix(first) } + hits.filter { !$0.title.lowercased().hasPrefix(first) }
    }

    /// Everything the app can do. A feature that lands in a later milestone adds its command here.
    public var commands: [AppCommand] {
        let panel = active
        // The palette itself counts as typing, but it closes before a command runs.
        let idle = isPaletteOpen || !isTyping
        let chosen = panel.selectionCount > 0 && idle
        var list = [
            AppCommand("View Beside", "F3 or ⌘Y", "eye") { [self] in toggleViewer() },
            AppCommand("Toggle Preview and Source", "P or ⌘J", "doc.richtext", enabled: viewer?.canTogglePreview == true) { [self] in viewer?.togglePreview() },
            AppCommand("Toggle Hex View", "H or ⌘⇧H", "number", enabled: viewer?.canToggleHex == true) { [self] in viewer?.toggleHex() },
            AppCommand("Find in Viewer", "/ or ⌥⌘F", "text.magnifyingglass", enabled: viewer?.canFind == true) { [self] in viewer?.openSearch() },
            AppCommand("Find Next in Viewer", "N or ⌘G", "chevron.down", enabled: viewer?.canFindNext == true) { [self] in viewer?.findNext() },
            AppCommand("Find Previous in Viewer", "⇧N", "chevron.up", enabled: viewer?.canFindNext == true) { [self] in viewer?.findNext(backward: true) },
            AppCommand("Quick Look", "⇧F3 or ⌘⇧Y", "eye.circle") { [self] in desktop.quickLook() },
            AppCommand("Edit", "F4 or ⌘E", "pencil") { [self] in edit() },
            AppCommand("Copy to Other Panel", "F5 or ⌘⇧C", "doc.on.doc", enabled: chosen) { [self] in begin(.copy) },
            AppCommand("Move to Other Panel", "F6 or ⌘⇧M", "arrow.right", enabled: chosen) { [self] in begin(.move) },
            AppCommand("New Folder", "F7 or ⌘⇧N", "plus", enabled: idle) { panel.beginNewFolder() },
            AppCommand("New File", "⇧F4 or ⌥⌘N", "doc.badge.plus", enabled: idle) { panel.beginNewFile() },
            AppCommand("Move to Trash", "F8 or ⌘⌫", "trash", enabled: chosen) { [self] in begin(.trash) },
            AppCommand("Delete Permanently", "⇧F8 or ⌥⌘⌫", "trash.slash", enabled: chosen) { [self] in begin(.delete) },
            AppCommand("Rename", "⇧F6 or ⌥⌘R", "character.cursor.ibeam", enabled: idle) { panel.beginRename() },
            AppCommand("Multi-Rename", "⌘⇧R", "text.cursor", enabled: chosen) { [self] in beginRename() },
            AppCommand("Undo", "⌘Z", "arrow.uturn.backward") { [self] in desktop.undo() },
            AppCommand("Show Actions", "⇧F10 or ⌥⌘M", "ellipsis.circle") { [self] in desktop.showActions() },
            AppCommand("Copy Files", "⌘C", "doc.on.clipboard", enabled: chosen) { [self] in
                copyFiles(panel.selectionEntries, in: panel)
            },
            AppCommand("Paste Files", "⌘V", "doc.on.clipboard.fill", enabled: idle) { [self] in paste(desktop.pastedFiles(), move: false) },
            AppCommand("Compress to Other Panel", "⌘⇧P", "archivebox", enabled: chosen) { [self] in beginCompress() },
            AppCommand("Extract to Other Panel", "⌘⇧U", "archivebox.fill", enabled: chosen) { [self] in beginExtract() },
            AppCommand("Enter Archive Password", "⌥⌘P", "key", enabled: idle) { [self] in beginPassword() },
            AppCommand("Compare and Sync", "⌘⇧D", "rectangle.split.2x1") { [self] in beginCompare() },
            AppCommand("Free Up Space", "⌘⇧K", "chart.pie", enabled: idle) { [self] in beginCleanup() },
            AppCommand("Find Files", "⌘F", "magnifyingglass", enabled: idle) { [self] in beginFind() },
            AppCommand("Show All Files Below", "⌘B", "list.bullet.indent", enabled: idle) { [self] in showAllFiles() },
            AppCommand("Find Duplicates", "⌥⌘D", "square.on.square", enabled: idle) { [self] in findDuplicates() },
            AppCommand("Find Duplicates on This Volume", "", "square.on.square", enabled: idle) { [self] in findDuplicates(onVolume: true) },
            AppCommand("Stop Search", "Esc", "stop", enabled: find?.isSearching == true) { [self] in find?.stop() },
            AppCommand("Move Here", "⌥⌘V", "arrow.down.doc", enabled: idle) { [self] in paste(desktop.pastedFiles(), move: true) },
            AppCommand("Copy Path", "⌥⌘C", "link") { [self] in copyPath() },
            AppCommand("Checksum (SHA-256)", "", "number.square", enabled: chosen) { [self] in checksum() },
            AppCommand("Verify Checksums", "⌥⌘S", "checkmark.seal", enabled: idle && panel.cursorEntry?.isDirectory == false) { [self] in verifyChecksums() },
            AppCommand("New Link in Other Panel", "⌥⌘L", "link.badge.plus", enabled: idle) { [self] in beginNewLink() },
            AppCommand("Filter Panel", "⌘⇧F", "line.3.horizontal.decrease", enabled: idle) { [self] in beginFilter() },
            AppCommand("Clear Filter", "Esc", "line.3.horizontal.decrease.circle", enabled: !panel.tab.filter.isEmpty) { panel.setFilter("") },
            AppCommand("Bookmarks", "⌘D", "bookmark", enabled: idle) { [self] in beginBookmarks() },
            AppCommand("Bookmark This Folder", "", "bookmark.fill", enabled: !panel.isInsideArchive && !panel.isResults) { [self] in addBookmark() },
            AppCommand("Get Info", "⌘I", "info.circle", enabled: idle) { [self] in beginInfo() },
            AppCommand("Set Dates…", "", "calendar", enabled: chosen) { [self] in beginSetDates() },
            AppCommand("Share…", "", "square.and.arrow.up", enabled: chosen) { [self] in share() },
            AppCommand("Download Now", "", "icloud.and.arrow.down", enabled: chosen) { [self] in download() },
            AppCommand("Remove Download", "", "icloud.slash", enabled: chosen) { [self] in download(evict: true) },
            AppCommand("Open Terminal Here", "⌘⇧T", "terminal") { [self] in openTerminal() },
            AppCommand("Go to Command Line", "⌘L", "chevron.right") { [self] in focusCommandLine() },
            AppCommand("Commands", "⌘⇧L", "apple.terminal", enabled: idle) { [self] in beginUserCommands() },
            AppCommand(isBrowsingTogether ? "Stop Browsing Together" : "Browse Together", "⌥⌘B", "link", enabled: idle, id: "browse together") { [self] in
                toggleBrowseTogether()
            },
            AppCommand("Stop Job", "", "stop", enabled: jobs.current != nil) { [self] in jobs.stopCurrent() },
            AppCommand(jobs.current?.isPaused == true ? "Resume Job" : "Pause Job", "", jobs.current?.isPaused == true ? "play" : "pause",
                       enabled: jobs.current?.isPaused == true || jobs.current?.canPause == true, id: "pause job") { [self] in togglePause() },
            AppCommand("Job Queue", "", "list.number", enabled: idle && (jobs.current != nil || !jobs.waiting.isEmpty)) { [self] in beginQueue() },
            AppCommand("Stop Command", "", "stop", enabled: runningCommand != nil) { [self] in stopCommand() },
            AppCommand("Mark or Unmark", "Space", "checkmark.circle") { panel.toggleMark() },
            AppCommand("Mark All", "⌘A", "checkmark.circle.fill") { panel.markAll() },
            AppCommand("Invert Marks", "*", "circle.lefthalf.filled") { panel.invertMarks() },
            AppCommand("Clear Marks", "Esc", "circle") { panel.clearMarks() },
            AppCommand("Mark by Pattern", "+", "plus.circle") { [self] in beginPattern(marks: true) },
            AppCommand("Unmark by Pattern", "-", "minus.circle") { [self] in beginPattern(marks: false) },
            AppCommand("Mark Extra Copies", "", "checkmark.circle.badge.questionmark", enabled: panel.tab.results?.duplicates != nil) { panel.markExtraCopies() },
            AppCommand("Mark Extra Copies, Keeping Newest", "", "checkmark.circle.badge.questionmark", enabled: panel.tab.results?.duplicates != nil) {
                panel.markExtraCopies(keepNewest: true)
            },
            AppCommand("Back", "⌘[", "chevron.left", enabled: panel.canGoBack) { panel.goBack() },
            AppCommand("Forward", "⌘]", "chevron.right", enabled: panel.canGoForward) { panel.goForward() },
            AppCommand("Enclosing Folder", "⌘↑", "arrow.up") { panel.goUp() },
            AppCommand("Open as Folder", "⌘↓", "arrow.down") { panel.openCursor(asFolder: true) },
            AppCommand("Go to Path", "⌘⇧G", "folder") { [self] in beginGoTo() },
            AppCommand("Connect to Server", "⌥⌘K", "network") { [self] in beginConnect() },
            AppCommand("Eject", "⌥⌘E", "eject", enabled: canEject) { [self] in eject() },
            AppCommand("Switch Panel", "Tab", "arrow.left.arrow.right") { [self] in switchPanel() },
            AppCommand("New Tab", "⌘T", "plus.square") { panel.newTab() },
            AppCommand("Close Tab", "⌘W", "xmark.square", enabled: panel.tabs.count > 1) { panel.closeTab() },
            AppCommand("Move Tab to Other Panel", "⌥⌘T", "arrow.left.arrow.right.square", enabled: canMoveTabs) { [self] in moveTabToOtherPanel() },
            AppCommand("Move Tab Left", "⌥⌘[", "arrow.left.to.line", enabled: canMoveTabs) { [self] in shiftTab(by: -1) },
            AppCommand("Move Tab Right", "⌥⌘]", "arrow.right.to.line", enabled: canMoveTabs) { [self] in shiftTab(by: 1) },
            AppCommand("Next Tab", "⌘⇧]", "chevron.right.square") { panel.nextTab(by: 1) },
            AppCommand("Previous Tab", "⌘⇧[", "chevron.left.square") { panel.nextTab(by: -1) },
            AppCommand("Sort by Name", "⌃⌘1", "arrow.up.arrow.down") { panel.sort(by: .name) },
            AppCommand("Sort by Extension", "⌃⌘2", "arrow.up.arrow.down") { panel.sort(by: .ext) },
            AppCommand("Sort by Size", "⌃⌘3", "arrow.up.arrow.down") { panel.sort(by: .size) },
            AppCommand("Sort by Modified", "⌃⌘4", "arrow.up.arrow.down") { panel.sort(by: .modified) },
            AppCommand("Sort by Created", "⌃⌘5", "arrow.up.arrow.down") { panel.sort(by: .created) },
            AppCommand("Sort by Kind", "⌃⌘6", "arrow.up.arrow.down") { panel.sort(by: .kind) },
            AppCommand("Sort by Permissions", "⌃⌘7", "arrow.up.arrow.down") { panel.sort(by: .permissions) },
            AppCommand(showHidden ? "Hide Hidden Files" : "Show Hidden Files", "⌘⇧.", "eye.slash") { [self] in toggleHidden() },
            AppCommand("Refresh", "⌘R", "arrow.clockwise") { panel.refresh() },
            AppCommand("Open Full Disk Access Settings", "", "lock.open") { [self] in desktop.openFullDiskAccess() },
        ]
        for column in ExtraColumn.allCases {
            let verb = columns.contains(column) ? "Hide" : "Show"
            list.append(AppCommand("\(verb) \(column.title) Column", "", "rectangle.split.3x1", id: "column " + column.rawValue) { [self] in toggleColumn(column) })
        }
        for place in Places.favorites() + volumes {
            list.append(AppCommand("Go to \(place.title)", "", "folder", id: place.url.path) { panel.navigate(to: place.url) })
        }
        for (index, url) in bookmarks.enumerated() {
            list.append(AppCommand("Go to \(bookmarkTitle(index))", "", "bookmark", id: "bookmark " + url.path) { [self] in goToBookmark(index) })
        }
        for (index, command) in userCommands.enumerated() {
            list.append(AppCommand(command.title, "", "apple.terminal", enabled: idle && runningCommand == nil, id: "user command \(index)") { [self] in
                runUserCommand(index)
            })
        }
        for place in volumes where place.url.path != "/" {
            list.append(AppCommand("Eject \(place.title)", "", "eject", id: "eject " + place.url.path) { [self] in eject(place.url) })
        }
        return list
    }
}
