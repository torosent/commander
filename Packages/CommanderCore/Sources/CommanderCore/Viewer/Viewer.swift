import Foundation
import Observation
import UniformTypeIdentifiers

/// What's shown in the panel opposite the active one. It follows the cursor until closed.
@MainActor
@Observable
public final class Viewer {
    public enum Mode: Sendable {
        case text, hex, quickLook
    }

    public private(set) var url: URL?
    public private(set) var title = "Viewer"
    public private(set) var file: PagedFile?
    public private(set) var mode = Mode.text
    public private(set) var notice: String?
    public private(set) var modified: Date?
    /// The find field under the header, while it's open.
    public private(set) var isSearchOpen = false
    public var searchText = ""
    /// Where the last match starts, which the view scrolls to and marks.
    public private(set) var hit: Int64?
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
        guard let entry, !entry.isParent, !entry.isDirectory else {
            return clear(title: entry.map(\.fileName) ?? "Viewer", notice: "Move the cursor to a file to view it.")
        }
        let (url, name, modified) = (entry.url, entry.fileName, entry.modified)
        // There's nothing on disk to read until it's unpacked, so a temporary copy is shown instead.
        if ArchivePath.split(entry.url)?.inner.isEmpty == false {
            stopOpening()
            openingNotice = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                self?.title = name
                self?.notice = "Unpacking…"
            }
            opening = Task { [weak self] in
                let local = await ArchivePeek.shared.local(entry)
                guard !Task.isCancelled, let self else { return }
                switch local {
                case .success(let copy):
                    let opened = await withCheckedContinuation { (done: CheckedContinuation<Opened, Never>) in
                        DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: Self.open(copy)) }
                    }
                    guard !Task.isCancelled else { return }
                    show(copy, opened, title: name, modified: modified)
                case .failure(let failure):
                    clear(title: name, notice: failure.message)
                }
            }
            return
        }
        // Off the main thread, because a sleeping drive can take seconds to answer. What's on show stays
        // for a moment, as blanking the panel for each file passed would flicker.
        stopOpening()
        openingNotice = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            // Only over what's there, so a slow reload still keeps the view the user chose.
            self?.title = name
            self?.notice = "Opening…"
        }
        opening = Task { [weak self] in
            // On a GCD thread, because a stuck open would hold one of the few that Swift's tasks share.
            let opened = await withCheckedContinuation { (done: CheckedContinuation<Opened, Never>) in
                DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: Self.open(url)) }
            }
            guard !Task.isCancelled else { return }
            self?.show(url, opened, title: name, modified: modified)
        }
    }

    /// Waits for the file being opened, if there is one.
    public func loaded() async {
        await opening?.value
    }

    /// Shows a file that isn't the cursor's, such as a command's output, until the cursor next moves.
    public func pin(_ url: URL, title: String, cursor: FileEntry?) {
        followed = cursor
        isPinned = true
        // At once, because the caller removes the file's name as soon as this returns.
        show(url, Self.open(url), title: title, modified: nil)
    }

    private typealias Opened = Result<(file: PagedFile, size: Int64, looksBinary: Bool), ViewerError>

    private nonisolated static func open(_ url: URL) -> Opened {
        do throws(ViewerError) {
            let file = try PagedFile(url)
            return .success((file, file.size, file.looksBinary))
        } catch {
            return .failure(error)
        }
    }

    private func show(_ url: URL, _ opened: Opened, title: String, modified: Date?) {
        // Reloading the same file keeps the view the user chose.
        let kept = self.url == url ? mode : nil
        clear(title: title, notice: nil)
        self.url = url
        self.modified = modified
        switch opened {
        case .success(let opened):
            file = opened.file
            if Self.isMedia(url) {
                mode = kept ?? .quickLook
            } else if opened.size == 0 {
                notice = "This file is empty."
            } else {
                mode = kept ?? (opened.looksBinary ? .hex : .text)
            }
        case .failure(let error):
            notice = error == .notDownloaded ? "This file hasn't been downloaded yet." : "This file can't be read."
        }
    }

    private func stopOpening() {
        opening?.cancel()
        openingNotice?.cancel()
        opening = nil
    }

    private func clear(title: String, notice: String?) {
        stopOpening()
        searching?.cancel()
        hit = nil
        if isSearchOpen { searchNotice = nil }
        shownOffset = 0
        self.title = title
        self.notice = notice
        url = nil
        file = nil
        modified = nil
        mode = .text
    }

    // MARK: Search

    public func openSearch() {
        guard file != nil else { return }
        isSearchOpen = true
        searchFocusTick += 1
    }

    public func closeSearch() {
        searching?.cancel()
        isSearchOpen = false
        hit = nil
        searchNotice = nil
    }

    /// The next match after the last one, or after the top of the view if there's none yet.
    public func findNext(backward: Bool = false) {
        guard let file, !searchText.isEmpty else { return }
        if !isSearchOpen { isSearchOpen = true }
        let text = searchText
        let from = hit.map { backward ? $0 : $0 + 1 } ?? shownOffset
        searching?.cancel()
        searchNotice = "Searching…"
        searching = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { file.find(text, from: from, backward: backward, isCancelled: { Task.isCancelled }) }.value
            guard !Task.isCancelled, let self else { return }
            if let found {
                let wrapped = backward ? found >= from : found < from
                hit = found
                hitTick += 1
                searchNotice = wrapped ? "Went round to the \(backward ? "end" : "start")." : nil
            } else {
                searchNotice = "Not found."
            }
        }
    }

    /// Waits for a search. Used by tests.
    public func searched() async {
        await searching?.value
    }

    public func toggleHex() {
        guard let file, file.size > 0 else { return }
        if mode == .hex {
            mode = url.map(Self.isMedia) == true ? .quickLook : .text
        } else {
            mode = .hex
        }
    }

    /// Media is better seen than read, so these go to Quick Look.
    private static func isMedia(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return [UTType.image, .pdf, .audiovisualContent].contains { type.conforms(to: $0) }
    }
}
