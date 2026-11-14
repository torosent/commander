import AppKit
import CommanderCore
import SwiftUI

/// Get Info: what Finder's window shows, on one card over the panels. Permissions and tags change as
/// soon as they're entered, as in Finder.
struct InfoView: View {
    private enum Field {
        case created, modified, mode, tags
    }

    let workspace: Workspace
    let session: InfoSession

    @State private var mode = ""
    @State private var tags = ""
    @State private var created = ""
    @State private var modified = ""
    @FocusState private var focus: Field?

    private var info: FileInfo { session.info }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.3)
                .ignoresSafeArea()
                .onTapGesture(perform: workspace.closeInfo)
                .accessibilityHidden(true)
            card.padding(.top, 72)
        }
        .onAppear {
            mode = info.octal
            tags = info.tags.joined(separator: ", ")
            created = info.created.map(FileDates.format) ?? ""
            modified = info.modified.map(FileDates.format) ?? ""
            focus = .mode
        }
        .onChange(of: info.octal) { _, octal in mode = octal }
        .onChange(of: info.created) { _, date in created = date.map(FileDates.format) ?? "" }
        .onChange(of: info.modified) { _, date in modified = date.map(FileDates.format) ?? "" }
        .onExitCommand(perform: workspace.closeInfo)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: info.url.path))
                    .resizable().frame(width: 32, height: 32).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.url.lastPathComponent).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    Text(info.kind).foregroundStyle(Theme.dim)
                }
                Spacer()
                Button("Done  esc", action: workspace.closeInfo)
            }
            .padding(12)
            Theme.line.frame(height: 1)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                row("Where", Places.folderText(of: info.url))
                if let target = info.linkTarget { row("Points to", target) }
                row("Size", sizeText)
                row("On disk", onDiskText)
                dateRow("Created", $created, .created, isCreated: true)
                dateRow("Modified", $modified, .modified, isCreated: false)
                if let cloud = info.cloud { row("iCloud", cloudText(cloud)) }
                if !info.isFolder, let app = NSWorkspace.shared.urlForApplication(toOpen: info.url) {
                    row("Opens with", FileManager.default.displayName(atPath: app.path))
                }
                if info.isLocked { row("Locked", "Yes, so it can't be changed or moved to Trash") }
                row("Owner", "\(info.owner), group \(info.group)")
                GridRow {
                    Text("Permissions").foregroundStyle(Theme.dim).gridColumnAlignment(.trailing)
                    HStack(spacing: 8) {
                        TextField("Permissions in octal", text: $mode)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 56)
                            .focused($focus, equals: .mode)
                            .onSubmit { session.setPermissions(typed: mode) }
                        Text(info.symbolic).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.dim)
                            .accessibilityHidden(true)
                    }
                    .disabled(info.linkTarget != nil)
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    permissionBoxes.disabled(info.linkTarget != nil)
                }
                GridRow {
                    Text("Tags").foregroundStyle(Theme.dim)
                    TextField("Tags, separated by commas", text: $tags, prompt: Text("Work, Red"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 260)
                        .focused($focus, equals: .tags)
                        .onSubmit { session.setTags(typed: tags) }
                }
            }
            .padding(12)
            Theme.line.frame(height: 1)
            Text(session.problem ?? "Return applies the field. Tab moves between them.")
                .foregroundStyle(session.problem == nil ? Theme.dim : Theme.ink)
                .padding(.horizontal, 12)
                .frame(height: 28)
        }
        .frame(width: 480)
        .background(Theme.deck, in: RoundedRectangle(cornerRadius: 8))
        .compositingGroup()
        .shadow(color: .black.opacity(0.42), radius: 21, y: 18)
        .onChange(of: session.problem) { _, problem in Announcement.say(problem) }
    }

    /// Typed as 2024-03-12 14:30, and changed when Return is pressed, like the other fields.
    private func dateRow(_ title: String, _ text: Binding<String>, _ field: Field, isCreated: Bool) -> some View {
        GridRow {
            Text(title).foregroundStyle(Theme.dim).gridColumnAlignment(.trailing)
            TextField("\(title) date", text: text, prompt: Text("2024-03-12 14:30"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 140)
                .focused($focus, equals: field)
                .onSubmit { workspace.setInfoDate(text.wrappedValue, isCreated: isCreated) }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(Theme.dim).gridColumnAlignment(.trailing)
            Text(value).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
        }
    }

    /// Who can read, write and run it, one box per bit, for the mouse. The octal field is the keyboard's way.
    private var permissionBoxes: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
            GridRow {
                Color.clear.frame(width: 1, height: 1)
                ForEach(["Read", "Write", info.isFolder ? "Open" : "Run"], id: \.self) { Text($0).foregroundStyle(Theme.dim) }
            }
            ForEach(Array(["Owner", "Group", "Everyone"].enumerated()), id: \.offset) { who, name in
                GridRow {
                    Text(name).foregroundStyle(Theme.dim)
                    ForEach(0..<3) { what in
                        let bit = UInt16(0o400) >> UInt16(who * 3 + what)
                        Toggle(isOn: Binding(
                            get: { info.permissions & bit != 0 },
                            set: { session.setPermissions($0 ? info.permissions | bit : info.permissions & ~bit) }
                        )) { EmptyView() }
                        .toggleStyle(.checkbox)
                        .accessibilityLabel("\(name) can \(["read", "write", info.isFolder ? "open" : "run"][what])")
                    }
                }
            }
        }
    }

    private var sizeText: String {
        if info.isFolder {
            guard let totals = session.folderTotals else { return session.isMeasuring ? "Measuring…" : "Can't be measured" }
            return "\(FileSize.format(totals.size)) in \(totals.count.formatted()) item\(totals.count == 1 ? "" : "s")"
        }
        return info.size.map(FileSize.format) ?? "—"
    }

    private var onDiskText: String {
        if info.isFolder { return session.folderTotals.map { FileSize.format($0.onDisk) } ?? (session.isMeasuring ? "Measuring…" : "—") }
        return info.sizeOnDisk.map(FileSize.format) ?? "—"
    }

    private func cloudText(_ state: CloudState) -> String {
        switch state {
        case .downloaded: "Downloaded"
        case .inCloud: "In iCloud only, not on this Mac"
        case .downloading: "Downloading"
        }
    }
}
