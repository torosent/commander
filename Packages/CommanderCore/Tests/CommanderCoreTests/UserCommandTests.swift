import Foundation
import Testing
@testable import CommanderCore

@MainActor
@Suite struct UserCommandTests {
    /// Writes what the shell was handed, each value ended by a NUL, so a newline in a name can't split one.
    private static let dump = #"printf '%s\0' "$FILE" "$DIR" "$OTHER" "$0" "$@" > "$OTHER/out""#

    private func setup(_ temp: TempFolder, names: [String]) async throws -> Workspace {
        let left = try temp.folder("left")
        for name in names { try temp.file("left/\(name)") }
        let app = Workspace(left: left, right: try temp.folder("right"))
        for panel in app.panels {
            panel.refresh()
            await panel.loaded()
        }
        app.loadUserCommands([UserCommand(name: "Dump", line: Self.dump)])
        return app
    }

    private func handed(_ temp: TempFolder) throws -> [String] {
        let data = try Data(contentsOf: temp.url.appending(path: "right/out"))
        // Resolved, as /var and /private/var are one folder.
        return String(decoding: data, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false).dropLast()
            .map { $0.hasPrefix("/") ? FileNames.realPath(URL(filePath: String($0))) ?? String($0) : String($0) }
    }

    private func real(_ url: URL) -> String {
        FileNames.realPath(url) ?? url.path
    }

    private static let awkward = ["a b", #"it's "quoted""#, "x; touch pwned", "new\nline", "$(touch pwned)"]

    @Test func markedNamesArriveIntactAndAreNeverRun() async throws {
        let temp = try TempFolder()
        let app = try await setup(temp, names: Self.awkward)
        app.active.markAll()
        app.runUserCommand(0)
        await app.commandDone()
        let values = try handed(temp)
        let left = temp.url.appending(path: "left")
        #expect(values[1] == real(left))
        #expect(values[2] == real(temp.url.appending(path: "right")))
        #expect(values[3] == "Dump")
        #expect(Set(values.dropFirst(4)) == Set(Self.awkward.map { real(left.appending(path: $0)) }))
        #expect(!FileNames.exists(left.appending(path: "pwned")))
        #expect(app.message == "Finished Dump.")
    }

    @Test func withoutMarksTheCursorsItemIsTheSelection() async throws {
        let temp = try TempFolder()
        let app = try await setup(temp, names: ["a b", "c"])
        app.active.setCursor(try #require(app.active.rows.firstIndex { $0.fileName == "a b" }))
        app.runUserCommand(0)
        await app.commandDone()
        let path = real(temp.url.appending(path: "left/a b"))
        let values = try handed(temp)
        #expect(values[0] == path)
        #expect(Array(values.dropFirst(4)) == [path])
    }

    @Test func onTheParentRowNothingIsSelected() async throws {
        let temp = try TempFolder()
        let app = try await setup(temp, names: ["c"])
        app.active.setCursor(0)
        app.runUserCommand(0)
        await app.commandDone()
        let values = try handed(temp)
        #expect(values[0].isEmpty)
        #expect(values.count == 4)
    }

    @Test func refusedInsideAnArchive() async throws {
        let temp = try TempFolder()
        let app = try await setup(temp, names: [])
        try temp.file("left/inner/f")
        _ = try ArchiveWriter().compress([temp.url.appending(path: "left/inner")], to: temp.url.appending(path: "left/z.zip"), format: .zip)
        app.active.navigate(to: temp.url.appending(path: "left/z.zip"))
        await app.active.loaded()
        app.runUserCommand(0)
        #expect(app.runningCommand == nil)
        #expect(app.message?.contains("archive") == true)
    }

    @Test func otherIsEmptyWhenThatPanelIsInsideAnArchive() async throws {
        let temp = try TempFolder()
        let app = try await setup(temp, names: ["c"])
        try temp.file("src/inner/f")
        _ = try ArchiveWriter().compress([temp.url.appending(path: "src/inner")], to: temp.url.appending(path: "right/z.zip"), format: .zip)
        app.panels[1].navigate(to: temp.url.appending(path: "right/z.zip"))
        await app.panels[1].loaded()
        app.loadUserCommands([UserCommand(name: "Other", line: #"printf '[%s]' "$OTHER" > "$DIR/out""#)])
        app.runUserCommand(0)
        await app.commandDone()
        #expect(try String(contentsOf: temp.url.appending(path: "left/out"), encoding: .utf8) == "[]")
    }

    @Test func aNamelessEmptyCommandStillSaysWhat() async throws {
        let temp = try TempFolder()
        let app = try await setup(temp, names: [])
        app.loadUserCommands([UserCommand(name: "", line: "")])
        app.runUserCommand(0)
        #expect(app.message == "That command has no line to run. Add one in Settings.")
    }

    @Test func theListOpensStepsAndRunsByNumber() async throws {
        let temp = try TempFolder()
        let app = try await setup(temp, names: ["c"])
        app.setUserCommands([UserCommand(name: "Empty", line: "  "), UserCommand(name: "Dump", line: Self.dump)])
        app.runUserCommand(0)
        #expect(app.runningCommand == nil)
        #expect(app.message == "Empty has no line to run. Add one in Settings.")
        app.beginUserCommands()
        #expect(app.isTyping)
        app.stepUserCommand(by: -1)
        #expect(app.userCommandChosen == 1)
        app.runUserCommand(1)
        #expect(app.userCommandChosen == nil)
        await app.commandDone()
        #expect(try handed(temp)[3] == "Dump")
    }

    @Test func savedCommandsKeepOnlyTheirNameAndLine() throws {
        let saved = try JSONEncoder().encode([UserCommand(name: "a", line: "b")])
        #expect(!String(decoding: saved, as: UTF8.self).contains("id"))
        let read = try JSONDecoder().decode([UserCommand].self, from: Data(#"[{"name":"x","line":"y"}]"#.utf8))
        #expect(read.map(\.title) == ["x"])
    }

    @Test func eachCommandIsInThePalette() async throws {
        let temp = try TempFolder()
        let app = try await setup(temp, names: [])
        #expect(app.commands(matching: "dump").map(\.title) == ["Dump"])
    }
}
