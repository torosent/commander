import AppKit
import CommanderCore
import SwiftUI

struct ContentView: View {
    let workspace: Workspace

    @AppStorage(Preferences.themeKey) private var theme = AppTheme.system

    var body: some View {
        VStack(spacing: 0) {
            TitleStrip(workspace: workspace)
            if let session = workspace.renameSession {
                MultiRenameView(workspace: workspace, session: session)
            } else if let session = workspace.compareSession {
                CompareView(workspace: workspace, session: session)
            } else if let session = workspace.cleanupSession {
                CleanupView(workspace: workspace, session: session)
            } else {
                HStack(spacing: 0) {
                    side(0)
                    KeyColumn(workspace: workspace)
                    side(1)
                }
            }
            StatusBar(workspace: workspace)
            CommandLineBar(workspace: workspace)
        }
        .overlay {
            if workspace.isPaletteOpen { CommandPalette(workspace: workspace) }
            if let session = workspace.infoSession { InfoView(workspace: workspace, session: session) }
        }
        .font(Theme.body)
        .foregroundStyle(Theme.ink)
        .background(Theme.caseColor)
        .ignoresSafeArea()
        .background(WindowFrameSaver())
        // Anything that appears in the status bar is said aloud too, or VoiceOver users would never hear it.
        .onChange(of: workspace.message) { _, text in Announcement.say(text) }
        .onChange(of: workspace.report?.summary) { _, text in Announcement.say(text) }
        .onChange(of: workspace.compareSession?.notice) { _, text in Announcement.say(text) }
        // The end of a search rather than its start, which would talk over every keystroke.
        .onChange(of: workspace.find?.isSearching) { _, isSearching in
            if isSearching == false { Announcement.say(workspace.find?.summary) }
        }
        .onReceive(NSApplication.shared.publisher(for: \.isActive).dropFirst()) { _ in Preferences.save(workspace.session) }
        // The window can close without the app ever going inactive, and this view goes with it.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            Preferences.save(workspace.session)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            Preferences.save(workspace.session)
        }
        .onChange(of: theme, initial: true) { _, theme in NSApp.appearance = theme.appearance }
        // A forced theme isn't affected by this setting, so nothing else would make the window redraw.
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)) { _ in
            NSApp.appearance = nil
            DispatchQueue.main.async { NSApp.appearance = theme.appearance }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            workspace.refreshVolumes()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            workspace.refreshVolumes()
        }
    }
}

extension ContentView {
    @ViewBuilder
    fileprivate func side(_ index: Int) -> some View {
        if let viewer = workspace.viewer, index == workspace.viewerIndex {
            ViewerPanel(workspace: workspace, viewer: viewer)
        } else {
            PanelView(workspace: workspace, index: index)
        }
    }
}

private struct TitleStrip: View {
    let workspace: Workspace

    var body: some View {
        Button(action: workspace.openPalette) {
            label
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .overlay(alignment: .trailing) {
            // Something else has the status bar, so the running job shows here.
            if let job = workspace.jobs.current, workspace.pending != nil || workspace.isTyping {
                Text("\(job.isPaused ? "Paused" : JobText.verb(job.kind)) \(Int(job.fraction * 100))%")
                    .foregroundStyle(Theme.dim)
                    .padding(.trailing, 14)
            }
        }
        .overlay(alignment: .bottom) { Theme.rim.frame(height: 1) }
    }

    private var label: some View {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                Text("Run a command")
                Spacer()
                Text("⌘K")
            }
            .foregroundStyle(Theme.dim)
            .padding(.horizontal, 12)
            .frame(width: 360, height: 24)
            .background(Theme.deck, in: Capsule())
    }
}

private struct StatusBar: View {
    let workspace: Workspace

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let session = workspace.renameSession {
                    RenameBar(workspace: workspace, session: session)
                } else if let session = workspace.compareSession, workspace.jobs.current == nil {
                    CompareBar(workspace: workspace, session: session)
                } else if let choice = workspace.compareChoice {
                    CompareChoiceBar(workspace: workspace, choice: choice)
                } else if let pending = workspace.pending, let draft = pending.archive {
                    CompressBar(workspace: workspace, pending: pending, draft: draft)
                } else if let pending = workspace.pending, let draft = pending.dates {
                    DatesBar(workspace: workspace, pending: pending, draft: draft)
                } else if let pending = workspace.pending {
                    OperationBar(workspace: workspace, pending: pending)
                } else if let session = workspace.cleanupSession, workspace.jobs.current == nil {
                    CleanupBar(workspace: workspace, session: session)
                } else if let bar = workspace.bookmarkBar {
                    BookmarksBar(workspace: workspace, bar: bar)
                } else if let chosen = workspace.userCommandChosen {
                    CommandsBar(workspace: workspace, chosen: chosen)
                } else if let chosen = workspace.queueChosen {
                    QueueBar(workspace: workspace, chosen: chosen)
                } else if let panel = workspace.filterPanel {
                    FilterBar(workspace: workspace, panel: panel)
                } else if let archive = workspace.passwordArchive {
                    PasswordBar(workspace: workspace, archive: archive)
                } else if workspace.isGoingToPath {
                    GoToBar(workspace: workspace)
                } else if let bar = workspace.patternBar {
                    PatternEntryBar(workspace: workspace, bar: bar).id(bar.id)
                } else if let session = workspace.find, session.isBarOpen {
                    FindBar(workspace: workspace, session: session)
                } else if let job = workspace.jobs.current {
                    JobBar(workspace: workspace, job: job)
                } else if let command = workspace.runningCommand {
                    HStack(spacing: 12) {
                        Text("Running").fontWeight(.semibold).foregroundStyle(Theme.ink)
                        Text(command).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                        Spacer()
                        Button("Stop", action: workspace.stopCommand)
                    }
                } else if let report = workspace.report {
                    HStack(spacing: 12) {
                        Text(report.summary).foregroundStyle(Theme.ink).lineLimit(1)
                        Spacer()
                        Button("Dismiss", action: workspace.dismissReport)
                    }
                } else if let message = workspace.message {
                    HStack {
                        Text(message).foregroundStyle(Theme.ink)
                        Spacer()
                    }
                } else {
                    HStack(spacing: 12) {
                        Text("Tab switches panel")
                        Text("Space marks")
                        Text("Type to find")
                        Text("F3 previews")
                        Spacer()
                    }
                }
            }
            if workspace.isBrowsingTogether {
                // Stays in view whatever else the bar shows, so the panels never move together unnoticed.
                Label("Together", systemImage: "link")
                    .foregroundStyle(Theme.ink)
                    .fixedSize()
                    .help("Browse Together is on. ⌥⌘B turns it off.")
                    .accessibilityLabel("Browse Together is on")
            }
        }
        .foregroundStyle(Theme.dim)
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(Theme.deck)
        .overlay(alignment: .top) { Theme.rim.frame(height: 1) }
    }
}

/// Tells VoiceOver something that changed where its cursor isn't. Nothing happens with VoiceOver off.
enum Announcement {
    static func say(_ text: String?) {
        guard let text, !text.isEmpty else { return }
        AccessibilityNotification.Announcement(text).post()
    }
}

enum JobText {
    static func verb(_ kind: OperationKind) -> String {
        switch kind {
        case .copy: "Copying"
        case .move: "Moving"
        case .trash: "Moving to Trash"
        case .delete: "Deleting"
        case .rename: "Renaming"
        case .extract: "Extracting"
        case .compress: "Compressing"
        case .sync: "Syncing"
        case .setDates: "Setting dates"
        }
    }
}

private struct JobBar: View {
    let workspace: Workspace
    let job: Job

    var body: some View {
        HStack(spacing: 12) {
            if job.isPaused {
                Image(systemName: "pause.fill").foregroundStyle(Theme.ink).accessibilityHidden(true)
            }
            Text("\(job.isPaused ? "Paused" : JobText.verb(job.kind)) \(min(job.itemsDone + 1, job.itemCount)) of \(job.itemCount)")
                .fontWeight(.semibold).foregroundStyle(Theme.ink)
            Text(job.currentName).lineLimit(1).frame(maxWidth: 220, alignment: .leading)
            ProgressView(value: job.fraction).progressViewStyle(.linear)
            Text("\(Int(job.fraction * 100))%")
            if !workspace.jobs.waiting.isEmpty {
                Button("\(workspace.jobs.waiting.count) waiting", action: workspace.beginQueue)
                    .buttonStyle(.plain)
                    .underline()
                    .accessibilityHint("Shows the jobs waiting to run")
            }
            Button(job.isPaused ? "Resume" : "Pause", action: workspace.togglePause)
                .disabled(!job.isPaused && !job.canPause)
                .help(job.canPause ? "" : "This job can't stop halfway, so it can't be paused")
            Button("Stop", action: workspace.jobs.stopCurrent)
        }
    }
}

/// The confirmation for a previewed operation. It's inline, so the preview rows stay in view.
private struct OperationBar: View {
    let workspace: Workspace
    let pending: PendingOperation

    private var preview: OperationPreview { pending.preview }
    private var count: Int { preview.runCount(pending.choice) }
    private var items: String { "\(count) item\(count == 1 ? "" : "s")" }
    private var isReplacing: Bool { pending.choice == .replace && !preview.conflicts.isEmpty }

    var body: some View {
        HStack(spacing: 12) {
            Text(title).fontWeight(.semibold).foregroundStyle(Theme.ink).lineLimit(1)
            if isReplacing {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.removeText).accessibilityHidden(true)
            }
            Text(detail).foregroundStyle(isReplacing ? Theme.removeText : Theme.dim).lineLimit(1)
            Spacer()
            if !preview.conflicts.isEmpty {
                Picker("If a file exists", selection: Binding(get: { pending.choice }, set: workspace.choose)) {
                    Text("Replace R").tag(ConflictChoice.replace)
                    Text("Skip S").tag(ConflictChoice.skip)
                    Text("Keep Both K").tag(ConflictChoice.keepBoth)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Button("Cancel", action: workspace.cancelOperation)
            if preview.kind == .delete {
                Button("Delete Forever  D", role: .destructive, action: workspace.runOperation).tint(.red)
            } else {
                Button("\(verb) \(items)  ↩", action: workspace.runOperation)
                    .buttonStyle(RunButtonStyle(fill: tint, ink: runInk))
                    .disabled(count == 0)
            }
        }
    }

    private var verb: String {
        switch preview.kind {
        case .copy: "Copy"
        case .move: "Move"
        case .trash: "Trash"
        case .delete: "Delete"
        case .rename: "Rename"
        case .extract: "Extract"
        case .compress: "Compress"
        case .sync: "Sync"
        case .setDates: "Set Dates"
        }
    }

    private var tint: Color {
        switch preview.kind {
        case .copy, .extract, .compress, .sync: Theme.goFill
        case .move: Theme.moveFill
        case .trash, .delete: Theme.removeFill
        case .rename, .setDates: Theme.cursor
        }
    }

    /// The keys' own inks, because white on these fills falls short of 4.5:1.
    private var runInk: Color {
        switch preview.kind {
        case .copy, .extract, .compress, .sync: KeyTone.copy.ink
        case .move: KeyTone.move.ink
        case .trash, .delete: KeyTone.trash.ink
        case .rename, .setDates: Color(nsColor: Palette.cursorInk)
        }
    }

    private var title: String {
        switch preview.kind {
        case .copy, .move, .rename, .extract, .compress, .sync: "\(verb) to \(preview.folder?.lastPathComponent ?? "")"
        case .trash: "Move \(items) to Trash"
        case .delete: "Permanently delete \(items)"
        case .setDates: "Set the dates of \(items)"
        }
    }

    private var detail: String {
        let conflicts = preview.conflicts.count
        var parts: [String] = []
        switch preview.kind {
        case .trash: parts.append("You can restore these from the Trash")
        case .delete: parts.append("This can't be undone")
        case .setDates: parts.append("⌘Z puts the old dates back")
        case .copy, .move, .rename, .extract, .compress, .sync:
            if preview.items.count > conflicts { parts.append("\(preview.items.count - conflicts) new") }
            if conflicts > 0 {
                let what = switch pending.choice {
                case .replace: "replaced"
                case .skip: "skipped"
                case .keepBoth: "kept beside the original"
                }
                parts.append("\(conflicts) \(what)")
            }
            let newer = preview.conflicts.count { $0.existing?.isNewer == true }
            if newer > 0 { parts.append("\(newer) newer there") }
            if preview.alreadyThere > 0 { parts.append("\(preview.alreadyThere) already there") }
        }
        return parts.joined(separator: " · ")
    }
}

/// Names a new archive. The ghost row in the destination follows the name as it's typed.
private struct CompressBar: View {
    let workspace: Workspace
    let pending: PendingOperation
    let draft: ArchiveDraft

    @FocusState private var isFocused: Bool

    private var count: Int { pending.preview.items.count }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "archivebox").foregroundStyle(Color(nsColor: Palette.goText)).accessibilityHidden(true)
            Text("Compress \(count) item\(count == 1 ? "" : "s") to \(pending.preview.folder?.lastPathComponent ?? "")")
                .fontWeight(.semibold).foregroundStyle(Theme.ink).lineLimit(1).fixedSize()
            TextField("Archive name", text: Binding(
                get: { draft.name },
                set: { workspace.updateArchive(ArchiveDraft(name: $0, format: draft.format)) }
            ))
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
            .frame(width: 180)
            .focused($isFocused)
            .onSubmit(workspace.runOperation)
            .onExitCommand(perform: workspace.cancelOperation)
            // Letters go into the name, so Tab is what's left for the keyboard.
            .onKeyPress(.tab) {
                let next: ArchiveFormat = draft.format == .zip ? .tarGz : .zip
                workspace.updateArchive(ArchiveDraft(name: draft.name, format: next))
                return .handled
            }
            Picker("Format", selection: Binding(
                get: { draft.format },
                set: { workspace.updateArchive(ArchiveDraft(name: draft.name, format: $0)) }
            )) {
                ForEach(ArchiveFormat.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Text("Tab").foregroundStyle(Theme.dim).accessibilityHidden(true)
            Text(workspace.archiveProblem ?? "").foregroundStyle(Theme.dim).lineLimit(1)
            Spacer()
            Button("Cancel", action: workspace.cancelOperation)
            Button("Compress  ↩", action: workspace.runOperation)
                .buttonStyle(RunButtonStyle(fill: Theme.goFill, ink: KeyTone.copy.ink))
                .disabled(workspace.archiveProblem != nil)
        }
        // The table redraws in the same pass, and SwiftUI would undo a focus change made during it.
        .onAppear { DispatchQueue.main.async { isFocused = true } }
    }
}

/// The dates for Set Dates. The rows show the new dates as they're typed, and a blank field leaves that date alone.
private struct DatesBar: View {
    private enum Field {
        case created, modified
    }

    let workspace: Workspace
    let pending: PendingOperation
    let draft: DateDraft

    @FocusState private var focus: Field?

    private var count: Int { pending.preview.items.count }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "calendar").foregroundStyle(Theme.ink).accessibilityHidden(true)
            Text("Set the dates of \(count) item\(count == 1 ? "" : "s")")
                .fontWeight(.semibold).foregroundStyle(Theme.ink).lineLimit(1).fixedSize()
            field("Modified", \.modified, .modified)
            field("Created", \.created, .created)
            Text(workspace.datesProblem.map { "\($0) Blank leaves a date as it is." } ?? "Blank leaves it as it is · Tab moves")
                .foregroundStyle(Theme.dim).lineLimit(1)
            Spacer()
            Button("Cancel", action: workspace.cancelOperation)
            Button("Set Dates  ↩", action: workspace.runOperation)
                .buttonStyle(RunButtonStyle(fill: Theme.cursor, ink: Color(nsColor: Palette.cursorInk)))
                .disabled(workspace.datesProblem != nil)
        }
        .onAppear { DispatchQueue.main.async { focus = .modified } }
        .onChange(of: workspace.datesProblem) { _, problem in Announcement.say(problem) }
    }

    private func field(_ title: String, _ path: WritableKeyPath<DateDraft, String>, _ name: Field) -> some View {
        HStack(spacing: 6) {
            Text(title)
            TextField(title, text: Binding(
                get: { draft[keyPath: path] },
                set: { text in
                    var next = draft
                    next[keyPath: path] = text
                    workspace.updateDates(next)
                }
            ), prompt: Text(draft.hint.isEmpty ? "unchanged" : draft.hint))
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12, design: .monospaced))
            .labelsHidden()
            .frame(width: 140)
            .focused($focus, equals: name)
            .onSubmit(workspace.runOperation)
            .onExitCommand(perform: workspace.cancelOperation)
            .accessibilityLabel("\(title) date")
        }
    }
}

/// Marks update as you type, so the result shows before it's applied.
private struct PatternEntryBar: View {
    let workspace: Workspace
    let bar: PatternBar

    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark").foregroundStyle(Theme.ink).accessibilityHidden(true)
            Text(bar.marks ? "Mark" : "Unmark").fontWeight(.semibold).foregroundStyle(Theme.ink)
            TextField("Pattern", text: $text, prompt: Text("*.js, *.ts"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 240)
                .focused($isFocused)
                .onChange(of: text) { _, text in workspace.updatePattern(text) }
                .onSubmit(workspace.applyPattern)
                .onExitCommand(perform: workspace.cancelPattern)
            Text("\(bar.panel.markedCount.formatted()) marked")
            Spacer()
            Button("Cancel", action: workspace.cancelPattern)
            Button("Apply", action: workspace.applyPattern)
        }
        .onAppear {
            text = bar.text
            isFocused = true
        }
    }
}

/// Which two tabs to compare, starting from the two on show. Return alone compares those.
private struct CompareChoiceBar: View {
    let workspace: Workspace
    let choice: CompareChoice

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "rectangle.split.2x1").foregroundStyle(Theme.ink).accessibilityHidden(true)
            Text("Compare").fontWeight(.semibold).foregroundStyle(Theme.ink)
            picker("First folder", selection: Binding(get: { choice.first }, set: { update(first: $0) }))
            Text("with")
            picker("Second folder", selection: Binding(get: { choice.second }, set: { update(second: $0) }))
            Text(workspace.message ?? "↑↓ first · ←→ second").lineLimit(1)
                .foregroundStyle(workspace.message == nil ? Theme.dim : Theme.ink)
            Spacer()
            Button("Cancel  esc", action: workspace.cancelCompareChoice)
            Button("Compare  ↩", action: workspace.runCompareChoice)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(phases: .down, action: handle)
        // The table redraws in the same pass, and SwiftUI would undo a focus change made during it.
        .onAppear { DispatchQueue.main.async { isFocused = true } }
    }

    private func picker(_ title: String, selection: Binding<UUID>) -> some View {
        Picker(title, selection: selection) {
            ForEach(workspace.comparableTabs, id: \.id) { tab in
                Text(label(tab)).tag(tab.id)
            }
        }
        .labelsHidden()
        .frame(maxWidth: 240)
    }

    /// With the path, because two tabs can show folders of the same name.
    private func label(_ tab: TabState) -> String {
        "\(tab.title)  \(Places.folderText(of: tab.location))"
    }

    private func update(first: UUID? = nil, second: UUID? = nil) {
        workspace.chooseCompare(CompareChoice(first: first ?? choice.first, second: second ?? choice.second))
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        switch press.key {
        case .upArrow: workspace.stepCompare(first: true, by: -1)
        case .downArrow: workspace.stepCompare(first: true, by: 1)
        case .leftArrow: workspace.stepCompare(first: false, by: -1)
        case .rightArrow: workspace.stepCompare(first: false, by: 1)
        case .return: workspace.runCompareChoice()
        case .escape: workspace.cancelCompareChoice()
        default: return .ignored
        }
        return .handled
    }
}

/// Fills a results tab as you type, so the search can be narrowed while it runs.
private struct FindBar: View {
    private enum Field {
        case name, contains
    }

    let workspace: Workspace
    @Bindable var session: FindSession

    @FocusState private var focus: Field?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.ink).accessibilityHidden(true)
            Text("Find").fontWeight(.semibold).foregroundStyle(Theme.ink)
            Text("Name")
            field("File name", $session.query.name, prompt: "*.md", .name)
            Text("Contains")
            field("File contents", $session.query.contains, prompt: "", .contains)
            Picker("Search in", selection: $session.scope) {
                Text("Folder ⌘1").tag(FindScope.folder)
                Text("Volume ⌘2").tag(FindScope.volume)
                Text("All ⌘3").tag(FindScope.allVolumes)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .background { scopeKeys }
            Spacer()
            Button("Cancel  esc", action: workspace.cancelFind)
            Button("Keep Results  ↩", action: workspace.keepFind).disabled(session.query.isEmpty)
        }
        // The table redraws in the same pass, and SwiftUI would undo a focus change made during it.
        .onAppear { DispatchQueue.main.async { focus = .name } }
    }

    private func field(_ title: String, _ text: Binding<String>, prompt: String, _ name: Field) -> some View {
        TextField(title, text: text, prompt: Text(prompt))
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12, design: .monospaced))
            .frame(width: 160)
            .focused($focus, equals: name)
            .onSubmit(workspace.keepFind)
            .onExitCommand(perform: workspace.cancelFind)
    }

    /// The keys for the scope, which a segmented control has no way to take.
    private var scopeKeys: some View {
        ForEach(Array(FindScope.allCases.enumerated()), id: \.element) { offset, scope in
            Button("") { session.scope = scope }
                .keyboardShortcut(KeyEquivalent(Character("\(offset + 1)")))
                .opacity(0)
                .accessibilityHidden(true)
        }
    }
}

/// Shows only the rows that match, as you type. Return keeps the filter, and Esc drops it.
private struct FilterBar: View {
    let workspace: Workspace
    let panel: Panel

    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "line.3.horizontal.decrease").foregroundStyle(Theme.ink).accessibilityHidden(true)
            Text("Filter").fontWeight(.semibold).foregroundStyle(Theme.ink)
            TextField("Filter", text: $text, prompt: Text("*.md or part of a name"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 240)
                .focused($isFocused)
                .onChange(of: text) { _, text in workspace.updateFilter(text) }
                .onSubmit(workspace.keepFilter)
                .onExitCommand(perform: workspace.cancelFilter)
            Text("\(panel.shownCount.formatted()) of \(panel.visibleCount.formatted()) shown")
            Spacer()
            Button("Clear", action: workspace.cancelFilter)
            Button("Keep  ↩", action: workspace.keepFilter)
        }
        .onAppear {
            text = panel.tab.filter
            DispatchQueue.main.async { isFocused = true }
        }
    }
}

/// A list in the status bar as a row of chips. The arrows choose, Return or a digit from 1 to 9 picks, Esc closes,
/// and `letter` takes any other key the list has, returning false for keys it doesn't.
private struct ChipBar<Label: View, Extra: View>: View {
    let symbol: String
    let title: String
    let empty: String
    let hint: String
    let count: Int
    let chosen: Int
    let help: (Int) -> String
    let spoken: (Int) -> String
    let step: (Int) -> Void
    let pick: (Int) -> Void
    let close: () -> Void
    var letter: (String) -> Bool = { _ in false }
    @ViewBuilder let label: (Int, Bool) -> Label
    @ViewBuilder let extra: () -> Extra

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Theme.ink).accessibilityHidden(true)
            Text(title).fontWeight(.semibold).foregroundStyle(Theme.ink)
            if count == 0 {
                Text(empty)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(0..<count, id: \.self, content: chip)
                    }
                }
                .scrollIndicators(.never)
            }
            Spacer(minLength: 8)
            Text(hint).lineLimit(1).fixedSize()
            extra()
            Button("Done  esc", action: close)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(phases: .down, action: handle)
        .onAppear { DispatchQueue.main.async { isFocused = true } }
        .onChange(of: chosen) { _, chosen in
            if (0..<count).contains(chosen) { Announcement.say(spoken(chosen)) }
        }
    }

    private func chip(_ index: Int) -> some View {
        let isChosen = index == chosen
        return Button { pick(index) } label: {
            label(index, isChosen)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(isChosen ? Theme.cursor : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .help(help(index))
        .accessibilityLabel(spoken(index))
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        switch press.key {
        case .leftArrow, .upArrow: step(-1)
        case .rightArrow, .downArrow: step(1)
        case .return: pick(chosen)
        case .escape: close()
        default:
            if let digit = Int(press.characters), (1...9).contains(digit) {
                pick(digit - 1)
            } else if !letter(press.characters.lowercased()) {
                return .ignored
            }
        }
        return .handled
    }
}

/// Folders to jump to. Digits go straight there, A adds this folder and X removes the chosen one.
private struct BookmarksBar: View {
    let workspace: Workspace
    let bar: BookmarkBar

    var body: some View {
        let urls = workspace.bookmarks
        ChipBar(
            symbol: "bookmark", title: "Bookmarks", empty: "None yet. Press A to bookmark this folder.", hint: "1–9 go · A add · X remove",
            count: urls.count, chosen: bar.chosen,
            help: { (urls[$0].path as NSString).abbreviatingWithTildeInPath },
            spoken: { "\(urls[$0].lastPathComponent), \(urls[$0].path)" + (bar.missing.contains(urls[$0].path) ? ", not there now" : "") },
            step: { workspace.stepBookmark(by: $0) }, pick: { workspace.goToBookmark($0) }, close: { workspace.closeBookmarks() },
            letter: { key in
                switch key {
                case "a": workspace.addBookmark()
                case "x": workspace.removeBookmark()
                default: return false
                }
                return true
            }
        ) { index, isChosen in
            Text(index < 9 ? "\(index + 1)  \(urls[index].lastPathComponent)" : urls[index].lastPathComponent)
                .foregroundStyle(isChosen ? Color(nsColor: Palette.cursorInk) : bar.missing.contains(urls[index].path) ? Theme.dim : Theme.ink)
        } extra: {
            EmptyView()
        }
    }
}

/// Shell lines kept under a name. Digits run one at once, so each shows its line before the key is pressed.
private struct CommandsBar: View {
    let workspace: Workspace
    let chosen: Int

    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let commands = workspace.userCommands
        ChipBar(
            symbol: "apple.terminal", title: "Commands", empty: "None yet. Add one in Settings.", hint: "1–9 run · ↩ run chosen",
            count: commands.count, chosen: chosen,
            help: { commands[$0].line },
            spoken: { "\(commands[$0].title), runs \(commands[$0].line)" },
            step: { workspace.stepUserCommand(by: $0) }, pick: { workspace.runUserCommand($0) }, close: { workspace.closeUserCommands() }
        ) { index, isChosen in
            let ink = isChosen ? Color(nsColor: Palette.cursorInk) : Theme.ink
            HStack(spacing: 6) {
                Text(index < 9 ? "\(index + 1)  \(commands[index].name)" : commands[index].name).foregroundStyle(ink)
                Text(commands[index].line)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(isChosen ? ink : Theme.dim)
            }
        } extra: {
            Button("Settings…") { openSettings() }
        }
    }
}

/// The job running and those waiting. P pauses or resumes, F runs the chosen one next, X cancels it.
private struct QueueBar: View {
    let workspace: Workspace
    let chosen: Int

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "list.number").foregroundStyle(Theme.ink).accessibilityHidden(true)
            if let job = workspace.jobs.current {
                Text("\(job.isPaused ? "Paused" : "Running"): \(job.title)").fontWeight(.semibold).foregroundStyle(Theme.ink).lineLimit(1).fixedSize()
            } else {
                Text("Nothing running").fontWeight(.semibold).foregroundStyle(Theme.ink)
            }
            if workspace.jobs.waiting.isEmpty {
                Text("Nothing waiting")
            } else {
                Text("Then")
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(Array(workspace.jobs.waiting.enumerated()), id: \.element.id) { index, job in
                            chip(index, job)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
            Spacer(minLength: 8)
            // P is offered only where it works, since a refusal would land behind this bar.
            Text(workspace.jobs.current.map { $0.isPaused || $0.canPause } == true ? "P pause · F first · X cancel" : "F first · X cancel")
                .lineLimit(1).fixedSize()
            Button("Done  esc", action: workspace.closeQueue)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(phases: .down, action: handle)
        .onAppear { DispatchQueue.main.async { isFocused = true } }
        .onChange(of: chosen) { _, chosen in
            if workspace.jobs.waiting.indices.contains(chosen) { Announcement.say(workspace.jobs.waiting[chosen].title) }
        }
    }

    private func chip(_ index: Int, _ job: Job) -> some View {
        let isChosen = index == chosen
        return Text("\(index + 1)  \(job.title)")
            .lineLimit(1)
            .foregroundStyle(isChosen ? Color(nsColor: Palette.cursorInk) : Theme.ink)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(isChosen ? Theme.cursor : .clear, in: RoundedRectangle(cornerRadius: 5))
            .accessibilityLabel("Waiting, \(index + 1): \(job.title)")
            .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        switch press.key {
        case .leftArrow, .upArrow: workspace.stepQueue(by: -1)
        case .rightArrow, .downArrow: workspace.stepQueue(by: 1)
        case .escape: workspace.closeQueue()
        default:
            switch press.characters.lowercased() {
            case "p" where workspace.jobs.current.map({ $0.isPaused || $0.canPause }) == true: workspace.togglePause()
            case "f": workspace.moveChosenJobToFront()
            case "x": workspace.cancelChosenJob()
            default: return .ignored
            }
        }
        return .handled
    }
}

/// The password for an archive. A secure field, and kept only in memory once entered.
private struct PasswordBar: View {
    let workspace: Workspace
    let archive: URL

    @State private var password = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "key").foregroundStyle(Theme.ink).accessibilityHidden(true)
            Text("Password for \(archive.lastPathComponent)").fontWeight(.semibold).foregroundStyle(Theme.ink).lineLimit(1)
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .focused($isFocused)
                .onSubmit { workspace.setPassword(password) }
                .onExitCommand(perform: workspace.cancelPassword)
            Text("Kept until Commander quits").lineLimit(1)
            Spacer()
            Button("Cancel", action: workspace.cancelPassword)
            Button("Use Password  ↩") { workspace.setPassword(password) }
        }
        .onAppear { DispatchQueue.main.async { isFocused = true } }
    }
}

/// An inline bar in place of a dialog, so both panels stay visible.
private struct GoToBar: View {
    let workspace: Workspace

    @State private var path = ""
    @State private var problem = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder").foregroundStyle(Theme.ink)
            Text("Go to").fontWeight(.semibold).foregroundStyle(Theme.ink)
            TextField("Path or server address", text: $path, prompt: Text("~/projects or smb://server/share"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 340)
                .focused($isFocused)
                .onSubmit(go)
                .onExitCommand(perform: close)
            if !problem.isEmpty {
                Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.ink).accessibilityHidden(true)
                Text(problem).foregroundStyle(Theme.ink)
            }
            Spacer()
            Button("Cancel", action: close)
            Button("Go", action: go)
        }
        .onAppear {
            path = workspace.goToStart
            isFocused = true
        }
    }

    private func go() {
        if path.contains("://") { problem = "Connecting…" }
        Task {
            if let problem = await workspace.goTo(path: path) {
                self.problem = problem
            } else {
                close()
            }
        }
    }

    private func close() {
        workspace.isGoingToPath = false
        workspace.returnFocus()
    }
}

/// Saves and restores the window's size and position.
private struct WindowFrameSaver: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { FrameView() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class FrameView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.setFrameAutosaveName("Commander")
        }
    }
}

private struct CommandLineBar: View {
    let workspace: Workspace

    @State private var command = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text("%").foregroundStyle(Theme.dim)
            TextField("Command line", text: $command, prompt: Text(""))
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .focused($isFocused)
                .onChange(of: isFocused) { _, focused in workspace.isCommandLineFocused = focused }
                .onChange(of: workspace.commandLineTick) { isFocused = true }
                .onExitCommand(perform: workspace.returnFocus)
                .onSubmit {
                    workspace.runCommandLine(command)
                    command = ""
                    workspace.returnFocus()
                }
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }
}
