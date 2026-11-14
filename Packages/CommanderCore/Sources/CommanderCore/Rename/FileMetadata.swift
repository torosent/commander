import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What a photo or a song says about itself, for the rename tokens that use it.
public struct FileMetadata: Equatable, Sendable {
    public var taken: Date?
    public var artist: String?
    public var title: String?
    public var album: String?
    public var track: Int?

    public init(taken: Date? = nil, artist: String? = nil, title: String? = nil, album: String? = nil, track: Int? = nil) {
        self.taken = taken
        self.artist = artist
        self.title = title
        self.album = album
        self.track = track
    }

    /// Photos through ImageIO and sound or video through AVFoundation. Anything else has nothing to read.
    static func read(_ url: URL) async -> FileMetadata {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return FileMetadata() }
        if type.conforms(to: .image) { return FileMetadata(taken: photoDate(url)) }
        if type.conforms(to: .audiovisualContent) { return await tags(url) }
        return FileMetadata()
    }

    /// When the photo was taken, as the camera wrote it in its own local time.
    private static func photoDate(_ url: URL) -> Date? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = (exif[kCGImagePropertyExifDateTimeOriginal] ?? exif[kCGImagePropertyExifDateTimeDigitized]) as? String else { return nil }
        return exifFormat.date(from: text)
    }

    /// Made once and shared, as FileDates does.
    private nonisolated(unsafe) static let exifFormat = FileDates.formatter("yyyy:MM:dd HH:mm:ss")

    private static func tags(_ url: URL) async -> FileMetadata {
        guard let items = try? await AVURLAsset(url: url).load(.metadata) else { return FileMetadata() }
        func text(_ identifiers: AVMetadataIdentifier...) async -> String? {
            for identifier in identifiers {
                for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier) {
                    if let value = try? await item.load(.stringValue), !value.isEmpty { return value }
                }
            }
            return nil
        }
        var found = FileMetadata()
        found.artist = await text(.commonIdentifierArtist, .iTunesMetadataArtist, .id3MetadataLeadPerformer)
        found.title = await text(.commonIdentifierTitle, .iTunesMetadataSongName, .id3MetadataTitleDescription)
        found.album = await text(.commonIdentifierAlbumName, .iTunesMetadataAlbum, .id3MetadataAlbumTitle)
        // ID3 writes "3/12", and iTunes writes the number in the third and fourth bytes of its data.
        if let number = await text(.id3MetadataTrackNumber), let track = Int(number.split(separator: "/").first ?? "") {
            found.track = track
        } else if let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .iTunesMetadataTrackNumber).first,
                  let data = try? await item.load(.dataValue), data.count >= 4 {
            found.track = Int(data[data.startIndex + 2]) << 8 | Int(data[data.startIndex + 3])
        } else if let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .iTunesMetadataTrackNumber).first,
                  let number = try? await item.load(.numberValue) {
            found.track = number.intValue
        }
        if found.track == 0 { found.track = nil }
        return found
    }
}
