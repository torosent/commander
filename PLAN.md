# Commander plan

Commander is a native macOS dual-panel file manager inspired by Total Commander. It is a personal daily driver, built to replace Finder for keyboard-driven and bulk file work.

The working design is [design/commander.html](design/commander.html), a clickable prototype of every screen. Open it in a browser and press ⌘K to see all commands. Where this plan and the prototype disagree on behaviour, this plan wins; where they disagree on look, the prototype wins.

## Decisions

| Area | Decision |
|---|---|
| Distribution | Direct and unsandboxed, signed locally for this Mac. Developer ID and notarization if it's ever shared. No Mac App Store. |
| Target | macOS 26 or later, Apple silicon first. |
| Language | Swift 6 with strict concurrency. |
| UI | SwiftUI for the window, dialogs and settings. AppKit `NSTableView` for file panels and the Mac menu bar. |
| Structure | One app target plus a local `CommanderCore` Swift package with no UI code. |
| File access | A `FileSource` protocol with local and archive implementations. |
| Listing | `FileManager` first. Move to `getattrlistbulk` only if measured as slow. |
| Live refresh | `DispatchSource` watcher on the current folder, plus manual refresh for network volumes. |
| Copying | `copyfile(3)` with `COPYFILE_CLONE`, walking folders ourselves so each file gets its own conflict decision. |
| Archives | System `libarchive` with matching headers. Vendor it only if the milestone 6 spike fails. |
| Search | `NSMetadataQuery` for Spotlight, plus a folder walker for volumes Spotlight doesn't index. |
| Design | Keyed, with preview rows in the destination before bulk work runs. |
| Tests | Swift Testing against real temp folders, with disk images for cross-volume cases. |

## v1 scope

**In:** dual panels, tabs, sorting, marking, mark by pattern, invert, quick search, hidden files, history, go to path, viewer, copy, move, Trash, inline rename, multi-rename, command palette, command line, Open Terminal here, copy path, right-click menu with Open With, compress, uncompress, archives as read-only folders, compare and sync, Find Files, Free Up Space, real file icons, tabs that move between panes, settings, native menu bar, and the M10 additions: New File, Get Info with permissions and tags, Share, iCloud download and eviction, Eject, Connect to Server, undo for copy and move, find in the viewer, archive passwords, a flat view of a folder's tree, and checksums.

**Out of v1:**
- FTP/SFTP
- Thumbnail view
- Rebindable keys
- File splitting
- Auto-update
- Adding to or deleting from an existing archive
- Creating 7z or RAR
- Total Commander plugins, which are Windows DLLs and cannot run on macOS

## Design rules

- **Colour means what happens.** Green copies or creates, yellow moves, red removes or overwrites. Nothing else uses those colours, apart from a file's own icon, whose colours belong to the file. Each is always paired with an icon or arrow.
- **The consequence shows first.** Bulk work appears as preview rows in the destination, and the preview scrolls to any conflict.
- **Density is the point.** 20px rows on one column grid shared by both panels. Panels resize in whole rows and never clip one.
- **Each fact appears once.** Marked count and size live in the key column, totals in the panel footer, the path in the path bar.
- **Keyboard first.** Every action works without the mouse and is listed in the command palette.

## Data safety rules

These apply from milestone 3 on and have no exceptions.

1. Overwrites write to a temp file, then rename into place, so a cancel or crash never destroys the existing file.
2. A move across volumes deletes the source only after the copy succeeds.
3. Copying a file onto itself, or a folder into itself, is refused. This includes copies from Find results.
4. Symlinks are copied as links and never followed during recursive copies or deletes.
5. Trash is the default. Permanent delete needs an explicit confirmation.
6. If the destination file is newer, the default conflict choice is Skip.
7. Hidden files are unmarked when hidden, so an operation never touches a file you can't see.
8. Sync deletions are off by default and always go to Trash.
9. Archive extraction rejects any entry that would land outside the target folder, including through symlinks.
10. If marked files from different folders share a name, the copy is refused rather than letting one overwrite the other.

## Keyboard

Mac laptops have no Insert key, and F-keys are media keys by default, so every F-key action also has a Command shortcut.

| Action | Keys |
|---|---|
| Switch panel | Tab |
| Mark and show folder size | Space |
| Mark a range | Shift+arrow, Shift+Page Up or Down, Shift+Home or End, or Shift+click |
| Mark or unmark one row with the mouse | ⌘+click |
| Mark or unmark by pattern | + / - |
| Invert marks | * |
| Mark all | ⌘A |
| Clear marks or end a search | Esc |
| Quick Look | ⇧F3 or ⌘⇧Y |
| Open | Return |
| Up a folder | Backspace or ⌘↑ |
| Open a package as a folder | ⌘↓ |
| Refresh | ⌘R |
| Back / forward | ⌘[ / ⌘] |
| Go to path | ⌘⇧G |
| Bookmarks: go, add, remove | ⌘D, then 1 to 9 or Return, A, X |
| Filter the panel | ⌘⇧F, and Esc in the panel clears it |
| Connect to Server | ⌥⌘K |
| Eject this panel's volume | ⌥⌘E |
| View beside | F3 or ⌘Y |
| Viewer: preview or source | P in the viewer, or ⌘J |
| Viewer: hex or previous mode | H in the viewer, or ⌘⇧H |
| Viewer: focus | Tab, and Tab again to leave |
| Viewer: select, copy, select all | Drag or ⇧ with the arrows and Page keys, ⌘C, ⌘A |
| Viewer: find, next, previous | / or ⌥⌘F, then Return or N, ⇧Return or ⇧N. ⌘G also finds the next |
| Edit | F4 or ⌘E |
| Copy to other panel | F5 or ⌘⇧C |
| Move to other panel | F6 or ⌘⇧M |
| New folder | F7 or ⌘⇧N |
| New file, which then opens in the editor | ⇧F4 or ⌥⌘N |
| New link in the other panel | ⌥⌘L |
| Get Info | ⌘I |
| Move to Trash | F8 or ⌘⌫ |
| Rename in place | ⇧F6 or ⌥⌘R |
| Multi-rename | ⌘⇧R |
| Compress / uncompress | ⌘⇧P / ⌘⇧U |
| Compress: ZIP or TAR.GZ | Tab in the name field |
| Archive password | ⌥⌘P |
| Verify checksums | ⌥⌘S |
| Compare and sync | ⌘⇧D |
| In compare: set direction, skip, trash | ← →, -, X |
| In compare: mode, differences, allow deletions | 1 2 3, D, A |
| In compare: show line differences | Space |
| Free Up Space | ⌘⇧K |
| In Free Up Space: choose, trash the chosen, show in panel, empty the Trash | Space, Return, G, E then D |
| In Free Up Space: choose the group, all, none, invert | ⇧Space or click its heading, ⌘A, ⇧⌘A, * |
| In Free Up Space: largest in Home or this folder | 1 2 |
| In Free Up Space: find duplicates in Home | U |
| Find Files | ⌘F |
| Show all files below this folder | ⌘B |
| Find duplicates in this folder | ⌥⌘D |
| In Find: this folder, this volume, all volumes | ⌘1 ⌘2 ⌘3 |
| In results: stop the search, then close the tab | Esc |
| Hidden files | ⌘⇧. |
| Command palette | ⌘K |
| Command line | ⌘L |
| Open Terminal here | ⌘⇧T |
| Copy path | ⌥⌘C |
| Right-click menu | ⇧F10 or ⌥⌘M |
| New / close tab | ⌘T / ⌘W |
| Next / previous tab | ⌘⇧] / ⌘⇧[ |
| Move tab to other panel | ⌥⌘T |
| Move tab left / right | ⌥⌘[ / ⌥⌘] |
| Choosing tabs to compare: first, second | ↑ ↓, ← → |
| Sort by name, extension, size, modified, created, kind, permissions | ⌃⌘1 to ⌃⌘7 |
| Set Dates: next field, set, cancel | Tab, Return, Esc |
| Job queue: choose, pause or resume, run first, cancel | ← →, P, F, X |
| Commands list: run, choose | ⌘⇧L, then 1 to 9 or Return, ← → ↑ ↓ |
| Browse Together | ⌥⌘B |
| Undo rename, copy, move or dates | ⌘Z |

## Structure

```text
Commander.xcodeproj
Commander/                 App target: windows, panels, key column, dialogs, menus
Packages/CommanderCore/
  Sources/CommanderCore/
    Model/                 FileEntry, PanelState, TabState, Selection
    Sources/               FileSource, LocalSource
    Archive/               ArchivePath, reader, RoutedSource, extractor, writer
    Jobs/                  JobQueue, CopyEngine, ConflictPolicy, OperationPreview
    Rename/                Pattern parser and renamer
    Compare/               Tree comparer and sync planner
    Search/                Spotlight and folder-walk search
  Tests/CommanderCoreTests/
design/commander.html      Prototype
```

Three types carry most of the design:

- **`FileSource`** lists, reads and watches a location. Local folders and archives both implement it, and FTP/SFTP could be added the same way later.
- **`OperationPreview`** is a pure description of what a bulk operation would do. Copy, move, Trash, rename, compress, extract and sync all produce one. The UI draws it as preview rows, and the job queue executes the same object, so the preview cannot disagree with the result.
- **`JobQueue`** is an actor that runs operations in the background, one at a time per destination, with progress and cancel.

## Milestones

Each milestone ends with something usable, and each must meet its exit criteria before the next starts. Nothing in milestone 4 or later may build on the job queue until milestone 3's tests pass.

### M0: Project setup

Create the empty project everything else builds on.

- [x] Add `.gitignore`, covering build output, `.playwright-mcp/` and `.impeccable/review/`
- [x] Create the `CommanderCore` package
- [x] Create the Xcode app target
- [x] Turn on Swift 6 strict concurrency
- [x] Add a first passing test in Swift Testing
- [x] Open a window with two empty panels and the key column

**Exit:** the app builds and launches, and `swift test` passes in `CommanderCore`.

### M1: Browse

A read-only file browser you can drive without the mouse.

- [x] `FileEntry`, `FileSource` and `LocalSource`
- [x] `NSTableView` panels with the shared column grid and whole-row sizing
- [x] Natural sorting, folders first, with case and Unicode handling
- [x] Cursor, Tab between panels, keyboard navigation
- [x] Back, forward, up, and go to path
- [x] Tabs with new, close, next and previous
- [x] Clickable path bar, plus a volumes and favorites menu with mount notifications
- [x] Live refresh and manual refresh
- [x] Hidden files toggle
- [x] Permission errors that explain Full Disk Access and link to it
- [x] `.app` and other packages: Return launches, a separate shortcut opens as a folder

**Exit:** you can navigate for a day without the mouse. A 100k-file folder opens and scrolls without visible stutter.

### M2: Selection and shell

The app starts to feel like Commander, still without changing any files.

- [x] Marking with Space, ⌘A, mark by pattern and invert
- [x] Live pattern preview in the status bar
- [x] Quick search by typing, with a no-match state
- [x] Folder size calculation in the background
- [x] Key column with counts, direction arrow and disabled states
- [x] Native menu bar with every command
- [x] Session restore for tabs, folders and window size
- [x] Quick Look on F3
- [x] Light and dark themes
- [x] Settings window for theme, default editor and hidden-files default

**Exit:** every read-only command works from the keyboard and the menu bar, in both themes, and state survives a relaunch.

### M3: File operations

The highest-risk milestone, because this is where data can be lost.

- [x] `OperationPreview` for copy, move and Trash
- [x] Preview rows in the destination, scrolled to any conflict
- [x] `JobQueue` with progress, cancel and a visible queue
- [x] `CopyEngine` on `copyfile(3)` with temp-then-rename
- [x] Conflict choices: Replace, Skip, Keep both, with the newer-file default
- [x] Keep both checks for a free name instead of assuming one
- [x] Copy, move, new folder, Trash, permanent delete
- [x] Inline rename with undo
- [x] File clipboard and drag and drop
- [x] Right-click menu with Open With, acting on the clicked row unless it is part of the marked set

**Tests:** cancel mid-file, crash safety of overwrites, symlinks, extended attributes, resource forks, APFS clones, cross-volume moves, a full destination, permission failures, copy onto self, folder into itself. Use disk images for HFS+, case-sensitive APFS and FAT.

**Exit:** data safety rules 1 to 7 and 10 are covered by passing tests, and a copy of 10k mixed files verifies byte-identical.

**Status:** code complete, with 153 tests passing and the 10k copy byte-identical. Everything has been tried in the running app, including F-keys, ⌘ shortcuts, clipboard paste, Move Here, the right-click menu, Open With, Quick Look and drag and drop. One gap: Option and Command drags couldn't be simulated, so forcing a copy or a move while dragging still needs a hand check.

### M4: Command layer

- [x] Command palette with filtering, listing every command
- [x] Command line that runs in the active panel's folder
- [x] F4 opens the default editor
- [x] View beside: the viewer takes over the other panel and follows the cursor
- [x] Paged text and hex viewer for huge files
- [x] Open Terminal here and copy path

**Exit:** a multi-GB log opens without delay, and every command is reachable from the palette.

**Status:** code complete, with 200 tests passing. A 6 GB file opens and jumps to its end at once. Tried in the running app: the palette, the command line, the viewer in every mode, and following the cursor. Open Terminal Here was tried with Ghostty. F4 and Copy Path are tested through their hand-off only, so they still need a real try.

Decided in M4:

- The viewer reads windows with `pread` instead of a memory map. A mapped file that shrinks, or whose volume goes away, kills the process, and logs get rotated while they're read.
- F3 is View Beside, as the prototype has it. Quick Look moves to ⇧F3 and ⌘⇧Y, and images, PDFs and media open with Quick Look inside the viewer.
- The command line runs through the login shell with no terminal attached, and output opens in the viewer. `cd` moves the panel. Interactive programs need Open Terminal.
- The palette lists what exists now. Each later milestone adds its own commands.
- Settings picks the terminal for ⌘⇧T, falling back to the system's default. F4 uses the Default editor setting, or else the file's default app.

### M5: Multi-rename

- [x] Pattern parser with `[N]`, `[N1-5]`, `[E]`, `[C]`, `[YMD]`
- [x] Find and replace with regex, case conversion, counter start, step and digits
- [x] Before and after view with live conflict detection, windowed for large sets
- [x] Rename through temp names so swaps work
- [x] Undo

**Tests:** every token, `[YMD]` using the local date, literal replacement of `$`, collisions inside the set and with existing files, invalid names, `a→b` with `b→a`, partial failure.

**Exit:** renaming 1,000 files previews live and can be undone in one step.

**Status:** code complete, with 248 tests passing. Tried in the running app on 1,200 files: live preview, collision errors, the run, Undo and Redo in one step, Esc and Page Down. The right-click entry and the real ⌘⇧R keystroke haven't been tried by hand.

Decided in M5:

- A rename is all or nothing. Any failure puts every file back, because a half-renamed set is harder to fix than an error.
- Folders are left out of the marked set, as in the prototype, but packages count as files. Inline rename still handles a folder, and the Rename key and ⌘⇧R go there when a lone folder is on the cursor.
- Find, Replace and Case apply to the name, not the extension.

### M6: Archives

Start with the spike, because the rest depends on its answer.

- [x] Spike: link the system `libarchive` with matching headers and confirm ZIP, TAR, GZ, 7z and RAR reading. If a format is missing or the linkage is unsafe, vendor the library.
- [x] `ArchiveSource` so archives open as read-only folders
- [x] Extract to the other panel, with preview rows
- [x] Copy out of an archive
- [x] Compress to a new ZIP or TAR.GZ
- [x] Decide how password-protected archives behave

**Tests:** malicious archives with `../` paths, absolute paths and symlink escapes; corrupt and truncated files; very large archives.

**Exit:** a malicious archive cannot write outside its target folder, and all listed formats open.

**Status:** code complete, with 306 tests passing. Tried in the running app: opening a ZIP and a 7z, copying a folder out, extracting a hostile TAR, and compressing to ZIP and TAR.GZ. Not yet tried by hand: password-protected archives and very large archives.

Decided in M6:

- The spike passed, with one change to the plan. macOS ships `libarchive` but no headers, so `Sources/CArchive` declares only the functions used, with signatures taken from libarchive 3.7. ZIP, TAR, GZ, 7z and RAR all read, so nothing is vendored.
- A damaged archive lists what comes before the damage and says so, rather than showing nothing.
- Password-protected archives aren't unlocked in v1. A ZIP lists normally, and extracting reports those files as password-protected. An archive that also hides its file names says so when opened.
- Inside an archive a location is a plain path through the file, such as `/x/a.zip/sub`, so tabs, history and session restore work unchanged.
- Archives are read-only. Move, Trash, rename and new folder are refused there, and nothing can be copied in.
- Files can be opened from inside an archive through a temporary copy. View Beside and Quick Look ask you to copy the file out first.
- Compressing keeps links, permissions and dates, but not extended attributes or resource forks.

### M7: Compare and sync

- [x] Tree comparer by name and date, size, or content
- [x] Byte comparison that stops at the first difference
- [x] Aligned two-sided view with per-row direction keys
- [x] Sync plan as an `OperationPreview`, run through the job queue
- [x] Deletions off by default and always to Trash
- [x] Deletion applies only to a file that exists on one side, never to both copies
- [x] Tolerance for FAT's 2-second timestamps
- [x] Unicode and case normalization for name matching
- [x] File diff view for two text files

**Exit:** a sync cannot run without showing its preview. Volumes with different case rules and Unicode forms produce no false differences.

**Status:** code complete, with 366 tests passing. Tried in the running app with real keystrokes: all three compare modes, the Differences filter, direction keys, skip, allowing deletions, the diff view, and a sync including a Trash. Disk images cover case rules and FAT dates. A sync across two real external volumes hasn't been tried.

Decided in M7:

- The compare screen is the sync's preview, and `runSync` only works from it, so a sync can't run unseen.
- A file changed after the comparison is refused at run time, on either side, and reported.
- A folder that can't be read shows as unreadable and its contents stay out. Otherwise everything in it would look missing and be offered for copying.
- A folder on one side only is one row, copied or trashed whole.
- The same date with different sizes is shown as a difference with no direction, because nothing says which side is right.
- Matching names ignore case when either volume does. Dates count as equal within 1 second, or 2 where a volume stores coarse times.
- Hidden files follow the panel setting, and system clutter such as `.DS_Store` and `._` files is never a difference.
- After a sync, rows the user skipped stay skipped, and a held Return can't start a second sync.
- A folder going to Trash is refused if its date changed since the comparison. Its date only shows changes directly inside it.
- Only regular files are read, so a named pipe shows as unreadable and a link's target is never opened for a line diff.
- The compare screen shows the left panel against the right. Pressing Space on a row shows the text diff.

### M8: Find Files

- [x] Search by name pattern and by content
- [x] Spotlight when the volume is indexed, folder walk otherwise
- [x] Scope: this folder, this volume or all volumes
- [x] Results open as a tab, usable for copy and compress
- [x] Return opens a result's folder
- [x] Cancel, and live results while searching

**Exit:** the same search finds the same files on an indexed internal volume and an unindexed external one.

**Status:** code complete, with 426 tests passing, repeated runs of the whole suite staying clean. Tried in the running app: name and content search, folder and volume scope, the results tab and its Folder column, Keep Results, Return to the folder and Back, closing with Esc, Cancel, and a search of the whole startup disk, with a test showing Spotlight answers from the top of the disk. The exit test is covered by comparing a disk image with a temp folder. ⌘1 and ⌘3 were tried in M8.5. Not yet tried by hand: All Volumes, a real unindexed external drive, stopping a long search with Esc, and copy and compress from results with real keys.

Decided in M8:

- The walk decides the answer, and Spotlight only makes hits arrive sooner. Every hit is checked by the walk's own rules, so an indexed volume and an unindexed one give the same files, and a folder Spotlight doesn't cover can't come back empty.
- Spotlight runs on a thread of its own, which nothing else touches. Stopping a query can wait on the thread that asked, so on the main thread it froze the app. It's built from arguments rather than a query string, because a string it can't parse raises an exception Swift can't catch.
- Hidden files, packages, other volumes and `/System` are left out of a search, the way a panel shows them. Content is matched as bytes with ASCII case folded, so accents and UTF-16 aren't matched.
- Content search never reads a file iCloud has taken off the disk, because that would download it. Such a file counts as unreadable.
- A Find tab left with nothing typed closes itself.
- Results stop at 100,000, and a search that didn't finish says so in the footer.
- Results arrive in the order found and are sorted once the search ends, so rows don't shift under the cursor.
- Move, Trash, rename and new folder need the real folder, and nothing can land in a results tab. Dropping or pasting into one is refused. Dragging out of one still follows the usual move or copy rule.
- A results tab reopens as its starting folder after a relaunch.

### M8.5: Icons and tabs

**Real file icons**

- [x] `FileIcons` in the app target, since the core has no UI imports
- [x] Icons by type from `NSWorkspace.icon(for:)`, cached by extension, so listing a folder reads nothing more from disk
- [x] Per-file icons for apps, other packages and custom folder icons, loaded off the main thread and cached by path, with the type's icon showing until they land
- [x] Links keep the system's arrow badge, and files inside archives use their type's icon
- [x] Icons at 16px in the existing 19px gap, so the name column doesn't move and rows stay 20px
- [x] The same icons in results tabs, multi-rename and compare
- [x] Hidden files dim their icon. `..` keeps its arrow
- [x] Preview rows keep the action's plus, alert or trash icon, so the action colour stands alone there
- [x] Update the colour rule in CLAUDE.md, DESIGN.md and this plan: green, yellow and red in a file's own icon come from that file and mean nothing

**Tabs**

- [x] Give each tab a stable id, because the strip is keyed by position today and that breaks once tabs move
- [x] A + button on the strip, and × on the selected or hovered tab. No × when a pane has one tab
- [x] Drag to reorder within a pane
- [x] Drag to the other pane. Its folder, history, sort, cursor, marks and results go with it, and that pane becomes active
- [x] Moving a pane's only tab leaves a new tab on the same folder, because a pane can't be empty
- [x] Keep moving a tab keyboard-first: ⌥⌘T to the other pane, ⌥⌘[ and ⌥⌘] to reorder, each with a menu item, a palette entry and a VoiceOver action
- [x] No tab moves while a preview, a bar, multi-rename or compare is open, because those hold on to their panel
- [x] A results tab keeps filling after a move, so a search finds its tab in either pane
- [x] Many tabs shrink to a minimum width and then scroll, so the strip can't push the panel wider

**Compare any two tabs**

- [x] `beginCompare` takes two folders rather than reading the panels, and keeps its checks: same folder, one inside the other, archives and results
- [x] With one tab in each pane, ⌘⇧D opens at once, as it does now
- [x] With more tabs, ⌘⇧D opens a status bar mode with both choices filled in from the visible tabs, so Return gives today's result and picking another tab takes one extra step
- [x] Two tabs in the same pane can be compared. The first is the left side of the compare screen
- [x] Sync still runs only from the compare screen, and it refreshes whichever tabs show those folders

**Also**

- [x] Prototype: + and ×, tab dragging, the compare choice, and sample coloured icons
- [x] Tests against real files for moving and reordering, including marks, history, a running search and the refused cases

**Exit:** a folder of mixed files shows the same icons as Finder with no slowdown at 100k files, a tab with marks and history can be moved across and back with only the keyboard, and two tabs in one pane can be compared and synced.

**Status:** code complete, with 457 tests passing. Tried in the running app with real input: icons in a mixed folder and in home, the + and × buttons, dragging a tab to the other panel, reordering it by either half of a tab, ⌥⌘T, ⌥⌘[, long titles truncating, the compare choice with its arrow keys and Return, icons and empty sides in compare, and a 100,000-file folder paging end to end at once. Moving and comparing with marks, history and a running search are covered by tests against real files. Not yet tried by hand: icons in multi-rename, ⌥⌘], a live theme change, and VoiceOver on the new tab actions. Icons were judged by eye rather than compared with Finder file by file.

Decided in M8.5:

- A row draws its type's icon at once, which reads nothing from disk, and its own icon arrives from a background queue. The newest 512 requests wait, newest first and each file once, which holds every row of two tall panels while scrolling past thousands doesn't build up work.
- A tab is a plain drag surface rather than a Button, which would take the mouse-down and stop the drag.
- Dragged tabs use a private type, `dev.commander.tab`, declared in `Commander-Info.plist` and visible only inside the app, so text fields and other apps can't take one. The system won't match an undeclared type to a drop.
- Dropping on a tab's left half lands before it, and on its right half after it.
- Sort keys swap between Ext and Folder as a tab moves between a folder and results, so a tab is never sorted by a column it doesn't show.

### M9: Release

- [ ] Listen to VoiceOver on every screen
- [x] Reduced motion
- [ ] See Increase Contrast on screen
- [x] Keyboard focus check
- [x] App icon
- [x] Signing for this Mac
- [x] Free Up Space: suggestions, largest items, Trash the chosen, then Empty Trash
- [ ] Use it as the daily file manager for two weeks and fix what comes up

**Exit:** Finder is no longer needed for daily file work.

**Status:** three items need a person, and Free Up Space hasn't been tried by hand. The VoiceOver work is done in code, with every row, status message, compare row, diff line and palette choice now spoken, and the end of a search announced, but nobody has listened to it. Increase Contrast is measured and coded, but the system setting hasn't been switched on to see it. The two weeks of daily use haven't started. A signed Release build runs, and lists and sorts 100,000 files in 1.3 seconds against the 3-second target. 458 tests pass.

The keyboard focus check ran on that signed build with real keys: after Find, Go to Path, the mark bar, the palette, a compare refusal and the viewer, the arrow keys still moved the cursor, and Tab crossed panels and back. Focus after multi-rename and compress was checked in their own milestones.

Decided in M9:

- Signing is local for now. `scripts/release.sh` with `IDENTITY` set to the Apple Development certificate gives a hardened, timestamped build whose identity holds across rebuilds, so Full Disk Access should carry over. It isn't notarized, so it's for this Mac only, and Gatekeeper rejects it on assessment. The certificate came from a free Personal Team and expires on 31 October 2027. Sharing the app needs the paid Apple Developer Program, and the same script then notarizes.
- The icon is `Commander/Commander.icon`, a native Icon Composer document, because that format can hold HDR and PNGs can't. The design is "Ignition": smoked-glass panels lit only by the green Copy key. The key sits at `extended-srgb` green 1.6, and its glow at 1.3 and floor at 1.1 add light over the panels with `plus-lighter`. Both glows are soft PNG layers from `scripts/icon-glows.swift`, because Icon Composer tints a layer by its alpha and nothing says it keeps SVG blur filters. The compiled icon was checked at 512 and 32 points. Whether the Dock lights it up needs an HDR display to see.
- Run buttons draw their own fill and use the keys' dark inks, because white on green was 3.2:1, on yellow 3.15:1, and a system prominent button turns grey in an inactive window. Trash red went from #D8412F to #D23C2A, for 4.75:1 with white.
- Increase Contrast is read directly from the system, because a theme forced in Settings is a plain appearance that wouldn't report it. Row bands have their own token, which stays put, so text on them gains contrast rather than losing it.
- A folder-watcher refresh stands aside during a rename, because listing halfway through could leave the cursor on a neighbouring file. That bug dated from M5, and a rare test failure exposed it.
- A short window drops the keys' printed names, so each key has a tooltip.
- A row press becomes a file drag only after moving 5pt, because a click always moves a little. Without that, a click could start a drag over its own panel and highlight the whole table. A file also can't drop back into the folder it's already in.
- A trackpad scrolls freely and settles on a whole row when it stops, because stepping 20pt at a time juddered. A mouse wheel still moves in whole rows.
- The viewer keeps one Quick Look view for every file, because a new one showed black until its first page was ready.
- A Shift range runs from where it began to the cursor, and pulling back unmarks only what it marked. A ⌘+click acts on mouse-up, because ⌘ held during a drag forces a move.
- The README's demo and screenshots come from the prototype, so no real files appear in public. They're labelled as the prototype.
- Free Up Space joined v1 late, by request. It takes the place of the panels like Compare, and the screen is its own Trash preview, so what runs is what's chosen. It reads the folders that `brew cleanup`, `go clean`, `pip cache purge` and `npm cache clean` empty rather than running those tools. Container images are left alone, because only their own tool knows which are in use.
- Only what tools make again starts chosen: app caches outside `com.apple.*`, `~/.cache`, Xcode DerivedData, simulator caches, aerial wallpapers, Copilot logs, and old versions with the newest kept. Installers in Downloads, Xcode archives, and `dist` or `build` folders are listed but never chosen for you.
- A build folder counts only beside the file that made it: `node_modules` beside `package.json`, `.venv` holding `pyvenv.cfg`, `.build` beside `Package.swift`, `target` beside `Cargo.toml`. Projects are looked for four levels into `~/projects`, `~/takehome` and `~/Developer`. Links are never suggested or followed.
- Sizes are space on disk, so a sparse disk image counts what it really takes. The largest list skips a folder that's mostly one listed item, so each size shows once, and hides anything a suggestion already covers.
- Suggestions always come from the home folder, and the heading says so. The largest list looks in Home by default, with the active panel's folder as the other choice, because a list from one place under a heading naming another was unclear. Anything chosen in the old list is dropped when the scope changes, so nothing off screen can be trashed.
- A group's heading shows whether all, some or none of it is chosen, and clicking it chooses or clears the whole group. The Mark menu acts on the cleanup rows while the screen is open, so ⌘A means the same thing everywhere.
- Empty Trash asks in the status bar like any permanent delete, D to confirm, and removes only what the Trash held when last looked at. It covers the home folder's Trash, not other volumes'.

### M10: Beyond Finder

Added at the user's request while M9 was under way, to close the gaps that would still send daily work to Finder. Share, Download Now, Remove Download and Checksum have no key of their own: they're in the palette, the File menu and the right-click menu.

- [x] New File: ⇧F4 or ⌥⌘N names an empty file in place, as New Folder does, then opens it in the editor
- [x] Get Info: kind, where, size and size on disk (folders measured), dates, owner, what opens it, iCloud state, locked
- [x] Permissions as an octal field for the keyboard and checkboxes for the mouse, and tags as a comma-separated list, both applied at once
- [x] Share and AirDrop through the system share picker, from the right-click menu or the palette
- [x] iCloud: rows not on this Mac show ☁︎ in the Size column, with Download Now and Remove Download
- [x] Eject the active panel's volume, or any from the palette, and Connect to Server through the Go to bar
- [x] Empty Trash also empties this user's Trash on other volumes
- [x] Undo and redo for copy and move
- [x] Find in the viewer, through files of any size, with the match marked
- [x] Content search matches accented text in either Unicode form, in lower, upper or capitalised case, and UTF-16 files
- [x] View Beside and Quick Look show files inside archives from a temporary copy
- [x] Password-protected archives can be opened and extracted
- [x] Compress keeps extended attributes and resource forks
- [x] Show All Files Below: a folder's whole tree as one flat results tab
- [x] SHA-256 checksums of the selection, opened in the viewer
- [x] Prototype: New File, Get Info, the viewer's find bar, the server address in Go to, and palette entries for the rest

**Tests:** real files throughout: undo and redo of copies and moves including Keep Both, a refused replace, a copy edited since and a filled place; permissions, tags and a link's permissions; a folder's size; ejecting a disk image; passwords on a ZIP made by `zip -P`; attributes and resource forks round-tripping through both formats and through `ditto`; Unicode and UTF-16 content; matches across 1 MB block edges.

**Exit:** none of the gaps above needs Finder.

**Status:** code complete, with 544 tests passing. Nothing in M10 has been tried in the running app yet: every item needs a hand check, most of all Connect to Server against a real share, Eject on a real drive, Share and AirDrop, iCloud download and eviction with a real iCloud Drive, Quick Look inside an archive, and the Get Info card with VoiceOver.

Decided in M10:

- Undo for a copy trashes the copies, and undo for a move moves the files back. Both are offered only when the whole job finished cleanly and every item landed at a new name, so Keep Both counts but a replace or a merge doesn't. An undo or redo never replaces anything: an item whose old place has since been filled stays where it is and is reported.
- A copy is trashed by undo only if it still matches its original's size and date, because one edited since belongs to the user now. Folders are checked by kind only, since their dates move as things are added.
- Get Info is a card over the panels, like the palette, not a separate window. It shows the cursor's item, or the folder on the `..` row. A link's own permissions mean nothing on macOS, so they're shown but not changed.
- iCloud state is read only in folders iCloud holds, because asking costs a lookup per file. Remove Download refuses a file that hasn't finished uploading or has unresolved conflicts, and a folder only goes when every file in it qualifies.
- Connect to Server is the Go to bar starting with `smb://`. NetFS mounts the share and the system asks for any password in its own dialog, so Commander never sees one. Ejecting moves panels showing the volume to the home folder first, and waits until no job or command is running.
- An archive password is kept in memory, by the archive's real path, until the app quits. It's never written anywhere.
- A ZIP stores attributes the way Archive Utility does, in `__MACOSX` AppleDouble entries, and a TAR.GZ as pax attributes. `com.apple.provenance` is left out, because only the system can write it. Listings hide `__MACOSX`.
- Files inside archives are unpacked for viewing only up to 256 MB, so the cursor passing a large file doesn't unpack it. The last 8 copies are kept and the rest removed, with all removed at quit.
- Content search builds every form of the text up front and looks for each with `memmem`. Mixed case outside ASCII, such as `äRGER`, and accents typed differently aren't matched.
- Show All Files Below is a Find for every name in the folder, so hidden files, packages and other volumes follow the search's rules.
- Checksums show in the viewer in `shasum -a 256` form, so the text can be saved and checked with `shasum -c`. They stop like a running command.
- A bug from M8 turned up on the way: the folder walk skipped the next folder's contents after a hidden file, because `skipDescendants` was called on a file. Find Files could miss whole folders. It's now only called on folders.

### M11: Daily comforts

Small things that come up every day, plus checking checksum files, which turned out to be small too. Each needs its keyboard route, palette entry, menu item and VoiceOver label, and the prototype gains each screen that changes. Keys go into the keyboard table as each item lands.

**Bookmarks**

- [x] ⌘D opens the bookmarks list in the status bar, as Total Commander's ⌃D hotlist does. 1 to 9 jump straight there, ↑ ↓ and Return choose, A adds the active panel's folder, X removes the chosen one
- [x] Bookmarks also appear in the Go menu, in the volumes and favorites menu, and in the palette as "Go to …"
- [x] Kept in UserDefaults as paths. A bookmark whose folder has gone stays in the list, dimmed, and says so when chosen, because its drive may only be unplugged
- [x] Archives and results tabs can't be bookmarked, since neither is a folder that's always there

**Panel filter**

- [x] ⌘⇧F opens a filter in the status bar. A mask such as `*.md` or plain text hides every row that doesn't match, as you type
- [x] The footer says "12 of 340 shown" and names the filter, so hidden rows are never a surprise
- [x] Marks on rows the filter hides are cleared, under the same rule as hidden files (data safety rule 7), so nothing unseen is acted on
- [x] The filter belongs to the tab and the folder. It survives a refresh, and leaving the folder or pressing Esc in the panel ends it

**New Link**

- [x] ⌥⌘L makes a symbolic link in the other panel to the cursor's item, as Total Commander's ⌃⇧F5 does, through the same naming bar and preview row as New Folder
- [x] The link holds the target's absolute path. A relative path breaks as soon as either end moves, which is the commoner case
- [x] Refused into an archive or a results tab, and never over an existing name

**Selecting text in the viewer**

- [x] Drag to select, ⇧ with the arrows and Page keys to extend, and ⌘C to copy. Selection is a byte range, so it works on files of any size
- [x] ⌘A selects the whole file, and copying stops at 64 MB with a note, so a huge log can't fill memory
- [x] In hex, the selection copies the bytes as hex text
- [x] Removes the shortcut comment in `ViewerPanel.swift`

**Checking checksum files**

- [x] Verify Checksums (⌥⌘S) on a `.sha256`, `.sha1`, `.md5` or `SHASUMS`-style file reads each `hash  name` line, the format Checksum (SHA-256) writes, and checks the files beside it
- [x] The kind of hash is taken from its length: MD5, SHA-1, SHA-256 and SHA-512, through CryptoKit
- [x] Results open in the viewer as `OK`, `FAILED` or `MISSING` per file, with a count first. It stops like a running command
- [x] Names in the file can't reach outside its folder, because they go through the same path check as archive entries

**Tests:** bookmarks saved, reloaded and kept when missing; the filter hiding rows, clearing hidden marks and ending on leaving; links made with the right target and refused over a name; selection byte ranges across wrapped lines, multibyte characters and the copy limit; checksum files with each hash kind, a changed file, a missing file and a `../` name.

**Exit:** a week of daily use without reaching for Finder's sidebar, a terminal to make a link, or `shasum -c`.

**Status:** code complete, with 564 tests passing after two review passes, and the prototype has the bookmarks bar, the filter, New Link and Verify Checksums. Nothing in M11 has been tried in the running app: the bookmarks bar's keys, the filter bar, a link made in the other panel, dragging and ⇧-arrow selection in the viewer with ⌘C and ⌘A, and checking a real `SHA256SUMS` all need a hand check, as does VoiceOver on the bookmarks bar.

Decided in M11:

- The filter uses Find's name rules: a mask with `*`, `?` or a comma matches whole names, and anything else matches inside names, ignoring case and accents. It applies to folders as well as files, and `..` always stays.
- Esc in a panel clears marks first, then the filter, then closes a results tab, so each press undoes one thing.
- A filter never hides a row a previewed copy or move would replace, because the consequence shows first. Making or renaming something the filter would hide clears the filter and says so.
- Choosing a bookmark from the bar, the Go menu or the palette all go through one check, which explains a folder that's gone. Bookmarks with the same name show their enclosing folder.
- Bookmarks are kept as paths in UserDefaults, and whether each folder is there is looked at once as the list opens, not on each redraw. Only 1 to 9 have digit keys; later ones are reached with the arrows.
- New Link names the link in the other panel, which becomes active for the naming, and takes the target's name or the next free one.
- The viewer selects bytes, not characters. In hex both ends are whole bytes and the copy is hex pairs. Esc lets go of a selection before it closes the viewer.
- Verify Checksums reads `hash  name`, `hash *name` and BSD's `SHA256 (name) = hash`. Lines it can't read are skipped rather than counted as failures. A name that leads outside the file's folder is reported as BLOCKED and never read.

### M12: Bigger jobs

**Find Duplicates**

- [x] Find Duplicates (⌥⌘D) in the active folder or volume, using Find's scopes and rules for hidden files and packages
- [x] Files are grouped by size, then by a hash of their first 64 KB, and only then compared byte for byte (more than eight alike at the start are hashed in full first, so each is read about once) with the comparison Compare already uses, so most files are never read in full
- [x] Hard links to one file aren't duplicates. APFS clones share their space, so they're shown but tagged, because trashing one frees nothing. The spike decides whether the clone ID from `getattrlist` is reliable enough
- [x] Results open as a results tab, grouped, with the space each group could free
- [x] Mark Extra Copies marks all but one in each group, keeping the oldest by default. Removal is only ever Trash, through the usual preview
- [x] Free Up Space links to it for the home folder

**More columns**

- [x] Created, Kind and Permissions can be shown as well as Name, Ext, Size and Modified, from the View menu, the header's right-click menu and the palette
- [x] The choice is global, because both panels share one column grid. Name keeps taking whatever room is left, and rows stay 20px
- [x] Each new column sorts, with ⌃⌘5 to ⌃⌘7
- [x] Listings read the extra values only while their column is shown, so the 100,000-file target still holds

**Changing dates**

- [x] Get Info's Created and Modified become editable for one item
- [x] Set Dates… sets them for the whole selection, as a bulk operation through `OperationPreview`, with the new date shown on each preview row
- [x] ⌘Z puts the old dates back
- [x] A link's own dates are set, never its target's

**Controlling the job queue**

- [x] Pause and Resume the running job. A copy pauses between blocks, never mid-rename, so a paused job leaves nothing half written
- [x] A queue list in the status bar shows waiting jobs. One can be moved to the front or cancelled before it starts
- [x] Quitting with a paused job asks, as it does with a running one

**Rename tokens from metadata**

- [x] `[EXIF]` for the date a photo was taken, with the same date format choices as `[YMD]`, read through ImageIO
- [x] `[Artist]`, `[Title]`, `[Album]` and `[Track]` from audio tags, read through AVFoundation
- [x] Read in the background and cached, so a 1,000-file preview stays live. A file without the value leaves the token empty and the row shows a warning. Every file is read rather than only the rows on screen, as decided below

**Tests:** duplicates across sizes, equal prefixes with different ends, hard links, clones, and hidden files; columns sorting and the listing staying fast; dates set, undone and refused on a locked file; a job paused mid-copy then resumed and stopped, checked byte for byte; tokens on sample photos and audio, and on files that lack them.

**Exit:** a folder of photos can be de-duplicated and renamed by date taken without another app, and a long copy can be paused for something urgent.

**Status:** code complete, with 602 tests passing. The prototype has the duplicates tab, the extra columns with the header's right-click menu, the dates bar, Pause and the queue list, with sample duplicates in Downloads. Nothing in M12 has been tried in the running app: a duplicates search of a real home folder and a whole volume, the group lines and notes, the columns' widths and the header's right-click menu, the dates bar and Get Info's date fields, pausing a long copy to an external drive, the queue list's keys, and renaming real photos and songs all need a hand check, as does VoiceOver on the duplicates tab and the queue list. iTunes-style tags in `.m4a` files are read but not tested, since the tests make only MP3s.

Decided in M12:

- Two files are clones when they're on one volume with the same APFS clone ID from `getattrlist`. The spike found an unchanged clone keeps its original's ID, a plain copy or a clone written to since gets one of its own, and a hard link shares the inode. A group frees one size for each set of blocks beyond the first, so a pair of clones frees nothing.
- Empty files, links, packages and iCloud placeholders are left out of Find Duplicates: every empty file matches every other, a link isn't a copy, a package isn't one file, and reading a placeholder would download it.
- Duplicates arrive all at once when the search ends, since nothing is known to be one until then. Groups are ordered by the space they'd free, with a line above each and the space on its first row. A copy left on its own after the others go drops out of the tab.
- A duplicates tab can trash, because its Folder column shows where each copy is. Moving and deleting from it are still refused. Preview rows in any results tab now match by path, because names repeat there, which duplicates always do.
- Mark Extra Copies keeps the oldest by modified date, or the newest from its second palette entry, with ties going to the shortest path. It looks only at rows on show, so a filter can't leave a group with nothing kept.
- Kind is read from the extension and remembered, so it costs nothing to list or sort, and a link's kind is Alias as in Finder. Created and permissions are read only while their column is shown or a tab is sorted by them. Sorting by a hidden column shows it, and hiding a column sorts tabs that used it by name. Inside archives both stay blank.
- Dates are typed as `2024-03-12 14:30` in this Mac's time zone, and a blank field leaves that date alone. Both fields open blank, with the cursor's date only as a hint, because a filled field would set that date on every marked file even when only the other one was meant. Return in an untouched Get Info date changes nothing, since the field shows no seconds. Set Dates has no colour of its own, like rename, since it neither moves nor removes anything. Each preview row shows its new date in its column in bold, and a new created date also shows beside the name while the Created column is hidden. It isn't offered in archives or results tabs.
- Jobs pause between blocks of a file, whose bytes so far sit under the hidden temporary name, and between files and items. A rename or a compress can only wait to start, and an extract pauses between archives, because a folder being unpacked is already at its name. So Pause is turned off for a running rename, compress or one-archive extract rather than showing Paused while it carries on. Pause, Resume and the queue list have no keys of their own: they're in the palette, the File menu and the job bar.
- Rename tokens read every file's tags, not only the rows on screen, because two new names can only be checked against each other once both are known. They're read in batches of 32 in the background, kept for the session, and Rename waits until they're in. `[EXIF]` uses the date taken, or failing that the date digitized, and `[Track]` has two digits. A `/` or `:` in a tag becomes `-`.

### M13: Your own commands, checked copies and paired panels

Added at the user's request. Three small things that each save a trip to a terminal or a second look: shell lines kept under a name, copies read back before they're trusted, and two panels that walk mirrored trees together.

**User commands**

- [x] A user command is a name and a shell line. It runs as the command line does: through the login shell, in the active panel's folder, with output in the viewer, and it stops the same way
- [x] The line gets the panel's state from the shell itself, with no placeholder syntax of our own: `$FILE` is the cursor's item, `$DIR` the active folder, `$OTHER` the other panel's folder, and `"$@"` the marked files, or the cursor's item when nothing is marked
- [x] Those values are passed as environment variables and arguments, never pasted into the line, so a name with spaces, quotes or `;` can't become shell syntax
- [x] ⌘⇧L opens the commands list in the status bar, as ⌘D does for bookmarks. 1 to 9 run one straight away, ↑ ↓ and Return choose. Each row shows the line beside its name, so what will run is on screen before the key is pressed
- [x] Each command is also in the palette under its name, and in a Commands menu
- [x] Added, changed and removed in Settings, and kept in UserDefaults as bookmarks are
- [x] Not offered inside an archive, where files have no path a shell can use. In a results tab `$DIR` is the folder the command line already uses there

**Verify copies**

- [x] A setting, off by default. When on, each copied file is read back and compared with its source byte for byte, with the comparison Compare already uses (`TreeComparer.sameBytes`)
- [x] The check comes before anything depends on the copy: before a temp file is renamed over an existing file (rule 1), and before a move deletes its source (rule 2)
- [x] A copy that doesn't match is removed, its source is kept, and the item is reported as failed with the rest of the job carrying on. Stopping during a check treats that file as not copied
- [x] Skipped when the copy stays on a volume that clones (`volumeSupportsFileCloning`), because a clone shares its source's blocks and there is nothing to compare
- [x] Only regular files are read. A link is never followed (rule 4)
- [x] Progress names the file being checked, and the job's total counts the bytes twice, so the bar doesn't stall at the end
- [x] Sync gets it for free, since it copies through the same engine. Compress and extract don't: an archive has its own checksums

**Browse Together**

- [x] ⌥⌘B pairs the two panels, as Total Commander's synchronous directory changing does. Opening a folder in the active panel opens the folder of the same name in the other, and going up goes up in both
- [x] If the other panel has no folder of that name, it stays where it is, the pairing ends and the status bar says so, so the panels never drift apart unnoticed
- [x] Only steps are followed. A jump (Go to, a bookmark, back, forward, or changing tab in either panel) ends the pairing, because the two folders no longer correspond
- [x] The other panel's volume decides whether names match, so `Docs` finds `docs` only where case doesn't matter
- [x] Works inside archives, which list as folders. Not offered while either panel shows results
- [x] One mark in the status bar shows it's on. It isn't kept across a relaunch

**Tests:** real files throughout: a user command receiving names with spaces, quotes, `;` and newlines intact, with marks and without; a verified copy and move across two disk images, a copy altered between write and check being removed with its source kept, a clone being skipped, and a stop mid-check; paired panels stepping in and out, a missing folder ending the pairing, a jump ending it, and a case-sensitive image against a case-insensitive one.

**Exit:** a week without opening a terminal for a line that's been typed before, a move to an external drive that is known to have arrived whole, and two mirrored trees compared folder by folder without navigating twice.

**Status:** code complete, with 634 tests passing. The prototype has the commands bar with sample commands, their palette entries, and Browse Together with its mark in the status bar; its light and dark switch moved to ⌃⌘L to free ⌘⇧L. Nothing in M13 has been tried in the running app: the commands bar's keys, the Commands menu, adding and editing commands in Settings, a verified copy and move to a real external drive with the job bar's "Checking" name, and Browse Together through real mirrored trees all need a hand check, as does VoiceOver on the commands bar and the Together mark. The prototype has no Settings screen, so Verify Copies isn't drawn there.

Decided in M13:

- A user command sits outside the data safety rules. It's the user's own shell line, Commander can't preview it, and nothing it does can be undone with ⌘Z. Showing the line on its chip, and in its tooltip, before it runs is the only guard.
- The variables are `$FILE`, `$DIR` and `$OTHER`, as planned, without a prefix. They're set only for the command's own shell, so the risk is a script reading one it never set, which is rare, and short names are what make a line quick to type. `$0` is the command's name. On the `..` row `$FILE` is empty and nothing is selected. `$OTHER` is empty while the other panel is inside an archive, since the folder holding the archive would send a write somewhere unseen.
- Commands are kept as typed, since Settings saves on each keystroke, and trimmed only when run. The commands bar and the bookmarks bar are one status-bar list with their own chips and keys. One with an empty line says so rather than running. The palette and Commands menu list them by name, or by line where there's no name.
- The spike found `F_NOCACHE` alone still reads a fresh copy from memory, since its pages are already cached. Writing the copy's pages out and dropping them with `msync(MS_SYNC | MS_INVALIDATE)` first, then reading with `F_NOCACHE`, made a 1 GB read-back take ten times as long, which is the disk. So Verify does that, and catches a failing drive as well as a bad transfer, at the cost of reading each byte from the disk once. A volume that can't map files is still read back, if only from the cache, rather than every copy to it failing.
- The setting is read as each job is queued, so changing it can't alter a job halfway. A move within one volume is a rename and has nothing to check. A file whose check fails is named in the job's report with the reason, like any other failure.
- Browse Together follows a step only once the other panel has listed its folder, so quick steps in a row are followed in order. If that listing takes more than three seconds, as a sleeping network drive's can, the pairing ends and says so rather than leaving the panels apart under the mark. A folder that vanishes and sends a panel up counts as a jump. The other panel follows into an archive of the same name too, since archives list as folders, but not into an archive inside an archive, which doesn't open.

### M14: Rich previews in View Beside

- [x] Extend F3 / ⌘Y in the opposite panel. Route Word, Excel, PowerPoint, RTF and iWork to the existing Quick Look view, including local iWork document packages. Keep ordinary directories and app bundles out.
- [x] Format JSON without rewriting strings, number literals, duplicate keys or key order. Invalid JSON stays readable as source.
- [x] Highlight YAML, Swift, Python, JavaScript, TypeScript, shell, Go, Rust, C, C++, Java, C#, HTML, CSS, SQL and XML. Show logical line numbers outside copied text.
- [x] Render Markdown headings, lists, tables and code with Foundation and AppKit, without loading linked resources.
- [x] Switch between preview, source and hex by keyboard, header or command palette. Search and copy displayed text in rich text modes. Keep the paged reader for large files, command output and raw bytes.
- [x] Update the prototype, keyboard map and viewer tests.
- [ ] Try complex Office and iWork documents on a real display, including a bundled document, and check VoiceOver navigation and focus with Quick Look.

Rich text uses at most 2 MiB of UTF-8 input and 4 MiB of formatted output. Output over that limit, or any line over 20,000 characters, falls back to source, because the text view lays out a whole line at once and a minified file would freeze the app. After 30,000 highlights or Markdown styles the rest stays plain, without losing formatting, line numbers or search. Saving the file on show keeps the place in it. Markdown above 256 KiB shows source immediately while the preview renders. Only one Markdown parse runs at a time, and queued files the cursor has left are skipped.

Text files with ambiguous extensions such as `.key` and `.ts` stay searchable. Quick Look controls document layout and may not reproduce every feature; Open With remains available on the file. Page and arrow keys navigate the embedded document, while Tab, Esc, H and F3 still reach Commander. Search in Commander applies to text and hex, not Quick Look's document internals.

## Open questions

None. Decided along the way: the domed keys are a SwiftUI `ButtonStyle`, macOS 26 is the minimum, ⌘↓ opens a package as a folder, New, Compress and Extract stay neutral, and run buttons repeat the count.

## Risks

- **Data loss in M3.** This is the largest risk, which is why that milestone has the strictest tests and later work depends on it.
- **Laptop F-keys.** They need Fn or a system setting, so the ⌘ shortcuts must be first-class, not a fallback.
- **Privacy prompts.** Unsandboxed apps still trigger them, and protected folders need Full Disk Access.
- **Spotlight gaps.** External volumes are often unindexed, so Find Files needs the folder walker from the start.
- **Performance on other Macs.** A 100,000-file folder has been measured on one Mac only, and the prototype says nothing about native speed.
