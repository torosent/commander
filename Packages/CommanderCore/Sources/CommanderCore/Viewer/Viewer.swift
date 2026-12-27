import Darwin
import Foundation
import Observation
import UniformTypeIdentifiers

/// What's shown in the panel opposite the active one. It follows the cursor until closed.
@MainActor
@Observable
public final class Viewer {
    public enum Mode: Sendable {
        case text, hex, quickLook, preview
    }

    public private(set) var url: URL?
    public private(set) var title = "Viewer"
    public private(set) var file: PagedFile?
    public private(set) var mode = Mode.text
    public private(set) var preview: ViewerPreview?
    public private(set) var previewNotice: String?
    private var beforeHex = Mode.text
    public var canFind: Bool { file != nil && notice == nil && mode != .quickLook }
    public var canToggleHex: Bool { file != nil && notice == nil }
    public var canFindNext: Bool { canFind && !searchText.isEmpty }
    public var canTogglePreview: Bool { preview != nil && notice == nil }
    public var regularMode: Mode { mode == .hex ? beforeHex : mode }
    public private(set) var notice: String?
    public private(set) var modified: Date?
    /// The find field under the header, while it's open.
    public private(set) var isSearchOpen = false
    public var searchText = "" {
        didSet { if oldValue != searchText { resetMatch(keepPosition: true) } }
    }
    /// Byte offsets for paged files, UTF-16 ranges for rich text.
    public private(set) var hit: Int64?
    public private(set) var previewHit: NSRange?
    /// Bumped for each match, so finding the same place again still scrolls there.
    public private(set) var hitTick = 0
    public private(set) var searchNotice: String?
    /// Bumped to give the find field focus.
    public private(set) var searchFocusTick = 0
    /// Where the view starts, kept up to date by the view, so a search begins from what's on screen.
    @ObservationIgnored public var shownOffset: Int64 = 0
    @ObservationIgnored private var searching: Task<Void, Never>?
    @ObservationIgnored private var followed: FileEntry?
    @ObservationIgnored private var isPinned = false
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var openingNotice: Task<Void, Never>?

    public init() {}

    /// Shows the cursor's file. The entry changes when the file does, so a saved file reloads.
    public func follow(_ entry: FileEntry?) {
        if isPinned, entry?.url == followed?.url { return }
        guard entry != followed || (url == nil && notice == nil && opening == nil) else { return }
        followed = entry
        isPinned = false
        stopOpening()
        guard let entry, !entry.isParent, !entry.isDirectory || entry.isViewerDocumentPackage else {
            return clear(title: entry.map(\.fileName) ?? "Viewer", notice: "Move the cursor to a file to view it.")
        }
        guard entry.cloud != .inCloud, entry.cloud != .downloading else {
            return clear(title: entry.fileName, notice: "This file hasn't been downloaded yet.")
        }
        let (url, name, modified) = (entry.url, entry.fileName, entry.modified)
        let archived = ArchivePath.split(url)?.inner.isEmpty == false
        // Off the main thread, because a sleeping drive can take seconds to answer. What's on show stays
        // for a moment, as blanking the panel for each file passed would flicker.
        openingNotice = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            // A reload keeps what's on show until it's ready, so saving a file doesn't lose the place in it.
            guard !Task.isCancelled, let self, self.url != url else { return }
            title = name
            notice = archived ? "Unpacking…" : "Opening…"
        }
        opening = Task { [weak self] in
            let local: URL
            if archived {
                let result = await ArchivePeek.shared.local(entry)
                guard !Task.isCancelled else { return }
                switch result {
                case .success(let copy): local = copy
                case .failure(let failure):
                    self?.clear(title: name, notice: failure.message)
                    return
                }
            } else {
                local = url
            }
            // On a GCD thread, because a stuck open would hold one of the few that Swift's tasks share.
            let opened = await withCheckedContinuation { (done: CheckedContinuation<Opened, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    done.resume(returning: Self.open(local, package: entry.isViewerDocumentPackage))
                }
            }
            guard !Task.isCancelled else { return }
            var showingSource = false
            var preview: ViewerPreview?
            var fallback: String?
            if case .success(let item) = opened, let file = item.file, item.mode == .text {
                let ext = entry.ext.lowercased()
                // Large Markdown documents can take seconds to parse. Make the source usable immediately.
                if ViewerPreview.isMarkdown(ext), item.size > 256 * 1024, item.size <= ViewerPreview.inputLimit,
                   self?.url != local {
                    self?.show(local, opened, title: name, modified: modified)
                    showingSource = true
                }
                do throws(ViewerPreview.Failure) {
                    preview = try await ViewerPreview.make(file: file, size: item.size, ext: ext)
                } catch {
                    fallback = error.message
                }
            }
            guard !Task.isCancelled, let self else { return }
            if showingSource {
                self.preview = preview
                previewNotice = fallback
                if preview != nil, mode == .text, !isSearchOpen, shownOffset == 0 { mode = .preview }
            } else {
                show(local, opened, title: name, modified: modified, preview: preview, fallback: fallback)
            }
        }
    }

    /// Waits for the file being opened, if there is one.
    public func loaded() async {
        await opening?.value
    }

    /// Shows a file that isn't the cursor's, such as a command's output, until the cursor next moves.
    public func pin(_ url: URL, title: String, cursor: FileEntry?) {
        stopOpening()
        followed = cursor
        isPinned = true
        // At once, because the caller removes the file's name as soon as this returns.
        show(url, Self.open(url), title: title, modified: nil)
    }

    private typealias Opened = Result<(file: PagedFile?, size: Int64, mode: Mode), ViewerError>

    private nonisolated static func open(_ url: URL, package: Bool = false) -> Opened {
        if package {
            var info = stat()
            guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return .failure(.notAFile) }
            guard !FileFinder.isPlaceholder(info) else { return .failure(.notDownloaded) }
            return .success((nil, 0, .quickLook))
        }
        do throws(ViewerError) {
            let file = try PagedFile(url)
            let binary = file.looksBinary
            let mode: Mode = usesQuickLook(url, binary: binary) ? .quickLook : (binary ? .hex : .text)
            return .success((file, file.size, mode))
        } catch {
            return .failure(error)
        }
    }

    private func show(_ url: URL, _ opened: Opened, title: String, modified: Date?,
                      preview: ViewerPreview? = nil, fallback: String? = nil) {
        // Reloading the same file keeps the view the user chose.
        let kept = self.url == url ? mode : nil
        let previous = beforeHex
        let hadPreview = self.preview != nil
        clear(title: title, notice: nil)
        self.url = url
        self.modified = modified
        switch opened {
        case .success(let opened):
            file = opened.file
            self.preview = preview
            previewNotice = fallback
            if file != nil, opened.size == 0 {
                notice = "This file is empty."
                return
            }
            let preferred = preview == nil ? opened.mode : .preview
            beforeHex = preferred == .hex ? .text : preferred
            if kept == .hex, file != nil {
                mode = .hex
                if previous == .text, preview != nil { beforeHex = .text }
            } else if kept == .text, file != nil, opened.mode != .quickLook, hadPreview || preview == nil {
                mode = .text
            } else {
                mode = preferred
            }
            if !canFind { closeSearch() }
        case .failure(let error):
            notice = error == .notDownloaded ? "This file hasn't been downloaded yet." : "This file can't be read."
        }
    }

    func stopOpening() {
        opening?.cancel()
        openingNotice?.cancel()
        opening = nil
    }

    private func clear(title: String, notice: String?) {
        openingNotice?.cancel()
        resetMatch()
        self.title = title
        self.notice = notice
        url = nil
        file = nil
        preview = nil
        previewNotice = nil
        modified = nil
        mode = .text
    }

    // MARK: Search

    public func openSearch() {
        guard canFind else { return }
        isSearchOpen = true
        searchFocusTick += 1
    }

    public func closeSearch() {
        isSearchOpen = false
        resetMatch(keepPosition: true)
    }

    private func resetMatch(keepPosition: Bool = false) {
        searching?.cancel()
        if hit != nil || previewHit != nil { hitTick += 1 }
        hit = nil
        previewHit = nil
        searchNotice = nil
        if !keepPosition { shownOffset = 0 }
    }

    /// The next match after the last one, or after the top of the view if there's none yet.
    public func findNext(backward: Bool = false) {
        guard canFind, let file, !searchText.isEmpty else { return }
        if !isSearchOpen { isSearchOpen = true }
        let text = searchText
        let rendered = mode == .preview ? preview : nil
        let last = previewHit.map { Int64($0.location) } ?? hit
        let from = last.map { backward ? $0 : $0 + 1 } ?? shownOffset
        searching?.cancel()
        searchNotice = "Searching…"
        searching = Task { [weak self] in
            let match = await Self.find(text, in: file, rendered: rendered, from: from, backward: backward)
            guard !Task.isCancelled, let self else { return }
            hitTick += 1
            previewHit = rendered == nil ? nil : match
            hit = rendered == nil ? match.map { Int64($0.location) } : nil
            if let match {
                let found = Int64(match.location)
                let wrapped = backward ? found >= from : found < from
                searchNotice = wrapped ? "Went round to the \(backward ? "end" : "start")." : nil
            } else {
                searchNotice = "Not found."
            }
        }
    }

    @concurrent
    private static func find(_ text: String, in file: PagedFile, rendered: ViewerPreview?, from: Int64, backward: Bool) async -> NSRange? {
        if let rendered { return rendered.find(text, from: from, backward: backward) }
        return file.find(text, from: from, backward: backward, isCancelled: { Task.isCancelled })
            .map { NSRange(location: Int($0), length: text.utf8.count) }
    }

    /// Waits for a search. Used by tests.
    public func searched() async {
        await searching?.value
    }

    public func toggleHex() {
        guard canToggleHex else { return }
        resetMatch()
        if mode == .hex {
            mode = beforeHex
            if !canFind { closeSearch() }
        } else {
            beforeHex = mode
            mode = .hex
        }
    }

    public func togglePreview() {
        guard canTogglePreview else { return }
        resetMatch()
        mode = mode == .preview ? .text : .preview
    }

    public func showSource() {
        guard canTogglePreview else { return }
        resetMatch()
        mode = .text
    }

    private nonisolated static func usesQuickLook(_ url: URL, binary: Bool) -> Bool {
        switch url.pathExtension.lowercased() {
        case "rtf": return true
        // A text file named server.key is not a Keynote presentation, and .ts is TypeScript as well as video.
        case "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "ts": return binary
        default: break
        }
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return [UTType.image, .pdf, .audiovisualContent].contains { type.conforms(to: $0) }
    }
}

extension FileEntry {
    public var isViewerDocumentPackage: Bool {
        isDirectory && isPackage && ["pages", "numbers", "key"].contains(ext.lowercased())
    }
}
