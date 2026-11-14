import Darwin
import Foundation
import Testing
@testable import CommanderCore

private func day(_ text: String) -> Date {
    FileDates.parse(text)!
}

@Suite struct FileDatesTests {
    @Test func typedDatesReadInEveryForm() {
        let full = day("2024-03-12 14:30:15")
        #expect(FileDates.parse("2024-03-12 14:30") == full.addingTimeInterval(-15))
        #expect(FileDates.parse(" 2024-03-12 ") == Calendar.current.startOfDay(for: full))
        #expect(FileDates.format(full) == "2024-03-12 14:30")
        #expect(FileDates.parse("12 March") == nil)
        #expect(FileDates.parse("2024-13-40") == nil)
    }

    @Test func bothDatesAreSetAndReadBack() throws {
        let temp = try TempFolder()
        let file = try temp.file("photo.jpg")
        try FileDates.set(NewDates(created: day("2001-02-03 04:05"), modified: day("2002-03-04 05:06")), at: file)
        let read = try FileDates.read(file)
        #expect(read.created == day("2001-02-03 04:05"))
        #expect(read.modified == day("2002-03-04 05:06"))
        // Leaving one out leaves it as it was.
        try FileDates.set(NewDates(modified: day("2010-01-01")), at: file)
        #expect(try FileDates.read(file).created == day("2001-02-03 04:05"))
    }

    @Test func aLinksOwnDatesAreSetNotItsTargets() throws {
        let temp = try TempFolder()
        let target = try temp.file("target")
        let before = try FileDates.read(target)
        let link = temp.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try FileDates.set(NewDates(created: day("1999-01-01"), modified: day("1999-06-01")), at: link)
        #expect(try FileDates.read(link).modified == day("1999-06-01"))
        #expect(try FileDates.read(target) == before)
    }

    @Test func aLockedFileIsRefused() throws {
        let temp = try TempFolder()
        let file = try temp.file("locked")
        let before = try FileDates.read(file)
        chflags(file.path, UInt32(UF_IMMUTABLE))
        defer { chflags(file.path, 0) }
        #expect(throws: OperationError.unsupported("It's locked, so its dates can't be changed.")) {
            try FileDates.set(NewDates(modified: day("2000-01-01")), at: file)
        }
        #expect(try FileDates.read(file) == before)
    }
}

@MainActor
@Suite struct SetDatesTests {
    private func setup(_ temp: TempFolder) async throws -> Workspace {
        let app = Workspace(left: try temp.folder("a"), right: try temp.folder("b"))
        for panel in app.panels {
            panel.refresh()
            await panel.loaded()
        }
        return app
    }

    @Test func setDatesPreviewsEachRowThenRunsAndUndoes() async throws {
        let temp = try TempFolder()
        let one = try temp.file("a/one")
        let two = try temp.file("a/two")
        try temp.file("a/untouched")
        let oldOne = try FileDates.read(one)
        let app = try await setup(temp)
        let undo = UndoManager()
        undo.groupsByEvent = false
        app.undoManager = undo
        let left = app.active
        left.setCursor(1)
        left.toggleMark()
        left.toggleMark()
        app.beginSetDates()
        // Both blank, so nothing changes that wasn't typed. The cursor's date is only a hint.
        let opened = try #require(app.pending?.dates)
        #expect(opened.created.isEmpty && opened.modified.isEmpty)
        #expect(opened.hint == FileDates.format(try #require(left.cursorEntry?.modified)))
        #expect(app.datesProblem == "Enter a date to set.")
        app.updateDates(DateDraft(created: "2000-01-02", modified: "2003-04-05 06:07"))
        #expect(app.datesProblem == nil)
        let wanted = NewDates(created: day("2000-01-02"), modified: day("2003-04-05 06:07"))
        #expect(app.pending?.preview.items.map(\.dates) == [wanted, wanted])
        let states = left.rows.map { left.previewState(of: $0) }
        #expect(states.count { $0 == .redating(wanted) } == 2)
        #expect(left.previewState(of: try #require(left.rows.first { $0.fileName == "untouched" })) == nil)

        app.runOperation()
        await app.jobs.finished()
        #expect(try FileDates.read(one) == wanted)
        #expect(try FileDates.read(two) == wanted)
        #expect(undo.canUndo)

        undo.undo()
        await app.jobs.finished()
        #expect(try FileDates.read(one) == oldOne)
        undo.redo()
        await app.jobs.finished()
        #expect(try FileDates.read(one) == wanted)
    }

    @Test func blankOrBadDatesCantRun() async throws {
        let temp = try TempFolder()
        let file = try temp.file("a/one")
        let before = try FileDates.read(file)
        let app = try await setup(temp)
        app.active.setCursor(1)
        app.beginSetDates()
        app.updateDates(DateDraft())
        #expect(app.datesProblem == "Enter a date to set.")
        app.updateDates(DateDraft(modified: "next tuesday"))
        #expect(app.datesProblem == "Type dates like 2024-03-12 14:30.")
        app.runOperation()
        await app.jobs.finished()
        #expect(app.pending != nil)
        #expect(try FileDates.read(file) == before)
        app.cancelOperation()
        #expect(app.active.rows.allSatisfy { app.active.previewState(of: $0) == nil })
    }

    @Test func aLockedFileIsReportedAndTheRestChange() async throws {
        let temp = try TempFolder()
        let locked = try temp.file("a/locked")
        let free = try temp.file("a/free")
        chflags(locked.path, UInt32(UF_IMMUTABLE))
        defer { chflags(locked.path, 0) }
        let app = try await setup(temp)
        app.active.markAll()
        app.beginSetDates()
        app.updateDates(DateDraft(modified: "2001-01-01"))
        app.runOperation()
        await app.jobs.finished()
        #expect(app.report?.failures.map(\.name) == ["locked"])
        #expect(try FileDates.read(free).modified == day("2001-01-01"))
    }

    @Test func getInfoChangesADateAtOnceAndUndoes() async throws {
        let temp = try TempFolder()
        let file = try temp.file("a/one")
        let before = try FileDates.read(file)
        let app = try await setup(temp)
        let undo = UndoManager()
        undo.groupsByEvent = false
        app.undoManager = undo
        app.active.setCursor(1)
        app.beginInfo()
        app.setInfoDate("1990-05-06 07:08", isCreated: true)
        #expect(app.infoSession?.info.created == day("1990-05-06 07:08"))
        #expect(try FileDates.read(file).modified == before.modified)
        // Return on the field as shown changes nothing, though it shows no seconds.
        try FileDates.set(NewDates(modified: day("2020-01-01 10:20:30")), at: file)
        app.beginInfo()
        app.closeInfo()
        app.beginInfo()
        app.setInfoDate("2020-01-01 10:20", isCreated: false)
        #expect(try FileDates.read(file).modified == day("2020-01-01 10:20:30"))
        app.setInfoDate("whenever", isCreated: false)
        #expect(app.infoSession?.problem == "Type the date like 2024-03-12 14:30.")
        undo.undo()
        await app.jobs.finished()
        #expect(try FileDates.read(file).created == before.created)
    }
}
