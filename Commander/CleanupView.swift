import CommanderCore
import SwiftUI

/// What can go to free up space, and what takes the most of it.
/// Nothing here changes anything until Return, so this screen is the Trash's preview.
struct CleanupView: View {
    let workspace: Workspace
    @Bindable var session: CleanupSession

    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack(alignment: .top) {
                Theme.deck
                content
            }
        }
        .font(Theme.body)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(phases: [.down, .repeat], action: handle)
        .onAppear { DispatchQueue.main.async { isFocused = true } }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Free Up Space").fontWeight(.semibold).foregroundStyle(Theme.ink)
            Text("Suggestions come from your home folder.").lineLimit(1)
            if session.hasScopeChoice {
                Text("Largest in")
                Picker("Largest in", selection: $session.isLargestInHome) {
                    Text("Home  1").tag(true)
                    Text("\(session.here.lastPathComponent)  2").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Spacer()
            Button("Find Duplicates in Home  U", systemImage: "square.on.square", action: workspace.findDuplicatesInHome)
                .disabled(workspace.pending != nil)
            if session.trashSize > 0 {
                Text("Trash holds \(FileSize.format(session.trashSize))").lineLimit(1)
                Button("Empty Trash…  E", systemImage: "trash.slash", action: workspace.emptyTrash)
                    .disabled(workspace.pending != nil || workspace.jobs.current != nil)
            }
        }
        .foregroundStyle(Theme.dim)
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(Theme.caseColor)
        .overlay(alignment: .bottom) { Theme.rim.frame(height: 1) }
    }

    @ViewBuilder
    private var content: some View {
        if session.isScanning, session.rows.isEmpty {
            message("Looking for what can go…")
        } else if session.rows.isEmpty, !session.isMeasuring {
            message("Nothing large to clean up.")
        } else {
            GeometryReader { geometry in
                list.frame(height: (geometry.size.height / 20).rounded(.down) * 20)
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        let rows = session.rows
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows.indices, id: \.self) { index in
                        if index == 0 || rows[index - 1].group != rows[index].group {
                            groupHead(rows[index].group, rows: rows).frame(height: 20)
                        }
                        CleanupRowView(item: rows[index], isChosen: session.chosen.contains(rows[index].url), isCursor: index == session.cursor) {
                            session.cursor = index
                            isFocused = true
                        } onLane: {
                            session.cursor = index
                            isFocused = true
                            session.toggle()
                        }
                        .frame(height: 20)
                        .id(index)
                    }
                    if session.isMeasuring {
                        if rows.last?.group != "Largest" { groupHead("Largest", rows: rows).frame(height: 20) }
                        Text("Measuring… \(session.scanned.formatted()) files")
                            .foregroundStyle(Theme.dim)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 36)
                            .frame(height: 20)
                    }
                }
            }
            .scrollEdgeEffectHidden()
            .onChange(of: session.cursor) { _, cursor in
                reader.scrollTo(cursor)
                // These rows aren't a table VoiceOver follows, so the cursor has to speak for itself.
                if rows.indices.contains(cursor) {
                    Announcement.say(CleanupRowView.description(of: rows[cursor], isChosen: session.chosen.contains(rows[cursor].url)))
                }
            }
        }
    }

    /// A click chooses the whole group, or clears it when it's all chosen.
    private func groupHead(_ group: String, rows: [CleanupItem]) -> some View {
        let urls = rows.filter { $0.group == group }.map(\.url)
        let count = urls.count { session.chosen.contains($0) }
        let title = group == "Largest" ? "Largest in \(session.isLargestInHome ? "Home" : session.here.lastPathComponent)" : group
        return HStack(spacing: 0) {
            ZStack {
                if !urls.isEmpty { GroupMark(state: count == 0 ? .none : count == urls.count ? .all : .some) }
            }
            .frame(width: 28)
            Text(title).fontWeight(.semibold).foregroundStyle(Theme.ink).padding(.trailing, 8)
            Text(Self.note(of: group)).foregroundStyle(Theme.dim)
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture {
            isFocused = true
            session.toggleGroup(group)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(count) of \(urls.count) chosen")
        .accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityAction { session.toggleGroup(group) }
    }

    private static func note(of group: String) -> String {
        switch group {
        case "Your files": "Not chosen for you, because these may not come back"
        case "Largest": "The biggest items here, for you to judge"
        default: "Made again when needed"
        }
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        if workspace.pending == nil, press.characters.lowercased() == "a", press.modifiers == .command || press.modifiers == [.command, .shift] {
            press.modifiers.contains(.shift) ? session.chooseNone() : session.chooseAll()
            return .handled
        }
        // Anything else held with a modifier is a shortcut meant for somewhere else.
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        // Emptying the Trash asks in the status bar, and only D or Esc answer it.
        if let pending = workspace.pending {
            if press.key == .escape { workspace.cancelOperation() }
            if press.characters.lowercased() == "d", press.phase == .down, pending.preview.kind == .delete { workspace.runOperation() }
            return .handled
        }
        // Holding an arrow key moves on, but holding Return mustn't trash twice.
        if press.phase == .repeat, ![.upArrow, .downArrow, .pageUp, .pageDown].contains(press.key) { return .handled }
        switch press.key {
        case .upArrow: session.moveCursor(by: -1)
        case .downArrow: session.moveCursor(by: 1)
        case .pageUp: session.moveCursor(by: -30)
        case .pageDown: session.moveCursor(by: 30)
        case .space: press.modifiers.contains(.shift) ? session.toggleGroup() : toggle()
        case .return: workspace.runCleanup()
        case .escape:
            if workspace.report != nil { workspace.dismissReport() } else { workspace.closeCleanup() }
        default:
            switch press.characters.lowercased() {
            case "e": workspace.emptyTrash()
            case "g": workspace.showCleanupItem()
            case "u" where workspace.pending == nil: workspace.findDuplicatesInHome()
            case "*": session.invertChoice()
            case "1" where session.hasScopeChoice: session.isLargestInHome = true
            case "2" where session.hasScopeChoice: session.isLargestInHome = false
            default: return .ignored
            }
        }
        return .handled
    }

    private func toggle() {
        session.toggle()
        let rows = session.rows
        guard rows.indices.contains(session.cursor) else { return }
        Announcement.say(session.chosen.contains(rows[session.cursor].url) ? "Chosen" : "Not chosen")
    }
}

private struct CleanupRowView: View {
    let item: CleanupItem
    let isChosen: Bool
    let isCursor: Bool
    let onSelect: () -> Void
    let onLane: () -> Void

    private var ink: Color { isCursor ? Color(nsColor: Palette.cursorInk) : Theme.ink }

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                Color.clear
                lane
            }
            .frame(width: 28, height: 20)
            .contentShape(Rectangle())
            .onTapGesture(perform: onLane)
            HStack(spacing: 0) {
                FileIconView(name: item.url.lastPathComponent, url: item.url, modified: item.entry.modified, isFolder: item.entry.opensAsFolder)
                    .frame(width: 18)
                Text(item.url.lastPathComponent).foregroundStyle(ink).lineLimit(1)
                    .padding(.trailing, 8)
                Text(Places.folderText(of: item.url)).foregroundStyle(isCursor ? ink : Theme.dim)
                    .lineLimit(1).truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(item.reason).foregroundStyle(isCursor ? ink : Theme.dim).lineLimit(1)
                    .frame(maxWidth: 360, alignment: .leading)
                Text(FileSize.format(item.size)).foregroundStyle(ink).frame(width: 84, alignment: .trailing)
            }
            .padding(.trailing, 8)
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
        }
        .background(isCursor ? Theme.cursor : isChosen ? Color(nsColor: Palette.removeWash) : .clear)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.description(of: item, isChosen: isChosen))
        .accessibilityAddTraits(isCursor ? .isSelected : [])
        .accessibilityAction { onLane() }
    }

    static func description(of item: CleanupItem, isChosen: Bool) -> String {
        let reason = item.reason.isEmpty ? "" : ", \(item.reason)"
        return "\(item.url.lastPathComponent), \(FileSize.format(item.size))\(reason), \(isChosen ? "goes to Trash" : "kept")"
    }

    /// A trash key when chosen, like a compare row that trashes, and an empty ring when not.
    @ViewBuilder
    private var lane: some View {
        if isChosen {
            Image(systemName: "trash")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(KeyTone.trash.ink)
                .frame(width: 16, height: 16)
                .background(KeyTone.trash.fill, in: Circle())
                .shadow(color: .black.opacity(0.4), radius: 0.5, y: 1)
        } else {
            Circle().strokeBorder(isCursor ? ink : Theme.dim, lineWidth: 1).frame(width: 14, height: 14)
        }
    }
}

/// A group's lane: all chosen, some, or none.
private struct GroupMark: View {
    enum State { case all, some, none }
    let state: State

    var body: some View {
        switch state {
        case .all:
            Image(systemName: "trash")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(KeyTone.trash.ink)
                .frame(width: 16, height: 16)
                .background(KeyTone.trash.fill, in: Circle())
        case .some:
            Image(systemName: "minus")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Theme.dim)
                .frame(width: 14, height: 14)
                .overlay(Circle().strokeBorder(Theme.dim, lineWidth: 1))
        case .none:
            Circle().strokeBorder(Theme.dim, lineWidth: 1).frame(width: 14, height: 14)
        }
    }
}

/// What a cleanup would trash, and the only way to start one.
struct CleanupBar: View {
    let workspace: Workspace
    let session: CleanupSession

    private var count: Int { session.chosenItems.count }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "chart.pie").foregroundStyle(Theme.ink).accessibilityHidden(true)
            Text(title).fontWeight(.semibold).foregroundStyle(Theme.ink).lineLimit(1)
            if count > 0 {
                Image(systemName: "trash").foregroundStyle(Theme.removeText).accessibilityHidden(true)
                Text("\(FileSize.format(session.chosenSize)) to Trash").foregroundStyle(Theme.removeText).lineLimit(1)
            }
            Spacer()
            // A cleanup's result has to show here, or a file that couldn't move would go unnoticed.
            Text(news ?? "Space chooses · ⇧Space the group · ⌘A all · ⇧⌘A none · G shows it in the panel")
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(news == nil ? Theme.dim : Theme.ink)
            if workspace.report != nil {
                Button("Dismiss  esc", action: workspace.dismissReport)
            } else {
                Button("Close  esc", action: workspace.closeCleanup)
            }
            Button("Trash \(count) item\(count == 1 ? "" : "s")  ↩", action: workspace.runCleanup)
                .buttonStyle(RunButtonStyle(fill: Theme.removeFill, ink: KeyTone.trash.ink))
                .disabled(count == 0 || workspace.jobs.current != nil)
        }
    }

    private var news: String? {
        workspace.report?.summary ?? workspace.message
    }

    private var title: String {
        if session.isScanning { return "Looking…" }
        return count == 0 ? "Nothing chosen" : "\(count) chosen"
    }
}
