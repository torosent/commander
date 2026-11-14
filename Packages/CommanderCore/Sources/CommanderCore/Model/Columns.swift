import Foundation
import os
import UniformTypeIdentifiers

/// A column that can be shown besides Name, Ext, Size and Modified. Both panels share them, as they share one grid.
public enum ExtraColumn: String, CaseIterable, Codable, Sendable {
    case created, kind, permissions

    public var title: String {
        switch self {
        case .created: "Created"
        case .kind: "Kind"
        case .permissions: "Permissions"
        }
    }

    public var sortKey: FileSort.Key {
        switch self {
        case .created: .created
        case .kind: .kind
        case .permissions: .permissions
        }
    }

    init?(_ key: FileSort.Key) {
        guard let column = Self.allCases.first(where: { $0.sortKey == key }) else { return nil }
        self = column
    }

    /// What a listing has to read for it. Kind comes from the extension, so it needs nothing.
    var details: ListingDetails {
        switch self {
        case .created: .created
        case .kind: []
        case .permissions: .permissions
        }
    }
}

/// Values a listing reads only when a column or a sort needs them, so a big folder lists as fast as ever.
public struct ListingDetails: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let created = ListingDetails(rawValue: 1)
    public static let permissions = ListingDetails(rawValue: 2)
}

/// What the Kind column says. Taken from the extension alone and remembered, so neither listing nor sorting reads a file for it.
enum FileKinds {
    private static let known = OSAllocatedUnfairLock(initialState: [String: String]())

    static func kind(of entry: FileEntry) -> String {
        if entry.isParent { return "" }
        // Finder's word for a link, whatever it points at.
        if entry.isSymlink { return "Alias" }
        if entry.opensAsFolder { return "Folder" }
        let ext = entry.ext.lowercased()
        if let kind = known.withLock({ $0[ext] }) { return kind }
        // The last part only, so `tar.gz` reads as what `gz` is.
        let last = ext.split(separator: ".").last.map(String.init) ?? ""
        let kind = last.isEmpty ? "Document" : UTType(filenameExtension: last)?.localizedDescription ?? "\(last.uppercased()) File"
        known.withLock { $0[ext] = kind }
        return kind
    }
}
