import AppKit
import CommanderCore
import NetFS
import UniformTypeIdentifiers

extension Desktop {
    /// The system's side of each hand-off.
    static var app: Desktop {
        var desktop = Desktop()
        desktop.edit = { url in
            guard let editor = Preferences.chosenApp(Preferences.editorKey) else {
                NSWorkspace.shared.open(url)
                return
            }
            NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        }
        desktop.openTerminal = { folder in
            let terminal = Preferences.chosenApp(Preferences.terminalKey)
                ?? NSWorkspace.shared.urlForApplication(toOpen: .unixExecutable)
                ?? URL(filePath: "/System/Applications/Utilities/Terminal.app")
            NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        }
        desktop.copyText = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        desktop.copyFiles = { urls in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(urls as [NSURL])
        }
        desktop.pastedFiles = { Pasteboard.fileURLs() }
        desktop.quickLook = QuickLook.toggle
        desktop.showActions = { NSApp.sendAction(#selector(KeyTable.showActions(_:)), to: nil, from: nil) }
        desktop.share = { urls in
            // The focused table if there is one, so the picker opens by the cursor.
            if let table = NSApp.keyWindow?.firstResponder as? KeyTable {
                table.share(urls)
            } else if let view = NSApp.keyWindow?.contentView {
                NSSharingServicePicker(items: urls).show(relativeTo: view.bounds.insetBy(dx: view.bounds.width / 2 - 1, dy: view.bounds.height / 2 - 1), of: view, preferredEdge: .minY)
            }
        }
        desktop.eject = { volume in
            await Task.detached {
                do {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
                    return nil
                } catch {
                    return "\(volume.lastPathComponent) couldn't be ejected: \(error.localizedDescription)"
                }
            }.value
        }
        desktop.mount = Servers.mount
        desktop.undo = { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) }
        desktop.openFullDiskAccess = FullDiskAccess.open
        return desktop
    }
}

/// Mounts a server share. The system asks for any password in its own dialog, so Commander never sees one.
enum Servers {
    static func mount(_ server: URL) async -> Result<URL, MountFailure> {
        let (status, points) = await withCheckedContinuation { (done: CheckedContinuation<(Int32, [String]), Never>) in
            let options = NSMutableDictionary(dictionary: ["UIOption": "AllowUI"])
            var request: AsyncRequestID?
            let started = NetFSMountURLAsync(server as CFURL, nil, nil, nil, options, nil, &request, DispatchQueue.main) { status, _, points in
                done.resume(returning: (status, (points as? [String]) ?? []))
            }
            if started != 0 { done.resume(returning: (started, [])) }
        }
        if status == 0, let first = points.first { return .success(URL(filePath: first, directoryHint: .isDirectory)) }
        // Already mounted: it's under /Volumes by the share's name.
        if status == EEXIST, !server.lastPathComponent.isEmpty {
            let guess = URL(filePath: "/Volumes", directoryHint: .isDirectory).appending(path: server.lastPathComponent.removingPercentEncoding ?? server.lastPathComponent)
            if FileManager.default.fileExists(atPath: guess.path) { return .success(guess) }
            return .failure(MountFailure(message: "That share is already connected. Choose it from the Go menu."))
        }
        if status == ECANCELED || status == -128 { return .failure(MountFailure(message: "Connecting was cancelled.")) }
        return .failure(MountFailure(message: "Couldn't connect to \(server.host ?? "the server") (error \(status))."))
    }
}
