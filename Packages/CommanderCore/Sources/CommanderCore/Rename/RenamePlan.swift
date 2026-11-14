import Foundation
import Observation

public enum CaseChange: String, CaseIterable, Identifiable, Sendable {
    case keep, lower, upper, title

    public var id: Self { self }
}

/// What the multi-rename screen's fields say.
public struct RenameOptions: Equatable, Sendable {
    public var name = "[N]-[YMD]"
    public var ext = "[E]"
    public var find = ""
    public var replacement = ""
    public var usesRegex = false
    public var caseChange = CaseChange.keep
    public var counterStart = 1
    public var counterStep = 1
    public var counterDigits = 2

    public init() {}

    /// True when a template reads a photo's or a song's own tags, which have to be read from each file first.
    var usesMetadata: Bool {
        (Token.parse(name) + Token.parse(ext)).contains(where: \.isMetadata)
    }
}

/// One file before and after.
public struct RenameRow: Identifiable, Sendable {
    public let entry: FileEntry
    public let name: String
    public let ext: String
    public var problem: String?
    /// A token with nothing to fill it, which leaves it empty. Unlike a problem, it doesn't stop the rename.
    public var warning: String?

    public var id: URL { entry.url }
    public var fileName: String { ext.isEmpty ? name : "\(name).\(ext)" }
    public var isChanged: Bool { fileName != entry.fileName }
}

/// A piece of a name template.
private enum Token {
    case literal(String)
    case name(from: Int?, to: Int?)
    case ext, counter, date
    case photoDate, artist, title, album, track

    var isMetadata: Bool {
        switch self {
        case .photoDate, .artist, .title, .album, .track: true
        default: false
        }
    }

    static func parse(_ template: String) -> [Token] {
        var tokens: [Token] = []
        var rest = template[...]
        while let match = rest.firstMatch(of: /\[N(?:(\d+)(?:-(\d+))?)?\]|\[E\]|\[C\]|\[YMD\]|\[EXIF\]|\[Artist\]|\[Title\]|\[Album\]|\[Track\]/) {
            if match.range.lowerBound > rest.startIndex {
                tokens.append(.literal(String(rest[..<match.range.lowerBound])))
            }
            switch match.output.0 {
            case "[E]": tokens.append(.ext)
            case "[C]": tokens.append(.counter)
            case "[YMD]": tokens.append(.date)
            case "[EXIF]": tokens.append(.photoDate)
            case "[Artist]": tokens.append(.artist)
            case "[Title]": tokens.append(.title)
            case "[Album]": tokens.append(.album)
            case "[Track]": tokens.append(.track)
            default: tokens.append(.name(from: match.output.1.flatMap { Int($0) }, to: match.output.2.flatMap { Int($0) }))
            }
            rest = rest[match.range.upperBound...]
        }
        if !rest.isEmpty { tokens.append(.literal(String(rest))) }
        return tokens
    }
}

public enum RenamePlan {
    /// Every file's new name and anything wrong with it. `taken` holds the keys of names in the
    /// folder that aren't in the set, so `a→b` with `b→a` is fine and hitting a bystander isn't.
    /// `metadata` holds what each file's own tags say, for the tokens that use them. A file not in it hasn't been read yet.
    public static func rows(
        _ files: [FileEntry], _ options: RenameOptions, taken: Set<String>, caseSensitive: Bool = false, metadata: [URL: FileMetadata] = [:]
    ) -> [RenameRow] {
        let name = Token.parse(options.name)
        let ext = Token.parse(options.ext)
        let regex = options.usesRegex && !options.find.isEmpty ? try? NSRegularExpression(pattern: options.find) : nil
        let badRegex = options.usesRegex && !options.find.isEmpty && regex == nil

        var rows = files.enumerated().map { index, file -> RenameRow in
            let counter = options.counterStart + index * options.counterStep
            var missing: [String] = []
            func fill(_ tokens: [Token]) -> String {
                tokens.map { token in
                    guard token.isMetadata else { return text(of: token, in: file, counter: counter, digits: options.counterDigits) }
                    guard let tags = metadata[file.url] else {
                        missing.append("Reading…")
                        return ""
                    }
                    guard let value = tag(token, in: tags) else {
                        missing.append(Self.missing(token))
                        return ""
                    }
                    // A tag can hold characters a name can't.
                    return value.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                }.joined()
            }
            var newName = fill(name)
            if let regex {
                let whole = NSRange(newName.startIndex..., in: newName)
                newName = regex.stringByReplacingMatches(in: newName, range: whole, withTemplate: options.replacement)
            } else if !options.find.isEmpty, !badRegex {
                // A plain replacement, so a $ in it means a dollar sign.
                newName = newName.replacingOccurrences(of: options.find, with: options.replacement)
            }
            newName = changeCase(newName, options.caseChange)
            var row = RenameRow(entry: file, name: newName, ext: fill(ext))
            let seen = NSOrderedSet(array: missing).array.compactMap { $0 as? String }
            row.warning = seen.isEmpty ? nil : seen.joined(separator: " ")
            if badRegex {
                row.problem = "The search pattern isn't valid."
            } else if newName.isEmpty {
                row.problem = "A name is empty."
            } else if row.isChanged {
                // Only new names are judged, so a file staying as it is can't hold up the rest.
                row.problem = FileNames.problem(with: row.fileName)
            }
            return row
        }

        var uses: [String: Int] = [:]
        for row in rows { uses[key(row.fileName, caseSensitive: caseSensitive), default: 0] += 1 }
        for index in rows.indices where rows[index].problem == nil {
            let key = key(rows[index].fileName, caseSensitive: caseSensitive)
            if uses[key, default: 0] > 1 {
                rows[index].problem = "Two files would get the same name. Add [C] to number them."
            } else if rows[index].isChanged, taken.contains(key) {
                rows[index].problem = "That name is already in this folder."
            }
        }
        return rows
    }

    /// What makes two names the same name on this volume.
    static func key(_ name: String, caseSensitive: Bool) -> String {
        caseSensitive ? name.precomposedStringWithCanonicalMapping : FileNames.key(name: name)
    }

    private static func text(of token: Token, in file: FileEntry, counter: Int, digits: Int) -> String {
        switch token {
        case .literal(let text): return text
        case .ext: return file.ext
        case .counter:
            let number = String(abs(counter))
            return (counter < 0 ? "-" : "") + String(repeating: "0", count: max(digits - number.count, 0)) + number
        case .date:
            return file.modified.map(ymd) ?? ""
        case .photoDate, .artist, .title, .album, .track:
            return ""
        case .name(let from, let to):
            guard let from else { return file.name }
            return String(Array(file.name).dropFirst(max(from - 1, 0)).prefix(max((to ?? from) - max(from - 1, 0), 0)))
        }
    }

    private static func tag(_ token: Token, in tags: FileMetadata) -> String? {
        switch token {
        case .photoDate: tags.taken.map(ymd)
        case .artist: tags.artist
        case .title: tags.title
        case .album: tags.album
        // Two digits, so tracks sort in order by name.
        case .track: tags.track.map { String(format: "%02d", $0) }
        default: nil
        }
    }

    private static func missing(_ token: Token) -> String {
        switch token {
        case .photoDate: "No date taken in this file."
        case .artist: "No artist in this file."
        case .title: "No title in this file."
        case .album: "No album in this file."
        default: "No track number in this file."
        }
    }

    /// The local date, as the Modified column shows it.
    private static func ymd(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func changeCase(_ name: String, _ change: CaseChange) -> String {
        switch change {
        case .keep: return name
        case .lower: return name.lowercased()
        case .upper: return name.uppercased()
        case .title:
            // Only first letters change, so ALL-CAPS words stay as they are.
            var result = ""
            var atStart = true
            for character in name {
                result += atStart ? character.uppercased() : String(character)
                atStart = !(character.isLetter || character.isNumber)
            }
            return result
        }
    }
}

/// The multi-rename screen's state, from opening it until it's run or cancelled.
@MainActor
@Observable
public final class RenameSession {
    public let panel: Panel
    public let folder: URL
    public let files: [FileEntry]
    public var options = RenameOptions() {
        didSet { if options != oldValue { rebuild() } }
    }
    public private(set) var rows: [RenameRow] = []
    public private(set) var firstProblem: RenameRow?
    public private(set) var problemCount = 0
    public private(set) var changedCount = 0
    public private(set) var warningCount = 0
    /// True while photo or song tags are being read for the tokens that use them.
    public private(set) var isReadingTags = false

    @ObservationIgnored private let taken: Set<String>
    @ObservationIgnored private let caseSensitive: Bool
    /// Read once per file and kept, so typing stays live however many files there are.
    @ObservationIgnored private var metadata: [URL: FileMetadata] = [:]
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// Whether the template reads tags, worked out once per change rather than on every look at `canRun`.
    @ObservationIgnored private var usesTags = false

    init(panel: Panel, files: [FileEntry]) {
        self.panel = panel
        folder = panel.location
        self.files = files
        // From the disk rather than the rows, because a hidden file can hold a name too.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: panel.location.path)) ?? []
        let volume = try? panel.location.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        let isCaseSensitive = volume?.volumeSupportsCaseSensitiveNames ?? false
        caseSensitive = isCaseSensitive
        let own = Set(files.map { RenamePlan.key($0.fileName, caseSensitive: isCaseSensitive) })
        taken = Set(names.map { RenamePlan.key($0, caseSensitive: isCaseSensitive) }).subtracting(own)
        rebuild()
    }

    private func rebuild() {
        usesTags = options.usesMetadata
        if usesTags, reading == nil, metadata.count < files.count { readTags() }
        rows = RenamePlan.rows(files, options, taken: taken, caseSensitive: caseSensitive, metadata: metadata)
        firstProblem = rows.first { $0.problem != nil }
        problemCount = rows.count { $0.problem != nil }
        changedCount = rows.count { $0.isChanged && $0.problem == nil }
        warningCount = rows.count { $0.warning != nil }
    }

    /// Every file, not only those on screen, because two new names can only be checked against each other once
    /// both are known. They arrive in batches, so the rows fill in as they go.
    private func readTags() {
        isReadingTags = true
        let urls = files.map(\.url).filter { metadata[$0] == nil }
        reading = Task {
            for start in stride(from: 0, to: urls.count, by: 32) {
                let batch = urls[start..<min(start + 32, urls.count)]
                let found = await withTaskGroup(of: (URL, FileMetadata).self) { group in
                    for url in batch { group.addTask { (url, await FileMetadata.read(url)) } }
                    var found: [URL: FileMetadata] = [:]
                    for await (url, tags) in group { found[url] = tags }
                    return found
                }
                guard !Task.isCancelled else { return }
                metadata.merge(found) { $1 }
                rebuild()
            }
            isReadingTags = false
            rebuild()
        }
    }

    /// Waits for tags to be read. Used by tests.
    public func tagsRead() async {
        await reading?.value
    }

    func stop() {
        reading?.cancel()
    }

    /// Waits for tags only while the template uses them.
    public var canRun: Bool { problemCount == 0 && changedCount > 0 && !(isReadingTags && usesTags) }

    /// The renames as a plan the job queue can run, leaving out files that don't change.
    var preview: OperationPreview {
        let items = rows.filter(\.isChanged).map {
            PlannedItem(source: $0.entry, target: folder.appending(path: $0.fileName), existing: nil)
        }
        return OperationPreview(kind: .rename, folder: folder, items: items, alreadyThere: 0)
    }
}
