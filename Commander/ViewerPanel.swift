import AppKit
import CommanderCore
import Quartz
import SwiftUI

/// The viewer, in place of the panel opposite the active one.
struct ViewerPanel: View {
    let workspace: Workspace
    let viewer: Viewer

    var body: some View {
        VStack(spacing: 0) {
            header
            if viewer.isSearchOpen { ViewerFindBar(workspace: workspace, viewer: viewer) }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .background(Theme.deck)
        .font(Theme.body)
        // A short wait, so holding an arrow key doesn't open every file on the way.
        .task(id: workspace.active.cursorEntry) {
            try? await Task.sleep(for: .milliseconds(60))
            if !Task.isCancelled { viewer.follow(workspace.active.cursorEntry) }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc").foregroundStyle(Theme.dim).accessibilityHidden(true)
            Text(viewer.title).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            Spacer()
            if viewer.notice == nil {
                if let preview = viewer.preview {
                    modeButton(preview.label, .preview, viewer.togglePreview)
                    modeButton("Source", .text, viewer.showSource)
                } else if viewer.canToggleHex {
                    let document = viewer.regularMode == .quickLook
                    modeButton(document ? "Preview" : "Text", document ? .quickLook : .text, viewer.toggleHex)
                }
                if viewer.canToggleHex { modeButton("Hex", .hex, viewer.toggleHex) }
            }
            Button(action: workspace.closeViewer) {
                Image(systemName: "xmark").foregroundStyle(Theme.dim)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close viewer")
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(Theme.caseColor)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
    }

    private func modeButton(_ title: String, _ mode: Viewer.Mode, _ action: @escaping () -> Void) -> some View {
        let selected = viewer.mode == mode
        return Button(title) { if !selected { action() } }
            .buttonStyle(.plain)
            .font(Theme.label)
            .fontWeight(selected ? .semibold : .regular)
            .foregroundStyle(selected ? Theme.ink : Theme.dim)
            .padding(.horizontal, 4)
            .frame(height: 20)
            .background(selected ? Theme.band : .clear, in: RoundedRectangle(cornerRadius: 4))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var content: some View {
        if let notice = viewer.notice {
            Text(notice).foregroundStyle(Theme.dim)
        } else if viewer.url != nil {
            ViewerContent(workspace: workspace, viewer: viewer, focusTick: workspace.viewerFocusTick)
        }
    }

    private var footer: some View {
        HStack {
            if let file = viewer.file { Text(FileSize.format(file.size)) }
            if viewer.mode == .text, let message = viewer.previewNotice {
                Text(message).foregroundStyle(Theme.ink).lineLimit(1).layoutPriority(1)
            }
            Spacer()
            Text(viewer.modified?.formatted(date: .abbreviated, time: .shortened) ?? "")
        }
        .foregroundStyle(Theme.dim)
        .padding(.horizontal, 8)
        .frame(height: 24)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }
}

/// Find in the file on show. Return finds the next match, ⇧Return the one before, and Esc closes.
private struct ViewerFindBar: View {
    let workspace: Workspace
    @Bindable var viewer: Viewer

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim).accessibilityHidden(true)
            TextField("Find in file", text: $viewer.searchText, prompt: Text("Find in file"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
                .frame(maxWidth: 260)
                .focused($isFocused)
                .onSubmit { viewer.findNext(backward: NSEvent.modifierFlags.contains(.shift)) }
                .onExitCommand(perform: close)
            Text(viewer.searchNotice ?? "↩ next · ⇧↩ previous").foregroundStyle(viewer.searchNotice == nil ? Theme.dim : Theme.ink).lineLimit(1)
            Spacer()
            Button(action: close) { Image(systemName: "xmark").foregroundStyle(Theme.dim) }
                .buttonStyle(.plain)
                .accessibilityLabel("Close find")
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        .onAppear { DispatchQueue.main.async { isFocused = true } }
        .onChange(of: viewer.searchFocusTick) { isFocused = true }
        .onChange(of: viewer.searchNotice) { _, notice in Announcement.say(notice) }
    }

    private func close() {
        viewer.closeSearch()
        workspace.switchPanel()
    }
}

private struct ViewerContent: NSViewRepresentable {
    let workspace: Workspace
    let viewer: Viewer
    let focusTick: Int

    final class Coordinator {
        var focusTick: Int
        var modified: Date?
        init(_ focusTick: Int) { self.focusTick = focusTick }
    }

    func makeCoordinator() -> Coordinator { Coordinator(focusTick) }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ host: NSView, context: Context) {
        let old = host.subviews.first
        let focused = (host.window?.firstResponder as? NSView)?.isDescendant(of: host) == true
        let content: NSView
        let responder: NSView
        if viewer.mode == .quickLook, let url = viewer.url {
            // Keep one Quick Look view across files to avoid a black flash between previews.
            let view = old as? DocumentView ?? DocumentView(frame: host.bounds, style: .normal) ?? DocumentView()
            view.workspace = workspace
            if view.previewItem?.previewItemURL != url {
                view.previewItem = url as NSURL
            } else if context.coordinator.modified != viewer.modified {
                view.refreshPreviewItem()
            }
            context.coordinator.modified = viewer.modified
            content = view
            responder = view
        } else if viewer.mode == .preview, let preview = viewer.preview {
            let scroll = old as? NSScrollView ?? RichTextView.scrollView(frame: host.bounds)
            guard let view = scroll.documentView as? RichTextView else { return }
            view.workspace = workspace
            view.show(preview, url: viewer.url, hit: viewer.previewHit, tick: viewer.hitTick)
            content = scroll
            responder = view
        } else if let file = viewer.file {
            let view = old as? PagedTextView ?? PagedTextView(frame: host.bounds)
            view.workspace = workspace
            view.show(file, url: viewer.url, hex: viewer.mode == .hex)
            view.reveal(viewer.hit, tick: viewer.hitTick, length: viewer.searchText.utf8.count)
            content = view
            responder = view
        } else { return }
        if old !== content {
            (old as? QLPreviewView)?.close()
            old?.removeFromSuperview()
            content.autoresizingMask = [.width, .height]
            host.addSubview(content)
        }
        if context.coordinator.focusTick != focusTick || (focused && old !== content) {
            host.window?.makeFirstResponder(responder)
        }
        context.coordinator.focusTick = focusTick
    }

    static func dismantleNSView(_ host: NSView, coordinator: Coordinator) {
        (host.subviews.first as? QLPreviewView)?.close()
    }
}

extension Workspace {
    /// The same keys follow focus across the three native viewer controls.
    func handleViewerKey(_ event: NSEvent) -> Bool {
        guard let viewer, event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        switch event.keyCode {
        case 48: returnFocus()
        case 53 where viewer.isSearchOpen: viewer.closeSearch()
        case 53, 99: closeViewer()
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "p" where viewer.canTogglePreview: viewer.togglePreview()
            case "h" where viewer.canToggleHex: viewer.toggleHex()
            case "/" where viewer.canFind: viewer.openSearch()
            case "n" where viewer.canFindNext: viewer.findNext(backward: event.modifierFlags.contains(.shift))
            default: return false
            }
        }
        return true
    }
}

private final class DocumentView: QLPreviewView {
    weak var workspace: Workspace?
    private var keyMonitor: Any?
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        guard window != nil else { return }
        // Embedded previews can consume Tab, Escape and viewer shortcuts before the responder chain.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window, event.window === window,
                  let focus = window.firstResponder as? NSView, focus !== self, focus.isDescendant(of: self),
                  (focus as? NSTextView)?.isEditable != true else { return event }
            return workspace?.handleViewerKey(event) == true ? nil : event
        }
    }

    override func keyDown(with event: NSEvent) {
        if workspace?.handleViewerKey(event) == true { return }
        // Tab may arrive before Quick Look installs its document. Resolve the target on navigation.
        if let window, window.firstResponder === self, [49, 115, 116, 119, 121, 123, 124, 125, 126].contains(event.keyCode) {
            var target = hitTest(NSPoint(x: frame.midX, y: frame.midY))
            while let view = target, view !== self {
                if view.acceptsFirstResponder, window.makeFirstResponder(view) {
                    view.keyDown(with: event)
                    return
                }
                target = view.superview
            }
        }
        super.keyDown(with: event)
    }
}

/// Draws only the rows on screen, from a position in the file, so its size makes no difference.
/// Text is selected as a range of bytes, so selecting and copying work in a file of any size.
final class PagedTextView: NSView {
    private static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private static let rowHeight: CGFloat = 19
    private static let inset: CGFloat = 8
    private static let charWidth = ("M" as NSString).size(withAttributes: [.font: font]).width

    weak var workspace: Workspace?
    /// Where a selection began and where it's been dragged or stepped to. In hex both ends are whole bytes.
    private var selection: (anchor: Int64, head: Int64)?
    /// The match being shown, and which search found it.
    private var hit: (offset: Int64, length: Int)?
    private var hitTick = 0

    /// What the end of the file was worked out for. Finding it reads back from the end, so it's kept.
    private struct End: Equatable {
        let size: Int64
        let columns: Int
        let rows: Int
        let isHex: Bool
    }

    private var file: PagedFile?
    private var url: URL?
    private var end: (key: End, start: Int64)?
    private var isHex = false
    private var offset: Int64 = 0
    private var rows: [PagedFile.Row] = []
    private var wheel: CGFloat = 0
    private let scroller = NSScroller()

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroller.scrollerStyle = .legacy
        scroller.target = self
        scroller.action = #selector(scrolled)
        addSubview(scroller)
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("File contents")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func accessibilityValue() -> Any? {
        rows.map(\.text).joined(separator: "\n")
    }

    /// A reload of the same file stays where it was.
    func show(_ file: PagedFile, url: URL?, hex: Bool) {
        guard file !== self.file || hex != isHex else { return }
        if url != self.url {
            offset = 0
            selection = nil
        } else if hex == isHex {
            // The same view of a newer copy.
        } else if hex {
            offset -= offset % Int64(hexWidth)
        } else {
            offset = file.rowStart(near: offset)
        }
        self.file = file
        self.url = url
        isHex = hex
        end = nil
        reload()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let width = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        scroller.frame = NSRect(x: newSize.width - width, y: 0, width: width, height: newSize.height)
        reload()
    }

    private var columns: Int {
        max(Int((bounds.width - scroller.frame.width - Self.inset * 2) / Self.charWidth), 20)
    }

    private var visibleRows: Int {
        max(Int((bounds.height - Self.inset * 2) / Self.rowHeight), 1)
    }

    private var hexWidth: Int { PagedFile.hexWidth(columns: columns) }

    /// Where the view rests when scrolled to the end.
    private var lastStart: Int64 {
        guard let file else { return 0 }
        let key = End(size: file.size, columns: columns, rows: visibleRows, isHex: isHex)
        if let end, end.key == key { return end.start }
        let start: Int64
        if isHex {
            let total = (key.size + Int64(hexWidth) - 1) / Int64(hexWidth)
            start = max(total - Int64(visibleRows), 0) * Int64(hexWidth)
        } else {
            start = file.start(rowsBefore: key.size, count: visibleRows, columns: columns)
        }
        end = (key, start)
        return start
    }

    /// Scrolls a new match into view, with a couple of rows above it, and marks it.
    func reveal(_ offset: Int64?, tick: Int, length: Int) {
        guard tick != hitTick else { return }
        hitTick = tick
        guard let file, let offset else {
            hit = nil
            return needsDisplay = true
        }
        hit = (offset, length)
        let start = isHex ? offset - offset % Int64(hexWidth) : file.rowStart(near: offset)
        let shown = rows.first.map(\.offset) ?? self.offset
        let end = rows.last?.next ?? shown
        // Left where it is if it's already on screen, so stepping through close matches doesn't jump.
        if offset < shown || offset >= end {
            self.offset = isHex ? start : file.start(rowsBefore: start, count: 2, columns: columns)
            if self.offset > start { self.offset = start }
        }
        reload()
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    private func reload() {
        guard let file else { return }
        // A file can shrink under the view.
        offset = min(offset, lastStart)
        rows = isHex
            ? file.hexRows(from: offset, count: visibleRows, width: hexWidth)
            : file.rows(from: offset, count: visibleRows, columns: columns)
        let last = lastStart
        let shown = (rows.last?.next ?? offset) - offset
        scroller.isEnabled = last > 0
        scroller.knobProportion = CGFloat(max(Double(shown) / Double(max(file.size, 1)), 0.02))
        scroller.doubleValue = last > 0 ? Double(offset) / Double(last) : 0
        needsDisplay = true
        workspace?.viewer?.shownOffset = offset
    }

    private func move(by count: Int) {
        guard let file, count != 0 else { return }
        if isHex {
            offset += Int64(count * hexWidth)
        } else if count > 0 {
            offset = file.rows(from: offset, count: count + 1, columns: columns).last?.offset ?? offset
        } else {
            offset = file.start(rowsBefore: offset, count: -count, columns: columns)
        }
        offset = min(max(offset, 0), lastStart)
        reload()
    }

    private func jump(to fraction: Double) {
        guard let file else { return }
        let target = Int64(fraction * Double(lastStart))
        // The very end is exact. Snapping to a line start would fall short of a long last line.
        offset = fraction >= 1 ? lastStart : isHex ? target - target % Int64(hexWidth) : file.rowStart(near: target)
        reload()
    }

    @objc private func scrolled() {
        switch scroller.hitPart {
        case .decrementPage: move(by: -visibleRows)
        case .incrementPage: move(by: visibleRows)
        case .knob, .knobSlot: jump(to: scroller.doubleValue)
        default: break
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: Palette.ink]
        let selected = selectedRange
        for (index, row) in rows.enumerated() {
            let point = NSPoint(x: Self.inset, y: Self.inset + CGFloat(index) * Self.rowHeight)
            if let selected, selected.lowerBound < row.next, selected.upperBound > row.offset {
                drawBand(from: max(selected.lowerBound, row.offset), to: min(selected.upperBound, row.next), in: row, at: point,
                         color: NSColor.selectedTextBackgroundColor)
            }
            // A match is where the eye should go, so it's in the cursor's colour.
            if let hit, hit.offset >= row.offset, hit.offset < row.next {
                drawBand(from: hit.offset, to: hit.offset + Int64(hit.length), in: row, at: point, color: Palette.cursor.withAlphaComponent(0.35))
            }
            (row.text as NSString).draw(at: point, withAttributes: attributes)
        }
    }

    /// A band behind the bytes from `start` to `end` of one row, placed as the row draws them, so wide tabs line up.
    private func drawBand(from start: Int64, to end: Int64, in row: PagedFile.Row, at point: NSPoint, color: NSColor) {
        guard let file else { return }
        let column: Int
        let width: Int
        if isHex {
            let first = Int(start - row.offset)
            let last = Int(min(end, row.next) - row.offset) - 1
            column = 14 + first * 3 + first / 8
            width = max(14 + last * 3 + last / 8 + 2 - column, 1)
        } else {
            column = PagedFile.displayWidth(file, from: row.offset, to: start)
            // A selected line end has no width, so it shows as one space.
            width = max(PagedFile.displayWidth(file, from: start, to: min(end, row.next)), 1)
        }
        let rect = NSRect(x: point.x + CGFloat(column) * Self.charWidth - 1, y: point.y, width: CGFloat(width) * Self.charWidth + 2, height: Self.rowHeight - 3)
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
    }

    // MARK: Selection

    /// The selected bytes. In hex, the byte under each end counts.
    private var selectedRange: Range<Int64>? {
        guard let selection else { return nil }
        let (low, high) = (min(selection.anchor, selection.head), max(selection.anchor, selection.head))
        let upper = isHex ? min(high + 1, file?.size ?? high + 1) : high
        return low < upper ? low..<upper : nil
    }

    /// The byte under a point in the view.
    private func byte(at point: NSPoint) -> Int64? {
        guard let file, !rows.isEmpty else { return nil }
        let index = Int((point.y - Self.inset) / Self.rowHeight)
        if index >= rows.count { return isHex ? max(file.size - 1, 0) : rows[rows.count - 1].next }
        let row = rows[max(index, 0)]
        let column = max(Int((point.x - Self.inset) / Self.charWidth), 0)
        return isHex ? PagedFile.hexOffset(in: row, column: column, width: hexWidth) : file.offset(in: row, column: column)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // Dragging past the top or bottom scrolls, a row at a time.
        if point.y < 0 { move(by: -1) } else if point.y > bounds.height { move(by: 1) }
        guard let head = byte(at: point), let anchor = selection?.anchor else { return }
        selection = (anchor, head)
        needsDisplay = true
    }

    /// ⇧ with the arrows or Page keys moves the selection's end a row or a page at a time, scrolling to keep it in view.
    private func extend(by count: Int) {
        guard let file else { return }
        let head = selection?.head ?? rows.first?.offset ?? offset
        let anchor = selection?.anchor ?? head
        let next: Int64
        if isHex {
            next = min(max(head + Int64(count * hexWidth), 0), max(file.size - 1, 0))
        } else if count > 0 {
            let ahead = file.rows(from: head, count: count + 1, columns: columns)
            next = ahead.count == count + 1 ? ahead[count].offset : ahead.last?.next ?? head
        } else {
            next = file.start(rowsBefore: head, count: -count, columns: columns)
        }
        selection = (anchor, next)
        if let first = rows.first?.offset, next < first { move(by: count) }
        if let end = rows.last?.next, next >= end, count > 0 { move(by: count) }
        needsDisplay = true
    }

    override func selectAll(_ sender: Any?) {
        guard let file, file.size > 0 else { return }
        selection = (0, isHex ? file.size - 1 : file.size)
        needsDisplay = true
    }

    @objc func copy(_ sender: Any?) {
        guard let workspace else { return }
        guard let file, let range = selectedRange else { return workspace.say("Select some text first: drag across it, or ⇧ with the arrows.") }
        let copied = file.copyText(from: range.lowerBound, to: range.upperBound, hex: isHex)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(copied.text, forType: .string)
        workspace.say(copied.isCut ? "Copied the first 64 MB. Copy from the shell to take all of it." : "Copied \(FileSize.format(range.upperBound - range.lowerBound)).")
    }

    override func scrollWheel(with event: NSEvent) {
        wheel -= event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / Self.rowHeight : event.scrollingDeltaY
        let whole = Int(wheel)
        wheel -= CGFloat(whole)
        move(by: whole)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let at = byte(at: convert(event.locationInWindow, from: nil)) else { return }
        // ⇧-click extends from where the selection began, as in any text view.
        selection = event.modifierFlags.contains(.shift) ? (selection?.anchor ?? at, at) : (at, at)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.shift), [125, 126, 121, 116].contains(event.keyCode) {
            switch event.keyCode {
            case 125: extend(by: 1)
            case 126: extend(by: -1)
            case 121: extend(by: visibleRows)
            default: extend(by: -visibleRows)
            }
            return
        }
        // Esc lets go of a selection before it closes the viewer.
        if event.keyCode == 53, selectedRange != nil {
            selection = nil
            return needsDisplay = true
        }
        if workspace?.handleViewerKey(event) == true { return }
        switch event.keyCode {
        case 125: move(by: 1)
        case 126: move(by: -1)
        case 121, 49: move(by: visibleRows)
        case 116: move(by: -visibleRows)
        case 115: jump(to: 0)
        case 119: jump(to: 1)
        default:
            if !event.modifierFlags.isDisjoint(with: [.command, .control, .option]) {
                super.keyDown(with: event)
            }
        }
    }
}
