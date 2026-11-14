import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CommanderCore

/// A 4×4 JPEG, with the date a camera would write if one is given.
private func photo(_ url: URL, taken: String?) throws {
    let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    let properties: [CFString: Any] = taken.map { [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: $0]] } ?? [:]
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
}

/// An MP3 of silence behind an ID3v2.3 tag, which is how most songs carry theirs.
private func song(_ url: URL, _ tags: [(String, String)]) throws {
    let frames = tags.reduce(Data()) { data, tag in
        let body = Data([0]) + Data(tag.1.utf8)
        let size = UInt32(body.count)
        return data + Data(tag.0.utf8) + Data([UInt8(size >> 24), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF), 0, 0]) + body
    }
    let size = frames.count
    var data = Data("ID3".utf8) + Data([3, 0, 0, UInt8(size >> 21 & 0x7F), UInt8(size >> 14 & 0x7F), UInt8(size >> 7 & 0x7F), UInt8(size & 0x7F)]) + frames
    // MPEG-1 Layer III frames at 128 kbps and 44.1 kHz.
    for _ in 0..<40 { data += Data([0xFF, 0xFB, 0x90, 0x64]) + Data(count: 413) }
    try data.write(to: url)
}

@MainActor
@Suite struct MetadataTokenTests {
    private func session(_ temp: TempFolder, _ names: [String]) async throws -> RenameSession {
        let folder = temp.url.appending(path: "a")
        let app = Workspace(left: folder, right: try temp.folder("b"))
        await app.active.loaded()
        app.active.refresh()
        await app.active.loaded()
        for name in names {
            guard let row = app.active.rows.firstIndex(where: { $0.fileName == name }) else { continue }
            app.active.setCursor(row)
            app.active.toggleMark(advancing: false)
        }
        app.beginRename()
        return try #require(app.renameSession)
    }

    @Test func photosAreNamedByTheDateTheyWereTaken() async throws {
        let temp = try TempFolder()
        try temp.folder("a")
        try photo(temp.url.appending(path: "a/IMG_1.jpg"), taken: "2019:07:04 18:30:00")
        try photo(temp.url.appending(path: "a/IMG_2.jpg"), taken: nil)
        let rename = try await session(temp, ["IMG_1.jpg", "IMG_2.jpg"])
        rename.options.name = "[EXIF] [N]"
        #expect(!rename.canRun)
        await rename.tagsRead()
        let rows = Dictionary(uniqueKeysWithValues: rename.rows.map { ($0.entry.fileName, $0) })
        #expect(rows["IMG_1.jpg"]?.name == "20190704 IMG_1")
        #expect(rows["IMG_1.jpg"]?.warning == nil)
        // No date in the file: the token is empty and the row says why, but the rename can still run.
        #expect(rows["IMG_2.jpg"]?.name == " IMG_2")
        #expect(rows["IMG_2.jpg"]?.warning == "No date taken in this file.")
        #expect(rename.warningCount == 1)
        #expect(rename.canRun)
    }

    @Test func songsAreNamedByTheirTags() async throws {
        let temp = try TempFolder()
        try temp.folder("a")
        try song(temp.url.appending(path: "a/track.mp3"), [("TPE1", "The Band"), ("TIT2", "Either/Or: Live"), ("TALB", "Record"), ("TRCK", "3/12")])
        try song(temp.url.appending(path: "a/bare.mp3"), [])
        try temp.file("a/notes.txt")
        let rename = try await session(temp, ["track.mp3", "bare.mp3", "notes.txt"])
        rename.options.name = "[Track] [Artist] - [Title] ([Album])"
        await rename.tagsRead()
        let rows = Dictionary(uniqueKeysWithValues: rename.rows.map { ($0.entry.fileName, $0) })
        // Characters a name can't hold come out as dashes.
        #expect(rows["track.mp3"]?.name == "03 The Band - Either-Or- Live (Record)")
        #expect(rows["track.mp3"]?.warning == nil)
        #expect(rows["bare.mp3"]?.warning == "No track number in this file. No artist in this file. No title in this file. No album in this file.")
        #expect(rows["notes.txt"]?.warning != nil)
    }

    @Test func droppingTheTagTokenDoesntWaitForTags() async throws {
        let temp = try TempFolder()
        try temp.folder("a")
        try photo(temp.url.appending(path: "a/IMG_1.jpg"), taken: "2019:07:04 18:30:00")
        let rename = try await session(temp, ["IMG_1.jpg"])
        rename.options.name = "[EXIF]"
        #expect(rename.isReadingTags)
        #expect(!rename.canRun)
        rename.options.name = "[N]-[C]"
        #expect(rename.canRun)
        await rename.tagsRead()
    }

    @Test func plainTokensReadNothing() async throws {
        let temp = try TempFolder()
        try temp.folder("a")
        try photo(temp.url.appending(path: "a/IMG_1.jpg"), taken: "2019:07:04 18:30:00")
        let rename = try await session(temp, ["IMG_1.jpg"])
        rename.options.name = "[N]-[C]"
        #expect(!rename.isReadingTags)
        #expect(rename.rows.first?.warning == nil)
        #expect(rename.canRun)
    }

    @Test func tagsAreReadOnceAndKeptAsTheTemplateChanges() async throws {
        let temp = try TempFolder()
        try temp.folder("a")
        let file = temp.url.appending(path: "a/IMG_1.jpg")
        try photo(file, taken: "2019:07:04 18:30:00")
        let rename = try await session(temp, ["IMG_1.jpg"])
        rename.options.name = "[EXIF]"
        await rename.tagsRead()
        // Gone from disk, so a second read would find nothing: the kept value is what's used.
        try FileManager.default.removeItem(at: file)
        rename.options.name = "[EXIF]-x"
        #expect(!rename.isReadingTags)
        #expect(rename.rows.first?.name == "20190704-x")
    }
}
