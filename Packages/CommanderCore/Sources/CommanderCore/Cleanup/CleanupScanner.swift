import Darwin
import Foundation

/// How sure a suggestion is that nothing is lost by trashing it.
public enum CleanupRisk: Sendable {
    /// A tool or the system makes it again when it's needed.
    case rebuilds
    /// Your own files, which may not come back. Never chosen for you.
    case yours
}

/// One thing the cleanup screen offers to trash.
public struct CleanupItem: Identifiable, Sendable, Equatable {
    public let entry: FileEntry
    public let group: String
    public let reason: String
    public let risk: CleanupRisk
    public let size: Int64

    public var id: URL { entry.url }
    public var url: URL { entry.url }
}

/// Finds what can go, and what takes the most room. It only reads: trashing is the job queue's.
public struct CleanupScanner: Sendable {
    /// Smaller than this isn't worth a row.
    static let minimum: Int64 = 1_000_000
    static let largestCount = 50

    public let home: URL
    public let control: JobControl

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, control: JobControl = JobControl()) {
        self.home = home
        self.control = control
    }

    // MARK: Suggestions

    private struct Rule: Sendable {
        let group: String
        let reason: String
        let risk: CleanupRisk
        let find: @Sendable (URL) -> [URL]
    }

    private static let rules: [Rule] = [
        Rule(group: "Caches", reason: "App cache. Apps make it again as needed.", risk: .rebuilds) { home in
            // Apple's own are in use by the system, and some are protected.
            children(of: home.appending(path: "Library/Caches")).filter { !$0.lastPathComponent.hasPrefix("com.apple.") }
                + children(of: home.appending(path: ".cache"))
                + [home.appending(path: ".npm/_cacache")]
        },
        Rule(group: "Caches", reason: "Xcode build products. Xcode builds them again.", risk: .rebuilds) { home in
            children(of: home.appending(path: "Library/Developer/Xcode/DerivedData"))
                + [home.appending(path: "Library/Developer/CoreSimulator/Caches")]
        },
        Rule(group: "Caches", reason: "Aerial wallpaper video. macOS downloads it again.", risk: .rebuilds) { home in
            children(of: home.appending(path: "Library/Application Support/com.apple.wallpaper/aerials"))
        },
        Rule(group: "Caches", reason: "Copilot logs and caches.", risk: .rebuilds) { home in
            children(of: home.appending(path: ".copilot/logs")) + children(of: home.appending(path: ".copilot/pkg/universal"))
                + [home.appending(path: ".github-copilot-cli/cache")]
        },
        Rule(group: "Old versions", reason: "An older version. The newest is kept.", risk: .rebuilds) { home in
            allButNewest(in: home.appending(path: ".copilot/pkg/darwin-arm64"))
                + allButNewest(in: home.appending(path: ".copilot/local-host/releases"))
        },
        Rule(group: "Old versions", reason: "Debug symbols for an older OS. Xcode copies them again from the device.", risk: .rebuilds) { home in
            ["iOS", "watchOS", "tvOS", "visionOS"].flatMap { allButNewest(in: home.appending(path: "Library/Developer/Xcode/\($0) DeviceSupport")) }
        },
        Rule(group: "Your files", reason: "Archived app build. A release can't be built again exactly.", risk: .yours) { home in
            children(of: home.appending(path: "Library/Developer/Xcode/Archives"))
        },
        Rule(group: "Your files", reason: "Installer. Download it again if you need it.", risk: .yours) { home in
            children(of: home.appending(path: "Downloads")).filter { ["dmg", "pkg", "ipk", "xip", "iso"].contains($0.pathExtension.lowercased()) }
        },
    ]

    /// Where project builds are looked for, and how deep.
    static let projectRoots = ["projects", "takehome", "Developer"]
    static let projectDepth = 4

    /// A build folder counts only beside the file that says what made it, so a folder that happens
    /// to share the name is never offered.
    private static let builds: [(name: String, marker: String, risk: CleanupRisk, reason: String)] = [
        ("node_modules", "../package.json", .rebuilds, "Packages. npm install gets them again."),
        (".next", "../package.json", .rebuilds, "Next.js build. It builds again."),
        (".venv", "pyvenv.cfg", .rebuilds, "Python environment. Make it again from the project's requirements."),
        ("venv", "pyvenv.cfg", .rebuilds, "Python environment. Make it again from the project's requirements."),
        (".build", "../Package.swift", .rebuilds, "Swift build. It builds again."),
        ("target", "../Cargo.toml", .rebuilds, "Rust build. It builds again."),
        // These names are also used for folders kept by hand.
        ("dist", "../package.json", .yours, "Build output. Check it isn't the only copy."),
        ("build", "../package.json", .yours, "Build output. Check it isn't the only copy."),
    ]

    /// Everything the rules find, largest first in each group. Nothing outside the home folder, and no links.
    public func suggestions() -> [CleanupItem] {
        var seen = Set<String>()
        var items: [CleanupItem] = []
        func add(_ url: URL, _ group: String, _ reason: String, _ risk: CleanupRisk) {
            guard !control.isCancelled, seen.insert(url.path).inserted, !Self.isLink(url) else { return }
            guard let size = Self.measure(url, control: control), size >= Self.minimum, let entry = LocalSource.entry(url) else { return }
            items.append(CleanupItem(entry: entry, group: group, reason: reason, risk: risk, size: size))
        }
        for rule in Self.rules {
            for url in rule.find(home) { add(url, rule.group, rule.reason, rule.risk) }
        }
        for (url, build) in projectBuilds() {
            add(url, build.risk == .rebuilds ? "Project builds" : "Your files", build.reason, build.risk)
        }
        let order = ["Caches", "Project builds", "Old versions", "Your files"]
        return items.sorted { ($0.group == $1.group) ? $0.size > $1.size : order.firstIndex(of: $0.group)! < order.firstIndex(of: $1.group)! }
    }

    private func projectBuilds() -> [(URL, (name: String, marker: String, risk: CleanupRisk, reason: String))] {
        var found: [(URL, (name: String, marker: String, risk: CleanupRisk, reason: String))] = []
        for root in Self.projectRoots.map({ home.appending(path: $0, directoryHint: .isDirectory) }) {
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey]) else { continue }
            for case let url as URL in walker {
                guard !control.isCancelled else { break }
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                guard values?.isDirectory == true, values?.isPackage != true else {
                    if values?.isDirectory == true { walker.skipDescendants() }
                    continue
                }
                if let build = Self.builds.first(where: { $0.name == url.lastPathComponent && FileNames.exists(url.appending(path: $0.marker).standardized) }) {
                    found.append((url, build))
                    walker.skipDescendants()
                } else if walker.level >= Self.projectDepth || url.lastPathComponent == ".git" {
                    walker.skipDescendants()
                }
            }
        }
        return found
    }

    // MARK: Largest

    /// The biggest files, and the deepest folders that are big on their own account,
    /// so a folder isn't listed just for holding one that is. Folders don't cross into other volumes.
    public func largest(in root: URL, floor: Int64 = 100_000_000) -> [CleanupItem] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isVolumeKey, .totalFileAllocatedSizeKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else { return [] }
        var folders: [String: Int64] = [:]
        var files: [(URL, Int64)] = []
        var total: Int64 = 0
        var going = true
        while going {
            going = autoreleasepool {
                guard !control.isCancelled, let url = walker.nextObject() as? URL else { return false }
                guard let values = try? url.resourceValues(forKeys: keys) else { return true }
                if values.isVolume == true || url.path == "/System" {
                    walker.skipDescendants()
                    return true
                }
                let size: Int64
                if values.isDirectory == true, values.isPackage != true {
                    return true
                } else if values.isPackage == true {
                    walker.skipDescendants()
                    size = Self.measure(url, control: control) ?? 0
                } else {
                    size = Int64(values.totalFileAllocatedSize ?? 0)
                }
                control.finishItem(settled: 0)
                files.append((url, size))
                total += size
                // By depth, because the walk may spell the root differently, as /private/var for /var.
                var folder = url.deletingLastPathComponent().path
                for _ in 1..<walker.level {
                    folders[folder, default: 0] += size
                    folder = (folder as NSString).deletingLastPathComponent
                }
                return true
            }
        }
        guard !control.isCancelled else { return [] }
        let threshold = max(floor, total / 50)
        let bigFiles = files.filter { $0.1 >= threshold }
        // A folder that's mostly one listed item says nothing more than that item, so it's left out.
        let listed = folders.filter { $0.value >= threshold }.map { ($0.key, $0.value) } + bigFiles.map { ($0.0.path, $0.1) }
        let explained = Set(listed.compactMap { path, size in
            let parent = (path as NSString).deletingLastPathComponent
            return folders[parent].map { size * 2 > $0 } == true ? parent : nil
        })
        let bigFolders = folders.filter { $0.value >= threshold && !explained.contains($0.key) }
            .map { (URL(filePath: $0.key, directoryHint: .isDirectory), $0.value) }
        return (bigFolders + bigFiles).sorted { $0.1 == $1.1 ? $0.0.path < $1.0.path : $0.1 > $1.1 }.prefix(Self.largestCount).compactMap { url, size in
            LocalSource.entry(url).map { CleanupItem(entry: $0, group: "Largest", reason: "", risk: .yours, size: size) }
        }
    }

    // MARK: Trash

    /// What's in the Trash now: the home folder's, and this user's on each other volume, which is where
    /// files trashed there go. Emptying it removes exactly these.
    public func trashContents(volumes: [URL] = []) -> [FileEntry] {
        let trashes = [home.appending(path: ".Trash", directoryHint: .isDirectory)] + volumes.filter { $0.path != "/" }.map {
            $0.appending(path: ".Trashes/\(getuid())", directoryHint: .isDirectory)
        }
        return trashes.flatMap { trash in
            let urls = (try? FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)) ?? []
            return urls.filter { $0.lastPathComponent != ".DS_Store" }.compactMap(LocalSource.entry)
        }
    }

    public func size(of entries: [FileEntry]) -> Int64 {
        entries.reduce(0) { $0 + (Self.measure($1.url, control: control) ?? 0) }
    }

    // MARK: Helpers

    /// Space on disk, which is what trashing gives back once the Trash is emptied. Links aren't followed.
    static func measure(_ url: URL, control: JobControl) -> Int64? {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        guard values.isDirectory == true, values.isSymbolicLink != true else { return Int64(values.totalFileAllocatedSize ?? 0) }
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return nil }
        var total: Int64 = 0
        for case let file as URL in walker {
            if control.isCancelled { return nil }
            total += Int64((try? file.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    static func isLink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    private static func children(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    /// Version folders, newest by number order, so 1.10 is newer than 1.9.
    private static func allButNewest(in folder: URL) -> [URL] {
        let all = children(of: folder).filter { $0.lastPathComponent != ".DS_Store" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return Array(all.dropLast())
    }
}
