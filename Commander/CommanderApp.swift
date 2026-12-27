import AppKit
import CommanderCore
import SwiftUI

/// Quitting mid-job has to be a choice, and a stopped job needs a moment to clear its temp files.
final class AppDelegate: NSObject, NSApplicationDelegate {
    var workspace: Workspace?

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { ArchivePeek.shared.clear() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let workspace, workspace.jobs.current != nil || workspace.runningCommand != nil else { return .terminateNow }
        let alert = NSAlert()
        let isPaused = workspace.jobs.current?.isPaused == true
        alert.messageText = isPaused ? "A job is paused" : "Something is still running"
        alert.informativeText = "Quitting stops it and cancels any jobs waiting. Items already finished stay where they are."
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Stop and Quit")
        // The app stays stuck on this question, so it must stay in view after switching away.
        alert.window.hidesOnDeactivate = false
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        workspace.jobs.stopAll()
        workspace.stopCommand()
        Task {
            await workspace.jobs.finished()
            await workspace.commandDone()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct CommanderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var workspace: Workspace = {
        let workspace = Workspace(
            session: Preferences.savedSession,
            fallback: FileManager.default.homeDirectoryForCurrentUser,
            showHidden: UserDefaults.standard.bool(forKey: Preferences.showHiddenKey)
        )
        workspace.openFile = { NSWorkspace.shared.open($0) }
        workspace.desktop = .app
        workspace.loadBookmarks(Preferences.bookmarks)
        workspace.saveBookmarks = Preferences.save(bookmarks:)
        workspace.loadColumns(Preferences.columns)
        workspace.saveColumns = Preferences.save(columns:)
        workspace.loadUserCommands(Preferences.userCommands)
        workspace.saveUserCommands = Preferences.save(userCommands:)
        workspace.jobs.verifiesCopies = { UserDefaults.standard.bool(forKey: Preferences.verifyCopiesKey) }
        workspace.start()
        return workspace
    }()

    var body: some Scene {
        Window("Commander", id: "main") {
            ContentView(workspace: workspace)
                .frame(minWidth: 1000, minHeight: 600)
                .onAppear { appDelegate.workspace = workspace }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands { BrowseCommands(workspace: workspace) }

        Settings { SettingsView(workspace: workspace) }
    }
}

/// Keys that work wherever focus is. Keys that only mean something in a list live in `FileTable`.
private struct BrowseCommands: Commands {
    let workspace: Workspace

    private var panel: Panel { workspace.active }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Tab") { panel.newTab() }.keyboardShortcut("t")
            Button("New Folder") { panel.beginNewFolder() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(workspace.isTyping)
            Button("New File") { panel.beginNewFile() }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(workspace.isTyping)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Close Tab") { panel.closeTab() }
                .keyboardShortcut("w")
                .disabled(panel.tabs.count < 2)
            Divider()
            operationButton("Copy to Other Panel", .copy).keyboardShortcut("c", modifiers: [.command, .shift])
            operationButton("Move to Other Panel", .move).keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Edit") { workspace.edit() }
                .keyboardShortcut("e")
                .disabled(workspace.isTyping)
            Button("Rename") { panel.beginRename() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(workspace.isTyping)
            Button("Multi-Rename…", action: workspace.beginRename)
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(workspace.isTyping)
            Button("Compress…", action: workspace.beginCompress)
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(workspace.isTyping)
            Button("Extract", action: workspace.beginExtract)
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(workspace.isTyping)
            Button("Enter Archive Password…", action: workspace.beginPassword)
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(workspace.isTyping)
            Button("Compare and Sync…", action: workspace.beginCompare)
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(workspace.isTyping)
            Button("Free Up Space…", action: workspace.beginCleanup)
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(workspace.isTyping)
            Button("Find Files…", action: workspace.beginFind)
                .keyboardShortcut("f")
                .disabled(workspace.isTyping)
            Button("Show All Files Below", action: workspace.showAllFiles)
                .keyboardShortcut("b")
                .disabled(workspace.isTyping)
            Button("Find Duplicates…") { workspace.findDuplicates() }
                .keyboardShortcut("d", modifiers: [.command, .option])
                .disabled(workspace.isTyping)
            Button("Find Duplicates on This Volume…") { workspace.findDuplicates(onVolume: true) }
                .disabled(workspace.isTyping)
            Button("Show Actions") { NSApp.sendAction(#selector(KeyTable.showActions(_:)), to: nil, from: nil) }
                .keyboardShortcut("m", modifiers: [.command, .option])
            Button("New Link in Other Panel") { workspace.beginNewLink() }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(workspace.isTyping)
            Button("Verify Checksums") { workspace.verifyChecksums() }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(workspace.isTyping)
            Button("Get Info") { workspace.beginInfo() }
                .keyboardShortcut("i")
                .disabled(workspace.isTyping)
            Button("Set Dates…", action: workspace.beginSetDates).disabled(workspace.isTyping)
            Button("Share…") { workspace.share() }.disabled(workspace.isTyping)
            Button("Download Now") { workspace.download() }.disabled(workspace.isTyping)
            Button("Remove Download") { workspace.download(evict: true) }.disabled(workspace.isTyping)
            Button("Copy Path") { workspace.copyPath() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(workspace.isTyping)
            Button("Open Terminal Here") { workspace.openTerminal() }.keyboardShortcut("t", modifiers: [.command, .shift])
            Divider()
            // ⌘⌫ means delete to line start in a text field, so these step aside while typing.
            operationButton("Move to Trash", .trash).keyboardShortcut(.delete)
            operationButton("Delete Permanently…", .delete).keyboardShortcut(.delete, modifiers: [.command, .option])
            Divider()
            Button(workspace.jobs.current?.isPaused == true ? "Resume Job" : "Pause Job", action: workspace.togglePause)
                .disabled(workspace.jobs.current?.isPaused != true && workspace.jobs.current?.canPause != true)
            Button("Job Queue…", action: workspace.beginQueue)
                .disabled(workspace.isTyping || (workspace.jobs.current == nil && workspace.jobs.waiting.isEmpty))
            Button("Stop Job", action: workspace.jobs.stopCurrent).disabled(workspace.jobs.current == nil)
            Button("Stop Command", action: workspace.stopCommand).disabled(workspace.runningCommand == nil)
            Button("Stop Search") { workspace.find?.stop() }.disabled(workspace.find?.isSearching != true)
        }
        CommandGroup(after: .pasteboard) {
            Button("Move Here") { workspace.paste(Pasteboard.fileURLs(), move: true) }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(workspace.isTyping)
        }
        CommandGroup(after: .toolbar) {
            Button("Command Palette") { workspace.isPaletteOpen ? workspace.closePalette() : workspace.openPalette() }
                .keyboardShortcut("k")
            Button("Go to Command Line", action: workspace.focusCommandLine).keyboardShortcut("l")
            Divider()
            Button(workspace.viewer == nil ? "View Beside" : "Close Viewer", action: workspace.toggleViewer)
                .keyboardShortcut("y")
                .disabled(workspace.isTyping)
            Button("Toggle Preview and Source") { workspace.viewer?.togglePreview() }
                .keyboardShortcut("j")
                .disabled(workspace.viewer?.canTogglePreview != true)
            Button("Toggle Hex View") { workspace.viewer?.toggleHex() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(workspace.viewer?.canToggleHex != true)
            Button("Find in Viewer") { workspace.viewer?.openSearch() }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(workspace.viewer?.canFind != true)
            Button("Find Next in Viewer") { workspace.viewer?.findNext() }
                .keyboardShortcut("g")
                .disabled(workspace.viewer?.canFindNext != true)
            Button("Quick Look", action: QuickLook.toggle).keyboardShortcut("y", modifiers: [.command, .shift])
            Button(workspace.showHidden ? "Hide Hidden Files" : "Show Hidden Files") { workspace.toggleHidden() }
                .keyboardShortcut(".", modifiers: [.command, .shift])
            Button("Refresh") { panel.refresh() }.keyboardShortcut("r")
            Button("Filter…", action: workspace.beginFilter)
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(workspace.isTyping)
            Button("Clear Filter") { panel.setFilter("") }.disabled(panel.tab.filter.isEmpty)
            Divider()
            sortButton("Sort by Name", .name, "1")
            sortButton("Sort by Extension", .ext, "2")
            sortButton("Sort by Size", .size, "3")
            sortButton("Sort by Modified", .modified, "4")
            sortButton("Sort by Created", .created, "5")
            sortButton("Sort by Kind", .kind, "6")
            sortButton("Sort by Permissions", .permissions, "7")
            Divider()
            ForEach(ExtraColumn.allCases, id: \.self) { column in
                Toggle("\(column.title) Column", isOn: Binding(get: { workspace.columns.contains(column) }, set: { _ in workspace.toggleColumn(column) }))
            }
            Divider()
            Button("Next Tab") { panel.nextTab(by: 1) }.keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Tab") { panel.nextTab(by: -1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            Button("Move Tab to Other Panel", action: workspace.moveTabToOtherPanel)
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(!workspace.canMoveTabs)
            Button("Move Tab Left") { workspace.shiftTab(by: -1) }
                .keyboardShortcut("[", modifiers: [.command, .option])
                .disabled(!workspace.canMoveTabs)
            Button("Move Tab Right") { workspace.shiftTab(by: 1) }
                .keyboardShortcut("]", modifiers: [.command, .option])
                .disabled(!workspace.canMoveTabs)
        }
        CommandMenu("Mark") {
            // On the cleanup screen, marking is choosing, so these act on its rows instead of the hidden panel.
            Button("Mark or Unmark") { if let cleanup = workspace.cleanupSession { cleanup.toggle() } else { panel.toggleMark() } }
            Button("Mark All") { if let cleanup = workspace.cleanupSession { cleanup.chooseAll() } else { panel.markAll() } }
            Button("Invert Marks") { if let cleanup = workspace.cleanupSession { cleanup.invertChoice() } else { panel.invertMarks() } }
            Button("Clear Marks") { if let cleanup = workspace.cleanupSession { cleanup.chooseNone() } else { panel.clearMarks() } }
            Button("Mark Extra Copies") { panel.markExtraCopies() }.disabled(panel.tab.results?.duplicates == nil)
            Button("Mark Extra Copies, Keeping Newest") { panel.markExtraCopies(keepNewest: true) }.disabled(panel.tab.results?.duplicates == nil)
            Divider()
            Button("Mark by Pattern…") { workspace.beginPattern(marks: true) }
            Button("Unmark by Pattern…") { workspace.beginPattern(marks: false) }
        }
        CommandMenu("Commands") {
            Button("Commands…", action: workspace.beginUserCommands)
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(workspace.isTyping)
            if !workspace.userCommands.isEmpty {
                Divider()
                ForEach(Array(workspace.userCommands.enumerated()), id: \.element.id) { index, command in
                    Button(command.title) { workspace.runUserCommand(index) }
                        .disabled(workspace.isTyping || workspace.runningCommand != nil)
                }
            }
            Divider()
            SettingsLink { Text("Edit Commands…") }
        }
        CommandMenu("Go") {
            Button("Back") { panel.goBack() }.keyboardShortcut("[").disabled(!panel.canGoBack)
            Button("Forward") { panel.goForward() }.keyboardShortcut("]").disabled(!panel.canGoForward)
            Button("Enclosing Folder") { panel.goUp() }.keyboardShortcut(.upArrow)
            Button("Open as Folder") { panel.openCursor(asFolder: true) }.keyboardShortcut(.downArrow)
            Button("Go to Path…") { workspace.beginGoTo() }.keyboardShortcut("g", modifiers: [.command, .shift])
            Button("Bookmarks…", action: workspace.beginBookmarks)
                .keyboardShortcut("d")
                .disabled(workspace.isTyping)
            Button("Bookmark This Folder", action: workspace.addBookmark)
                .disabled(workspace.isTyping || panel.isInsideArchive || panel.isResults)
            if !workspace.bookmarks.isEmpty {
                ForEach(Array(workspace.bookmarks.indices), id: \.self) { index in
                    Button(workspace.bookmarkTitle(index)) { workspace.goToBookmark(index) }
                }
            }
            Divider()
            Toggle("Browse Together", isOn: Binding(get: { workspace.isBrowsingTogether }, set: { _ in workspace.toggleBrowseTogether() }))
                .keyboardShortcut("b", modifiers: [.command, .option])
                .disabled(workspace.isTyping)
            Divider()
            Button("Connect to Server…") { workspace.beginConnect() }.keyboardShortcut("k", modifiers: [.command, .option])
            Button("Eject") { workspace.eject() }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(!workspace.canEject)
            Divider()
            ForEach(Places.favorites()) { place($0) }
            if !workspace.volumes.isEmpty {
                Divider()
                ForEach(workspace.volumes) { place($0) }
            }
            Divider()
            Button("Open Full Disk Access Settings", action: FullDiskAccess.open)
        }
    }

    private func operationButton(_ title: String, _ kind: OperationKind) -> some View {
        Button(title) { workspace.begin(kind) }.disabled(workspace.isTyping)
    }

    private func sortButton(_ title: String, _ key: FileSort.Key, _ shortcut: KeyEquivalent) -> some View {
        Button(title) { panel.sort(by: key) }.keyboardShortcut(shortcut, modifiers: [.command, .control])
    }

    private func place(_ place: Place) -> some View {
        Button(place.title) { panel.navigate(to: place.url) }
    }
}
