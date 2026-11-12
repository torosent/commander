import Foundation

/// Temporary copies of files inside archives, so the viewer and Quick Look can show them without the
/// file being copied out first. The last few are kept, because the cursor often comes back, and older
/// ones are removed.
@MainActor
public final class ArchivePeek {
    public static let shared = ArchivePeek()
    /// Larger than this isn't unpacked just because the cursor passed over it.
    public static let limit: Int64 = 256 * 1024 * 1024
    private static let kept = 8

    private var copies: [(key: String, url: URL)] = []
    private var unpacking: [String: Task<Result<URL, PeekFailure>, Never>] = [:]
    /// How many callers wait on each unpacking, which stops only when the last of them gives up.
    private var waiters: [String: Int] = [:]
    private var givenUp: [String: Int] = [:]

    public struct PeekFailure: Error, Sendable {
        public let message: String
    }

    /// Changes when the archive does, so an edited archive isn't shown from an old copy.
    private static func key(_ entry: FileEntry) -> String? {
        guard let place = ArchivePath.split(entry.url), !place.inner.isEmpty else { return nil }
        let stamp = (try? place.archive.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(place.archive.path)\u{0}\(place.inner.joined(separator: "/"))\u{0}\(stamp)"
    }

    public func cached(_ entry: FileEntry) -> URL? {
        guard let key = Self.key(entry) else { return nil }
        return copies.first { $0.key == key }?.url
    }

    /// Unpacks one file, or hands back the copy already made. Cancelling the caller stops the unpacking.
    public func local(_ entry: FileEntry) async -> Result<URL, PeekFailure> {
        guard let key = Self.key(entry), let place = ArchivePath.split(entry.url) else {
            return .failure(PeekFailure(message: "That isn't a file inside an archive."))
        }
        if let hit = copies.first(where: { $0.key == key }) { return .success(hit.url) }
        guard !entry.isDirectory else { return .failure(PeekFailure(message: "Open the folder to see what's in it.")) }
        if let size = entry.size, size > Self.limit {
            return .failure(PeekFailure(message: "This file is \(FileSize.format(size)), too large to view inside the archive. Copy it out first."))
        }
        let task = unpacking[key] ?? Task.detached(priority: .userInitiated) { () -> Result<URL, PeekFailure> in
            let folder = FileManager.default.temporaryDirectory.appending(path: "commander-peek-\(UUID().uuidString)", directoryHint: .isDirectory)
            let target = folder.appending(path: entry.fileName)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                return .failure(PeekFailure(message: error.localizedDescription))
            }
            let control = JobControl()
            return await withTaskCancellationHandler {
                do throws(OperationError) {
                    _ = try ArchiveExtractor(control: control).extract(place.archive, inner: place.inner, to: target, conflict: .skip)
                    return .success(target)
                } catch {
                    try? FileManager.default.removeItem(at: folder)
                    return .failure(PeekFailure(message: error.message))
                }
            } onCancel: {
                control.cancel()
            }
        }
        unpacking[key] = task
        waiters[key, default: 0] += 1
        let result = await withTaskCancellationHandler { await task.value } onCancel: {
            Task { @MainActor in self.gaveUp(key, task) }
        }
        waiters[key] = nil
        givenUp[key] = nil
        unpacking[key] = nil
        if case .success(let url) = result, !copies.contains(where: { $0.key == key }) {
            copies.append((key, url))
            while copies.count > Self.kept {
                try? FileManager.default.removeItem(at: copies.removeFirst().url.deletingLastPathComponent())
            }
        }
        return result
    }

    private func gaveUp(_ key: String, _ task: Task<Result<URL, PeekFailure>, Never>) {
        givenUp[key, default: 0] += 1
        if givenUp[key, default: 0] >= waiters[key, default: 0] { task.cancel() }
    }

    /// Removes every copy, when the app quits.
    public func clear() {
        for copy in copies { try? FileManager.default.removeItem(at: copy.url.deletingLastPathComponent()) }
        copies = []
    }
}
