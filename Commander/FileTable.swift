import AppKit
import CommanderCore
import Quartz
import SwiftUI

/// The file list. `NSTableView` only builds the rows on screen, so folder size barely affects it.
struct FileTable: NSViewRepresentable {
    static let rowHeight: CGFloat = 20
    /// The folder column in a results tab, which takes the place of the 96pt extension column.
    static let folderWidth: CGFloat = 230

    let workspace: Workspace
    let index: Int
    let rows: [FileEntry]
    let version: Int
    let marksVersion: Int
    let cursor: Int
    let isActive: Bool
    let focusTick: Int
    let scrollRequest: Int
    let edit: EditState?
    let columns: [ExtraColumn]

    /// An extra column's width, which the header matches. The last column also gets an 8pt trailing inset.
    static func width(_ column: ExtraColumn) -> CGFloat {
        Column(column).width
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = KeyTable()
        table.headerView = nil
        table.style = .plain
        table.rowHeight = Self.rowHeight
        table.rowSizeStyle = .custom
        table.intercellSpacing = .zero
        table.backgroundColor = Palette.deck
        table.gridStyleMask = []
        table.focusRingType = .none
        table.selectionHighlightStyle = .none
        table.allowsTypeSelect = false
        // Keeps Edit > Select All enabled, which arrives here as `selectAll` and marks every row.
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.setColumns(columns, isResults: false)
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: false)

        let scroll = NSScrollView()
        scroll.contentView = RowSnappingClipView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.verticalLineScroll = Self.rowHeight
        context.coordinator.table = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
        fileprivate weak var table: KeyTable?
        private var rows: [FileEntry] = []
        private var version = -1
        private var marksVersion = -1
        private var cursor = 0
        private var isActive = false
        private var focusTick = -1
        private var hasActiveFocus = false
        private var location: URL?
        private var onSelect: (Int) -> Void = { _ in }
        private var isMarked: (FileEntry) -> Bool = { _ in false }
        private var view: FileTable?
        private var scrollRequest = 0
        private var editor: NSTextField?
        private var isFinishingEdit = false

        func update(_ view: FileTable) {
            guard let table else { return }
            self.view = view
            // A new table has no window on its first update, which mustn't clear the manager.
            if let manager = table.undoManager { view.workspace.undoManager = manager }
            onSelect = { [workspace = view.workspace, index = view.index] row in
                workspace.activate(index)
                workspace.panels[index].setCursor(row)
            }
            table.onKey = { [weak table] event in view.handle(event, page: table?.visibleRows ?? 1) }
            table.onClick = { row, clicks, modifiers in view.click(row: row, count: clicks, modifiers: modifiers) }
            table.onMarkAll = { view.workspace.panels[view.index].markAll() }
            table.onCopy = {
                let panel = view.workspace.panels[view.index]
                view.workspace.copyFiles(panel.selectionEntries, in: panel)
            }
            table.onPaste = { view.workspace.paste(Pasteboard.fileURLs(), move: false) }
            table.onMenu = { [weak table] row in table.flatMap { view.menu(row: row, in: $0) } }
            table.dragURLs = { row in view.dragURLs(row: row) }
            table.quickLookURL = { [weak table, panel = view.workspace.panels[view.index]] in
                guard let entry = panel.cursorEntry, !entry.isParent else { return nil }
                guard panel.isInsideArchive else { return entry.url }
                // Quick Look needs a real file, so one in an archive is unpacked first and shown when ready.
                if let copy = ArchivePeek.shared.cached(entry) { return copy }
                if !entry.isDirectory {
                    Task {
                        // Only a copy that's ready reloads Quick Look. A failure reloading it would ask again, forever.
                        if case .failure(let failure) = await ArchivePeek.shared.local(entry) {
                            if table?.wantsQuickLook == true {
                                table?.wantsQuickLook = false
                                view.workspace.say(failure.message)
                            }
                        } else {
                            table?.quickLookReady()
                        }
                    }
                }
                return nil
            }
            isMarked = { [panel = view.workspace.panels[view.index]] in panel.isMarked($0) }
            table.setAccessibilityLabel("\(view.workspace.panels[view.index].tab.title) files")
            let columnsChanged = table.setColumns(view.columns, isResults: view.workspace.panels[view.index].isResults)

            if view.version != version || columnsChanged {
                let panel = view.workspace.panels[view.index]
                let shownFile = rows.indices.contains(cursor) ? rows[cursor].url : nil
                let newFile = view.rows.indices.contains(view.cursor) ? view.rows[view.cursor].url : nil
                // A refresh must not pull away someone who has scrolled from the cursor.
                let follow = panel.location != location || newFile != shownFile
                    || table.rows(in: table.visibleRect).contains(cursor)
                location = panel.location
                version = view.version
                rows = view.rows
                cursor = view.cursor
                isActive = view.isActive
                table.reloadData()
                if follow { table.scrollRowToVisible(cursor) }
            } else if view.cursor != cursor || view.isActive != isActive {
                let changed = IndexSet([cursor, view.cursor].filter(rows.indices.contains))
                cursor = view.cursor
                isActive = view.isActive
                table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(table.tableColumns.indices))
                for row in changed { configure(table.rowView(atRow: row, makeIfNecessary: false) as? CursorRowView, row) }
                table.scrollRowToVisible(cursor)
                table.refreshQuickLook()
            }
            if view.marksVersion != marksVersion {
                marksVersion = view.marksVersion
                let visible = table.rows(in: table.visibleRect)
                table.reloadData(
                    forRowIndexes: IndexSet(integersIn: Range(visible) ?? 0..<0),
                    columnIndexes: IndexSet(table.tableColumns.indices)
                )
            }
            if view.scrollRequest != scrollRequest {
                scrollRequest = view.scrollRequest
                table.scrollRowToVisible(view.workspace.panels[view.index].scrollTarget)
            }
            updateEditor(view.edit, in: table)
            // The selection mirrors the cursor, so VoiceOver reads the row and can move it.
            if table.selectedRow != cursor, rows.indices.contains(cursor) {
                table.selectRowIndexes([cursor], byExtendingSelection: false)
            }
            // Only an explicit hand-over takes focus, or typing in a field would lose it on every refresh.
            if isActive, view.focusTick != focusTick || !hasActiveFocus {
                table.takeFocus()
            }
            focusTick = view.focusTick
            hasActiveFocus = isActive
        }

        private func configure(_ view: CursorRowView?, _ row: Int) {
            view?.isCursor = row == cursor
            view?.isActivePanel = isActive
        }

        private func updateEditor(_ edit: EditState?, in table: KeyTable) {
            guard let edit else {
                editor?.removeFromSuperview()
                editor = nil
                return
            }
            let row = cursor
            table.scrollRowToVisible(row)
            let frame = table.rect(ofRow: row)
            let box = table.convert(
                NSRect(x: 37, y: frame.minY + 1, width: max(table.tableColumns[0].width - 45, 80), height: 18),
                to: table.enclosingScrollView
            )
            if let editor {
                editor.frame = box
                return
            }
            let field = NSTextField(string: edit.text)
            field.frame = box
            field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            field.textColor = Palette.ink
            field.backgroundColor = Palette.deck
            field.drawsBackground = true
            field.focusRingType = .none
            field.delegate = self
            field.setAccessibilityLabel("Name")
            // In the scroll view, not the table: a table only exposes its rows, so VoiceOver couldn't reach it.
            // shortcut: the field doesn't follow a mouse-wheel scroll during an edit. Fix if that proves annoying.
            field.wantsLayer = true
            field.layer?.zPosition = 10
            table.enclosingScrollView?.addSubview(field, positioned: .above, relativeTo: nil)
            editor = field
            // SwiftUI is mid-update here and would undo a focus change, so this waits a turn.
            DispatchQueue.main.async { [weak field] in
                guard let field else { return }
                field.window?.makeFirstResponder(field)
                // The name is selected without its extension, as in Finder.
                let (name, _) = FileEntry.nameParts(edit.text)
                field.currentEditor()?.selectedRange = NSRange(location: 0, length: (name as NSString).length)
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                finishEdit(committing: true, staysOpenOnFailure: true)
            case #selector(NSResponder.cancelOperation(_:)):
                finishEdit(committing: false, staysOpenOnFailure: false)
            default:
                return false
            }
            return true
        }

        /// Clicking away saves the name, as in Finder.
        func controlTextDidEndEditing(_ notification: Notification) {
            finishEdit(committing: true, staysOpenOnFailure: false)
        }

        private func finishEdit(committing: Bool, staysOpenOnFailure: Bool) {
            guard !isFinishingEdit, let view, let editor else { return }
            isFinishingEdit = true
            defer { isFinishingEdit = false }
            let panel = view.workspace.panels[view.index]
            if committing {
                do throws(EditFailure) {
                    try panel.commitEdit(editor.stringValue)
                } catch {
                    view.workspace.say(error.message)
                    if staysOpenOnFailure { return }
                    panel.cancelEdit()
                }
            } else {
                panel.cancelEdit()
            }
            view.workspace.returnFocus()
        }

        // MARK: Drops

        func tableView(
            _ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
            proposedDropOperation operation: NSTableView.DropOperation
        ) -> NSDragOperation {
            guard let view, view.workspace.pending == nil, !view.workspace.panels[view.index].isResults else { return [] }
            if rows.indices.contains(row), operation == .on, rows[row].opensAsFolder {
                tableView.setDropRow(row, dropOperation: .on)
            } else if info.draggingSource as? NSTableView === tableView {
                // These files are already in this folder, so there's nothing to land on.
                return []
            } else {
                tableView.setDropRow(-1, dropOperation: .on)
            }
            let operation = view.dropOperation(info)
            // Holding ⌘ narrows the mask to generic, which a specific answer would fall outside.
            return info.draggingSourceOperationMask.contains(operation) ? operation : .generic
        }

        func tableView(
            _ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            guard let view else { return false }
            let urls = Pasteboard.fileURLs(info.draggingPasteboard)
            let folder = rows.indices.contains(row) ? rows[row].url : view.workspace.panels[view.index].location
            // A drop only starts a preview, so it can still be cancelled.
            view.workspace.activate(view.index)
            view.workspace.begin(
                view.dropOperation(info) == .move ? .move : .copy,
                entries: urls.compactMap(LocalSource.entry), into: folder
            )
            return true
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table, table.selectedRow >= 0, table.selectedRow != cursor else { return }
            onSelect(table.selectedRow)
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let view = CursorRowView()
            configure(view, row)
            let panel = self.view.map { $0.workspace.panels[$0.index] }
            view.wash = panel.flatMap { RowStyle($0, rows[row])?.wash }
            // A line above each group of duplicates, so where one ends shows without a colour.
            view.startsGroup = row > 0 && panel?.duplicateNote(at: row)?.startsGroup == true
            return view
        }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column, let kind = Column(rawValue: column.identifier.rawValue) else { return nil }
            let cell = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? FileCell ?? FileCell(kind)
            cell.identifier = column.identifier
            cell.trailingInset = column === tableView.tableColumns.last ? 8 : 0
            let style = view.flatMap { RowStyle($0.workspace.panels[$0.index], rows[row], showsCreated: $0.columns.contains(.created)) }
            let panel = view?.workspace.panels[view?.index ?? 0]
            cell.show(
                rows[row], isCursor: row == cursor && isActive, isMarked: isMarked(rows[row]), style: style,
                isResults: panel?.isResults ?? false, isInsideArchive: panel?.isInsideArchive ?? false,
                duplicate: kind == .name ? panel?.duplicateNote(at: row) : nil
            )
            return cell
        }
    }

    /// While a preview waits, only its own keys work, so nothing changes what's being confirmed.
    private func handlePending(_ event: NSEvent, _ pending: PendingOperation) -> Bool {
        let key = event.charactersIgnoringModifiers?.lowercased()
        switch (event.keyCode, key) {
        case (53, _): workspace.cancelOperation()
        case (36, _), (76, _):
            if pending.preview.kind != .delete { workspace.runOperation() }
        case (_, "d"):
            if pending.preview.kind == .delete { workspace.runOperation() }
        case (_, "r"): workspace.choose(.replace)
        case (_, "s"): workspace.choose(.skip)
        case (_, "k"): workspace.choose(.keepBoth)
        default: break
        }
        return true
    }

    private func handle(_ event: NSEvent, page: Int) -> Bool {
        let panel = workspace.panels[index]
        if let pending = workspace.pending { return handlePending(event, pending) }
        if workspace.report != nil, event.keyCode == 53 {
            workspace.dismissReport()
            return true
        }
        let shifted = event.modifierFlags.contains(.shift)
        // With Shift, moving the cursor marks what it passes.
        func go(to row: Int) {
            guard shifted else { return panel.setCursor(row) }
            let before = panel.markedCount
            panel.extendMarks(to: row)
            if panel.markedCount != before, !event.isARepeat { Announcement.say("\(panel.markedCount) marked") }
        }
        switch event.keyCode {
        case 125: go(to: panel.cursorIndex + 1)
        case 126: go(to: panel.cursorIndex - 1)
        case 121: go(to: panel.cursorIndex + page)
        case 116: go(to: panel.cursorIndex - page)
        case 119: go(to: .max - 1)
        case 115: go(to: 0)
        case 36, 76:
            // After No match the cursor is on an unrelated row, so Return must not open it.
            guard !panel.queryFailed else { break }
            panel.endSearch()
            panel.openCursor()
        case 51:
            if !panel.eraseSearch() { panel.goUp() }
        case 48:
            panel.endSearch()
            workspace.switchPanel()
        case 49:
            let before = panel.markedCount
            panel.markOrExtendSearch()
            // Space can extend a search instead, and a held key would talk over every row it passes.
            if panel.markedCount != before, !event.isARepeat { Announcement.say("\(panel.markedCount) marked") }
        case 53:
            if workspace.patternBar != nil {
                workspace.cancelPattern()
            } else if panel.query.isEmpty {
                workspace.escape(in: panel)
            } else {
                panel.endSearch()
            }
        case 99:
            if shifted { QuickLook.toggle() } else { workspace.toggleViewer() }
        case 118:
            if shifted { panel.beginNewFile() } else { workspace.edit() }
        case 96: workspace.begin(.copy)
        case 97:
            if shifted { panel.beginRename() } else { workspace.begin(.move) }
        case 98: panel.beginNewFolder()
        case 100: workspace.begin(shifted ? .delete : .trash)
        case 109 where shifted: NSApp.sendAction(#selector(KeyTable.showActions(_:)), to: nil, from: nil)
        default: return typed(event, panel)
        }
        return true
    }

    /// Printable keys find a file. With no search running, `+` `-` and `*` mark instead.
    private func typed(_ event: NSEvent, _ panel: Panel) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .control]),
              let text = event.characters, let scalar = text.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(scalar),
              !(0xF700...0xF8FF).contains(scalar.value) // AppKit's range for function keys
        else { return false }
        if panel.query.isEmpty {
            switch text {
            case "+", "=": workspace.beginPattern(marks: true)
            case "-": workspace.beginPattern(marks: false)
            case "*": panel.invertMarks()
            default: panel.search(typing: text)
            }
        } else {
            panel.search(typing: text)
        }
        return true
    }

    private func click(row: Int, count: Int, modifiers: NSEvent.ModifierFlags) {
        guard workspace.pending == nil else { return }
        workspace.activate(index)
        workspace.returnFocus()
        guard row >= 0 else { return }
        let panel = workspace.panels[index]
        if modifiers.contains(.shift) { return panel.extendMarks(to: row) }
        panel.setCursor(row)
        if modifiers.contains(.command) {
            panel.toggleMark(advancing: false)
        } else if count == 2 {
            panel.openCursor()
        }
    }
}

extension FileTable {
    /// A marked row drags all the marks. Any other row drags alone.
    func dragURLs(row: Int) -> [URL] {
        let panel = workspace.panels[index]
        // A file inside an archive has no path anything else could open.
        guard panel.rows.indices.contains(row), !panel.rows[row].isParent, workspace.pending == nil, !panel.isInsideArchive else { return [] }
        let entry = panel.rows[row]
        return panel.isMarked(entry) ? panel.selectionEntries.map(\.url) : [entry.url]
    }

    /// Finder's rule: move within a volume and copy between them. ⌥ forces a copy and ⌘ forces a move.
    func dropOperation(_ info: any NSDraggingInfo) -> NSDragOperation {
        let held = NSEvent.modifierFlags
        if held.contains(.option) { return .copy }
        if held.contains(.command) { return .move }
        guard let first = Pasteboard.fileURLs(info.draggingPasteboard).first else { return [] }
        let volume = { (url: URL) in (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject }
        return volume(first) == volume(workspace.panels[index].location) ? .move : .copy
    }

    /// Acts on the clicked row, or on all the marks if that row is one of them.
    func menu(row: Int, in table: NSTableView) -> NSMenu? {
        let panel = workspace.panels[index]
        guard panel.rows.indices.contains(row), workspace.pending == nil else { return nil }
        let entry = panel.rows[row]
        guard !entry.isParent else { return nil }
        workspace.activate(index)
        panel.setCursor(row)
        let isMany = panel.isMarked(entry) && panel.markedCount > 1
        let entries = isMany ? panel.selectionEntries : [entry]

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.add("Open") { panel.openCursor() }
        if !entry.isDirectory || entry.isViewerDocumentPackage { menu.addItem(openWith(entry.url)) }
        menu.add("Quick Look", action: QuickLook.toggle)
        menu.addItem(.separator())
        if isMany { menu.addItem(.sectionHeader(title: "\(entries.count) Marked Items")) }
        menu.add("Copy to Other Panel") { workspace.begin(.copy, entries: entries) }
        if !panel.isInsideArchive {
            if !panel.isResults { menu.add("Move to Other Panel") { workspace.begin(.move, entries: entries) } }
            menu.add("Compress") { workspace.beginCompress() }
        }
        if panel.isInsideArchive || entries.contains(where: \.isArchive) {
            menu.add("Extract to Other Panel", action: workspace.beginExtract)
        }
        guard !panel.isInsideArchive else { return menu }
        menu.add("Copy") { workspace.copyFiles(entries, in: panel) }
        menu.addItem(NSSharingServicePicker(items: entries.map(\.url)).standardShareMenuItem)
        menu.add("Get Info", action: workspace.beginInfo)
        if entries.contains(where: { $0.cloud == .inCloud }) { menu.add("Download Now") { workspace.download() } }
        if entries.contains(where: { $0.cloud == .downloaded }) { menu.add("Remove Download") { workspace.download(evict: true) } }
        if !panel.isResults { menu.add("Set Dates…", action: workspace.beginSetDates) }
        guard !panel.isResults else {
            if panel.tab.results?.duplicates != nil {
                menu.addItem(.separator())
                menu.add("Mark Extra Copies") { panel.markExtraCopies() }
                menu.add("Move to Trash") { workspace.begin(.trash, entries: entries) }
            }
            return menu
        }
        if isMany {
            menu.add("Multi-Rename", action: workspace.beginRename)
        } else {
            menu.add("Rename") { panel.beginRename() }
        }
        menu.addItem(.separator())
        menu.add("Move to Trash") { workspace.begin(.trash, entries: entries) }
        return menu
    }

    private func openWith(_ url: URL) -> NSMenuItem {
        let item = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
        let apps = NSMenu()
        apps.autoenablesItems = false
        for app in NSWorkspace.shared.urlsForApplications(toOpen: url).prefix(12) {
            apps.add(FileManager.default.displayName(atPath: app.path)) {
                NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            }
        }
        item.submenu = apps
        return item
    }
}

extension NSMenu {
    /// Adds an item that runs a closure. The item keeps the closure alive.
    fileprivate func add(_ title: String, action: @escaping () -> Void) {
        let item = ClosureMenuItem(title: title, run: action)
        addItem(item)
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        isEnabled = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("Not used") }

    @objc private func fire() {
        run()
    }
}

enum Pasteboard {
    static func fileURLs(_ pasteboard: NSPasteboard = .general) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }
}

/// How a row looks during a preview. Colour says what will happen, and the tag and icon say it again.
private struct RowStyle {
    var wash: NSColor?
    var ink: NSColor
    var tag: String?
    var symbol: String?
    /// New dates, shown in place of the old in their columns.
    var dates: NewDates?

    @MainActor
    init?(_ panel: Panel, _ entry: FileEntry, showsCreated: Bool = false) {
        guard let state = panel.previewState(of: entry) else { return nil }
        let isMove = panel.previewKind == .move
        let (flow, flowInk) = isMove ? (Palette.moveWash, Palette.moveText) : (Palette.goWash, Palette.goText)
        switch state {
        case .incoming:
            (wash, ink, symbol) = (flow, flowInk, "plus")
        case .merging:
            (wash, ink, tag, symbol) = (flow, flowInk, "merges", "plus")
        case .replacing(let age):
            let note = switch age {
            case .older: "replaces older"
            case .same: "replaces"
            case .newer: "replaces newer"
            }
            (wash, ink, tag, symbol) = (Palette.removeWash, Palette.removeText, note, "exclamationmark.triangle")
        case .skipped:
            (ink, tag) = (Palette.dim, "skipped")
        case .leaving:
            let trashing = panel.previewKind != .move
            wash = trashing ? Palette.removeWash : Palette.moveWash
            ink = trashing ? Palette.removeText : Palette.moveText
            symbol = trashing ? "trash" : "arrow.right"
        case .redating(let new):
            // Changing dates removes nothing and moves nothing, so it has no colour of its own.
            (ink, symbol, dates) = (Palette.ink, "calendar", new)
            // A new created date shows in its column, and here when that column is hidden.
            if let created = new.created, !showsCreated { tag = "created \(RowFormat.date(created))" }
        }
    }
}

private enum Column: String, CaseIterable {
    case name, ext, size, modified, created, kind, permissions

    init(_ extra: ExtraColumn) {
        switch extra {
        case .created: self = .created
        case .kind: self = .kind
        case .permissions: self = .permissions
        }
    }

    var identifier: NSUserInterfaceItemIdentifier { .init(rawValue) }

    /// Matches the header in `PanelView`, apart from the last column's 8pt trailing inset.
    var width: CGFloat {
        switch self {
        case .name: 400
        case .ext: 96
        case .size: 84
        case .modified, .created: 106
        case .kind: 140
        case .permissions: 88
        }
    }

    /// Text that starts at the left needs a gap from a date or size that ends at the right just before it.
    var leadingInset: CGFloat { self == .kind || self == .permissions ? 10 : 0 }
}

final class KeyTable: NSTableView {
    override func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .move, .generic]
    }

    private static let dragDistance: CGFloat = 5

    var onKey: (NSEvent) -> Bool = { _ in false }
    var onClick: (Int, Int, NSEvent.ModifierFlags) -> Void = { _, _, _ in }
    var onMarkAll: () -> Void = {}
    var quickLookURL: () -> URL? = { nil }
    var onCopy: () -> Void = {}
    var onPaste: () -> Void = {}
    var onMenu: (Int) -> NSMenu? = { _ in nil }
    var dragURLs: (Int) -> [URL] = { _ in [] }
    private var wantsFocus = false
    private var dragStart: (row: Int, event: NSEvent)?
    /// Asked for while a file was still being unpacked from an archive, and opened when it's ready.
    var wantsQuickLook = false

    func takeFocus() {
        wantsFocus = window == nil
        window?.makeFirstResponder(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if wantsFocus { takeFocus() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        FileIcons.reset()
        reloadData()
    }

    /// The four usual columns and any extra ones. A results tab's rows come from many folders, so there the
    /// extension's column gives way to a wider folder one. Returns true if the set of columns changed.
    @discardableResult
    fileprivate func setColumns(_ extras: [ExtraColumn], isResults: Bool) -> Bool {
        let wanted: [Column] = [.name, .ext, .size, .modified] + extras.map(Column.init)
        let changed = tableColumns.map(\.identifier.rawValue) != wanted.map(\.rawValue)
        if changed {
            for column in tableColumns { removeTableColumn(column) }
            for column in wanted {
                let tableColumn = NSTableColumn(identifier: column.identifier)
                tableColumn.resizingMask = []
                addTableColumn(tableColumn)
            }
        }
        var resized = changed
        for (index, column) in wanted.enumerated().dropFirst() {
            let width = (column == .ext && isResults ? FileTable.folderWidth : column.width) + (index == wanted.count - 1 ? 8 : 0)
            if tableColumns[index].width != width {
                tableColumns[index].width = width
                resized = true
            }
        }
        if resized { fitColumns(to: enclosingScrollView?.contentSize.width ?? bounds.width) }
        return changed
    }

    /// The name column takes whatever the fixed columns leave, so every column stays on screen.
    func fitColumns(to width: CGFloat) {
        let fixed = tableColumns.dropFirst().reduce(0) { $0 + $1.width }
        tableColumns.first?.width = max(width - fixed, 100)
    }

    var visibleRows: Int {
        max(Int((enclosingScrollView?.contentView.bounds.height ?? 0) / FileTable.rowHeight), 1)
    }

    override func selectAll(_ sender: Any?) {
        onMarkAll()
    }

    override func keyDown(with event: NSEvent) {
        if onKey(event) { return }
        // Unbound plain keys stay silent rather than beep.
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        if !modifiers.isEmpty { super.keyDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        let row = row(at: convert(event.locationInWindow, from: nil))
        let modifiers = event.modifierFlags.intersection([.shift, .command])
        dragStart = modifiers.contains(.shift) ? nil : (row, event)
        // Holding ⌘ can also force a drag to move, so that click waits to see that no drag began.
        if !modifiers.contains(.command) { onClick(row, event.clickCount, modifiers) }
    }

    override func mouseUp(with event: NSEvent) {
        if let start = dragStart, start.event.modifierFlags.contains(.command) { onClick(start.row, 1, [.command]) }
        dragStart = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        // A hand always moves a little during a click, which mustn't turn it into a drag.
        let (from, to) = (start.event.locationInWindow, event.locationInWindow)
        guard hypot(to.x - from.x, to.y - from.y) >= Self.dragDistance else { return }
        dragStart = nil
        let point = convert(from, from: nil)
        let frame = NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32)
        let items = dragURLs(start.row).map { url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(frame, contents: NSWorkspace.shared.icon(forFile: url.path))
            return item
        }
        guard !items.isEmpty else { return }
        beginDraggingSession(with: items, event: start.event, source: self)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onMenu(row(at: convert(event.locationInWindow, from: nil)))
    }

    /// Shows the share picker under the cursor's row, for the keyboard.
    func share(_ urls: [URL]) {
        let row = max(selectedRow, 0)
        let picker = NSSharingServicePicker(items: urls)
        picker.show(relativeTo: rect(ofRow: row).insetBy(dx: 40, dy: 0), of: self, preferredEdge: .maxY)
    }

    @objc func showActions(_ sender: Any?) {
        guard let menu = onMenu(selectedRow) else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 40, y: rect(ofRow: selectedRow).maxY), in: self)
    }

    @objc func copy(_ sender: Any?) {
        onCopy()
    }

    @objc func paste(_ sender: Any?) {
        onPaste()
    }
}

@MainActor
enum QuickLook {
    /// Goes through the responder chain, so it reaches whichever table has focus.
    static func toggle() {
        NSApp.sendAction(#selector(KeyTable.toggleQuickLook(_:)), to: nil, from: nil)
    }
}

extension KeyTable: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    @objc func toggleQuickLook(_ sender: Any?) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else if quickLookURL() != nil {
            panel.makeKeyAndOrderFront(nil)
        } else {
            // Being unpacked from an archive, so it opens once that's done.
            wantsQuickLook = true
        }
    }

    func quickLookReady() {
        if wantsQuickLook, quickLookURL() != nil {
            wantsQuickLook = false
            QLPreviewPanel.shared()?.makeKeyAndOrderFront(nil)
        } else {
            refreshQuickLook()
        }
    }

    func refreshQuickLook() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible else { return }
        QLPreviewPanel.shared().reloadData()
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    // AppKit calls these two on the main thread, but they're declared without isolation.
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        quickLookURL() == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        quickLookURL() as NSURL?
    }

    /// Only cursor keys reach the table. Others stay with Quick Look, so Esc closes it rather than clearing marks.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        if event.keyCode == 99 {
            panel.orderOut(nil)
            return true
        }
        guard [125, 126, 121, 116, 119, 115].contains(event.keyCode) else { return false }
        keyDown(with: event)
        return true
    }
}

/// Scrolling stops on whole rows, so a row is never clipped at the top. A trackpad moves freely until
/// it lets go and then settles, because stepping a row at a time under the fingers judders.
private final class RowSnappingClipView: NSClipView {
    private var isTracking = false
    private var isSettling = false

    private func snapped(_ y: CGFloat) -> CGFloat {
        (y / FileTable.rowHeight).rounded() * FileTable.rowHeight
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(trackingBegan), name: NSScrollView.willStartLiveScrollNotification, object: superview)
        center.addObserver(self, selector: #selector(trackingEnded), name: NSScrollView.didEndLiveScrollNotification, object: superview)
    }

    @objc private func trackingBegan() {
        isTracking = true
    }

    @objc private func trackingEnded() {
        isTracking = false
        isSettling = true
        let origin = NSPoint(x: bounds.minX, y: snapped(bounds.minY))
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setBoundsOrigin(origin)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.isSettling = false }
        }
    }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposedBounds)
        if !isTracking, !isSettling { bounds.origin.y = snapped(bounds.origin.y) }
        return bounds
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        (documentView as? KeyTable)?.fitColumns(to: newSize.width)
    }
}

private final class CursorRowView: NSTableRowView {
    var isCursor = false { didSet { needsDisplay = true } }
    var isActivePanel = false { didSet { needsDisplay = true } }
    var wash: NSColor?
    var startsGroup = false

    override var isTargetForDropOperation: Bool {
        didSet { needsDisplay = true }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        if let wash {
            wash.setFill()
            bounds.fill(using: .sourceOver)
        }
        if startsGroup {
            Palette.line.setFill()
            NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        }
        if isTargetForDropOperation {
            Palette.ink.setStroke()
            NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
        guard isCursor else { return }
        if isActivePanel {
            Palette.cursor.setFill()
            bounds.fill()
        } else {
            Palette.dim.setStroke()
            NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
    }
}

private final class FileCell: NSView {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    private static let boldFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)

    private let kind: Column
    /// Set on whichever column is last, which keeps clear of the panel's edge.
    var trailingInset: CGFloat = 0 { didSet { if trailingInset != oldValue { needsLayout = true } } }
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let dot = NSImageView()
    /// What the icon on show belongs to, so one that arrives late can't land on a reused cell.
    private var iconKey: String?

    init(_ kind: Column) {
        self.kind = kind
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingTail
        label.font = Self.font
        label.alignment = [.size, .modified, .created].contains(kind) ? .right : .left
        if kind == .permissions { label.font = .monospacedSystemFont(ofSize: 12, weight: .regular) }
        addSubview(label)
        if kind == .name {
            icon.imageScaling = .scaleProportionallyDown
            addSubview(icon)
            dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Marked")
            dot.imageScaling = .scaleProportionallyDown
            addSubview(dot)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func layout() {
        super.layout()
        let height: CGFloat = 16
        let y = (bounds.height - height) / 2
        switch kind {
        case .name:
            dot.frame = NSRect(x: 8, y: 7, width: 6, height: 6)
            icon.frame = NSRect(x: 19, y: 2, width: 16, height: 16)
            label.frame = NSRect(x: 39, y: y, width: max(bounds.width - 39, 0), height: height)
        default:
            let start = kind.leadingInset
            label.frame = NSRect(x: start, y: y, width: max(bounds.width - start - trailingInset, 0), height: height)
        }
    }

    func show(
        _ entry: FileEntry, isCursor: Bool, isMarked: Bool, style: RowStyle?, isResults: Bool, isInsideArchive: Bool,
        duplicate: (startsGroup: Bool, note: String?, spoken: String)? = nil
    ) {
        let isHidden = entry.isHidden && !entry.isParent
        let ink = isCursor ? Palette.cursorInk : style?.ink
            ?? (isMarked || (kind == .name && !isHidden) ? Palette.ink : Palette.dim)
        label.textColor = ink
        switch kind {
        case .name:
            let font = isMarked || style?.wash != nil || (entry.opensAsFolder && !entry.isParent) ? Self.boldFont : Self.font
            label.font = font
            let name = isResults ? entry.fileName : entry.name
            if let tag = style?.tag ?? duplicate?.note {
                let text = NSMutableAttributedString(string: name, attributes: [.font: font, .foregroundColor: ink])
                text.append(NSAttributedString(string: "   \(tag)", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: ink]))
                label.attributedStringValue = text
            } else {
                label.stringValue = name
            }
            // The value rather than a label, which VoiceOver would read as well as the name.
            label.setAccessibilityValue(description(of: entry, name: name, isMarked: isMarked, tag: style?.tag ?? duplicate?.spoken))
            dot.isHidden = !isMarked
            dot.contentTintColor = ink
            iconKey = nil
            icon.alphaValue = isHidden && style == nil ? 0.5 : 1
            icon.contentTintColor = style == nil && !isCursor ? Palette.dim : ink
            // A preview row states the action, so the action's colour is the only one on it.
            if let symbol = style?.symbol {
                icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: style?.tag)
            } else if entry.isParent {
                icon.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil)
            } else {
                showFileIcon(entry, isInsideArchive: isInsideArchive)
            }
        case .ext:
            label.lineBreakMode = isResults ? .byTruncatingHead : .byTruncatingTail
            label.stringValue = isResults ? Places.folderText(of: entry.url) : entry.ext
        case .size:
            let size = entry.size.map(FileSize.format) ?? ""
            // Not on this Mac, so opening it means a download.
            label.stringValue = entry.cloud == .inCloud ? "☁︎ " + size : entry.cloud == .downloading ? "↓ " + size : size
        case .modified:
            label.stringValue = (style?.dates?.modified ?? entry.modified).map(RowFormat.date) ?? ""
            label.font = style?.dates?.modified == nil ? Self.font : Self.boldFont
        case .created:
            label.stringValue = (style?.dates?.created ?? entry.created).map(RowFormat.date) ?? ""
            label.font = style?.dates?.created == nil ? Self.font : Self.boldFont
        case .kind: label.stringValue = entry.kind
        case .permissions: label.stringValue = entry.permissions.map(FileInfo.symbolic) ?? ""
        }
    }

    /// What the row's look says to anyone who can see it.
    private func description(of entry: FileEntry, name: String, isMarked: Bool, tag: String?) -> String {
        if entry.isParent { return "Enclosing folder" }
        var parts = [isMarked ? "\(name), marked" : name]
        if entry.isSymlink {
            parts.append("link")
        } else if entry.opensAsFolder {
            parts.append("folder")
        }
        if entry.isHidden { parts.append("hidden") }
        if entry.cloud == .inCloud { parts.append("in iCloud, not downloaded") }
        if entry.cloud == .downloading { parts.append("downloading") }
        if let tag { parts.append(tag) }
        return parts.joined(separator: ", ")
    }

    private func showFileIcon(_ entry: FileEntry, isInsideArchive: Bool) {
        let key = FileIcons.key(entry.url, entry.modified)
        if let own = FileIcons.ownIcon(key) {
            icon.image = own
            return
        }
        icon.image = FileIcons.typeIcon(of: entry.fileName, isFolder: entry.opensAsFolder)
        // A path through an archive isn't a file anything else can look at.
        guard !isInsideArchive else { return }
        iconKey = key
        FileIcons.load(entry.url, key: key) { [weak self] image in
            if self?.iconKey == key { self?.icon.image = image }
        }
    }

}

/// The Modified column's date, wherever files are listed.
@MainActor
enum RowFormat {
    private static let recentFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd MMM HH:mm"
        return formatter
    }()

    private static let olderFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd MMM yyyy"
        return formatter
    }()

    static func date(_ date: Date) -> String {
        let sameYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
        return (sameYear ? recentFormat : olderFormat).string(from: date)
    }
}
