import Foundation

/// A shell line kept under a name. It runs as the command line does, with the panels' state handed over by the
/// shell itself: `$FILE`, `$DIR` and `$OTHER` in its environment, and the selection as `"$@"`.
public struct UserCommand: Codable, Hashable, Identifiable, Sendable {
    /// Keeps a row in Settings attached to its command while others are removed around it. Not saved, so a
    /// saved list always reads back; each launch gives new ones.
    public var id = UUID()
    public var name: String
    public var line: String

    private enum CodingKeys: String, CodingKey { case name, line }

    public init(name: String, line: String) {
        self.name = name
        self.line = line
    }

    /// What it's listed and reported as: its name, or its line when it has none.
    public var title: String { name.isEmpty ? line : name }

    /// What the shell is started with. Paths travel as arguments and variables and are never pasted into the line,
    /// so a name holding spaces, quotes or `;` stays one value. With `-c`, the word after the line becomes `$0`.
    func launch(file: URL?, folder: URL, other: URL?, selection: [URL]) -> (arguments: [String], environment: [String: String]) {
        var environment = ProcessInfo.processInfo.environment
        environment["FILE"] = file?.path ?? ""
        environment["DIR"] = folder.path
        environment["OTHER"] = other?.path ?? ""
        return (["-lc", line, name] + selection.map(\.path), environment)
    }
}
