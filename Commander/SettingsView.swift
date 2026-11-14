import AppKit
import CommanderCore
import SwiftUI
import UniformTypeIdentifiers

enum AppTheme: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: Self { self }

    var title: String { rawValue.capitalized }

    /// nil follows the system, including live changes.
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

enum Preferences {
    static let themeKey = "theme"
    static let showHiddenKey = "showHiddenAtLaunch"
    static let editorKey = "defaultEditor"
    static let terminalKey = "terminalApp"
    static let verifyCopiesKey = "verifyCopies"
    private static let userCommandsKey = "userCommands"
    private static let sessionKey = "session"
    private static let bookmarksKey = "bookmarks"
    private static let columnsKey = "columns"

    static var columns: [ExtraColumn] {
        (UserDefaults.standard.stringArray(forKey: columnsKey) ?? []).compactMap(ExtraColumn.init(rawValue:))
    }

    static func save(columns: [ExtraColumn]) {
        UserDefaults.standard.set(columns.map(\.rawValue), forKey: columnsKey)
    }

    /// Paths rather than URLs, so the list reads back the same whatever the folders hold now.
    static var bookmarks: [URL] {
        (UserDefaults.standard.stringArray(forKey: bookmarksKey) ?? []).map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    static func save(bookmarks: [URL]) {
        UserDefaults.standard.set(bookmarks.map(\.path), forKey: bookmarksKey)
    }

    static var userCommands: [UserCommand] {
        UserDefaults.standard.data(forKey: userCommandsKey).flatMap { try? JSONDecoder().decode([UserCommand].self, from: $0) } ?? []
    }

    static func save(userCommands: [UserCommand]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(userCommands), forKey: userCommandsKey)
    }

    /// The app chosen in Settings, unless it has since been removed.
    static func chosenApp(_ key: String) -> URL? {
        guard let path = UserDefaults.standard.string(forKey: key), !path.isEmpty,
              FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(filePath: path)
    }

    static var savedSession: Session? {
        UserDefaults.standard.data(forKey: sessionKey).flatMap { try? JSONDecoder().decode(Session.self, from: $0) }
    }

    static func save(_ session: Session) {
        UserDefaults.standard.set(try? JSONEncoder().encode(session), forKey: sessionKey)
    }
}

struct SettingsView: View {
    let workspace: Workspace

    @AppStorage(Preferences.themeKey) private var theme = AppTheme.system
    @AppStorage(Preferences.verifyCopiesKey) private var verifyCopies = false
    @AppStorage(Preferences.showHiddenKey) private var showHidden = false
    @AppStorage(Preferences.editorKey) private var editor = ""
    @AppStorage(Preferences.terminalKey) private var terminal = ""

    var body: some View {
        Form {
            Picker("Theme", selection: $theme) {
                ForEach(AppTheme.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Show hidden files at launch", isOn: $showHidden)
            appChoice("Default editor", fallback: "The file's default app", path: $editor)
            appChoice("Terminal", fallback: "The system's default terminal", path: $terminal)
            Toggle(isOn: $verifyCopies) {
                Text("Verify copies")
                Text("Reads each copied file back from the disk and compares it with the original before replacing anything or removing a moved file. Copies within one APFS volume are clones and aren't read.")
            }
            UserCommandsSection(workspace: workspace)
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func appChoice(_ title: String, fallback: String, path: Binding<String>) -> some View {
        LabeledContent(title) {
            HStack {
                Text(path.wrappedValue.isEmpty ? fallback : URL(filePath: path.wrappedValue).deletingPathExtension().lastPathComponent)
                Button("Choose…") { chooseApp(for: path) }
                if !path.wrappedValue.isEmpty {
                    Button("Reset") { path.wrappedValue = "" }
                }
            }
        }
    }

    private func chooseApp(for path: Binding<String>) {
        let chooser = NSOpenPanel()
        chooser.allowedContentTypes = [.application]
        chooser.directoryURL = URL(filePath: "/Applications")
        if chooser.runModal() == .OK, let url = chooser.url {
            path.wrappedValue = url.path
        }
    }
}

/// Shell lines kept under a name. `$FILE`, `$DIR`, `$OTHER` and `"$@"` come from the panels, as variables and arguments.
private struct UserCommandsSection: View {
    let workspace: Workspace

    var body: some View {
        Section {
            ForEach(workspace.userCommands) { command in
                HStack {
                    TextField("Name", text: binding(command.id, \.name)).frame(width: 110)
                    TextField("Shell line", text: binding(command.id, \.line), prompt: Text(#"open -a Preview "$@""#))
                        .font(.system(size: 12, design: .monospaced))
                    Button {
                        workspace.setUserCommands(workspace.userCommands.filter { $0.id != command.id })
                    } label: {
                        Image(systemName: "minus")
                    }
                    .accessibilityLabel("Remove \(command.name)")
                }
                .labelsHidden()
            }
            Button("Add Command") { workspace.setUserCommands(workspace.userCommands + [UserCommand(name: "New Command", line: "")]) }
        } header: {
            Text("Commands")
        } footer: {
            Text(#"Each runs through your login shell in the active folder, with output in the viewer. $FILE is the cursor's item, $DIR this folder, $OTHER the other panel's folder (empty inside an archive), and "$@" the marked files. Commander can't preview or undo what a line does."#)
                .foregroundStyle(.secondary)
        }
    }

    private func binding(_ id: UUID, _ field: WritableKeyPath<UserCommand, String>) -> Binding<String> {
        Binding {
            workspace.userCommands.first { $0.id == id }?[keyPath: field] ?? ""
        } set: { text in
            var commands = workspace.userCommands
            guard let index = commands.firstIndex(where: { $0.id == id }) else { return }
            commands[index][keyPath: field] = text
            workspace.setUserCommands(commands)
        }
    }
}
