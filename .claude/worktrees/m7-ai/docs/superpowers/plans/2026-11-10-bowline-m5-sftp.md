# Bowline M5 — SFTP

**Goal:** a dual-pane SFTP browser with transfers, conflicts, edit-and-upload, file operations and bookmarks.

**Spec:** `docs/superpowers/specs/2026-11-06-bowline-design.md` (M5 row of §7; §5 "SFTP" rows; D9)

## What shipped

| Feature | Where |
|---|---|
| SFTP v3 client (pipelined, 32 KB chunks × 32 in flight) over `ssh -F <conf> -s <alias> sftp` | `SFTPClient` (core) · `Launch.sftp` |
| Reuses an open terminal's ControlMaster; otherwise signs in through the askpass broker and private agent, with prompts owned by the pane | `AppModel.startSFTP` · `handleAskpass` (pane owners) |
| One file system interface for this Mac and remote hosts, so every pane pair works (local↔remote, remote↔remote across hosts, local↔local) | `FileVolume` · `LocalVolume` · `SFTPClient: FileVolume` |
| A fixed **SFTP** tab next to Vault (Termius layout) with two panes, each on This Mac or any SSH/Mosh host | `SFTPView` · `FilePane` |
| Path bar (accepts `~/…` and relative paths), enclosing folder, refresh, show hidden files | `FilePaneView.header` · `AppModel.go` |
| Transfers: drag from Finder, drag between panes, or "Copy to <other side>"; whole folders | `AppModel.copy` / `drop` · `Transfer.plan` / `run` |
| Drag remote rows to Finder: a file promise (`FileRepresentation`, `.data` or `.folder`) that downloads through the Transfers list on drop | `DraggedFile` · `AppModel.download` |
| Transfers list: progress, cancel, errors, 2 at a time, Clear Finished | `TransfersView` · `pumpTransfers` |
| Conflicts: Replace / Keep Both (`name (1).ext`) / Skip, with Apply to all | `ConflictSheet` · `RemotePath.uniqueName` |
| Open, Open With…, and "Upload changes?" banner when the temp copy is saved | `openFile` · `watchEdits` · `upload` |
| Open With… → "Always open .ext files with this app"; Settings → SFTP lists and removes them | `OpenWithMemory` · `SettingsView` |
| View → Refresh (⌘R) and Show Hidden Files (⇧⌘.) on the focused pane, only while the SFTP tab shows | `BowlineCommands` · `FocusedValues.filePane` |
| Rename, Permissions (rwx grid + octal), New Folder, Delete (remote: recursive, confirmed; local: to the Trash) | context menu · `PermissionsSheet` |
| Per-host bookmarked folders | `Host.bookmarks` (optional, old vaults decode) · bookmark menu |
| Host menu → Browse Files (SFTP); palette → SFTP | `AppModel.browse` |

## Deviations from the spec

1. **One SFTP tab, not one per pane pair.** It sits next to Vault, like Termius. Two panes cover "any host per pane".
2. **Drag to Finder goes through SwiftUI's `FileRepresentation`**, not a hand-made `NSFilePromiseProvider`. The download shows in Transfers. Its temp copy stays in `$TMPDIR` (Finder copies from it; macOS purges it).
3. **Edit watcher polls** every 2 s instead of a `DispatchSource` per file. It catches both in-place and atomic (rename) saves. Temp copies stay in `$TMPDIR` after quit, since one may hold unsaved-to-server edits.
4. **App memory is opt-in per pick**: a checkbox in Open With…, not a Settings editor. Settings → SFTP lists the remembered apps and removes them. The app is stored by path; if it's gone, Open falls back to the default app.
5. **⌘R / ⇧⌘. are menu commands**, not view shortcuts: both panes and every hidden tab stay alive, so they act on the pane with keyboard focus, and only while the SFTP tab shows. Click a pane first. Refresh and Show Hidden are also in each pane's ••• menu.
6. **Cancelled or failed files are removed** at the destination rather than left half-written. With Replace that means the old file is gone too.
7. **Symlinks inside a copied folder are skipped** (following them could loop). A selected symlink is followed. Names are decoded as UTF-8, and names a server could use to leave the folder (`..`, anything with `/` or NUL) are dropped from listings.
8. **Not built (add when asked):** column sorting (folders first, then name), preserving mtimes, resuming a transfer, remote→remote without going through Bowline (each chunk passes through the app).

## Verification

- `swift test` (100 tests). New: `SFTPTests` against `/usr/libexec/sftp-server -d <tmp>`: file operations (mkdir, list attributes, chmod, rename refusing to overwrite, missing file status, recursive delete that removes a symlink without following it); a folder round trip (odd-sized file, empty file, empty subfolder) up and back byte for byte with progress totals matching; a cancelled 256 MB transfer leaves no partial file; truncated or lying replies throw instead of crashing; Keep Both naming; unsafe names; `start` failing with ssh's last stderr line.
- `sftpOverSSHReusesTheSession`: after `echo OK` over the throwaway sshd, `ssh -s sftp` with the rendered config lists home, and the sshd log shows one sign-in in total (D7 reuse).
- **Acceptance, 1 GB:** a one-off probe copied a 1 GiB file both ways through the client and `sftp-server` in a debug build: 1.16 s up, 1.14 s down. Cancel is covered by the test above. Not kept in the suite (2 GB of disk churn per run).
- **Drag item probe:** a one-off script registered the `DraggedFile` shape in an `NSItemProvider` (the bridge `.draggable` uses). Remote rows offer `public.url` then `public.data` (`public.folder` for folders); nothing downloads at drag start; a URL import (pane to pane) returns the `bowline-sftp://` URL with no download; a file load runs one download and keeps the name. Which of the two Finder takes is checklist item 6.
- `scripts/bundle.sh debug` builds and signs the app. The app UI was not launched (it would open the real vault and Keychain).

### Manual checklist

1. SFTP tab → left pane shows your home folder; right pane → Choose a Host → a key-only host lists its home with no prompt.
2. With a terminal open to the same host, the SFTP pane connects instantly (no second sign-in). With none, a password host shows the password dialog titled "SFTP · <host>".
3. Drag a file from Finder onto the remote pane → it appears in Transfers with progress and shows up in the listing.
4. Copy a 1 GB file (`mkfile 1g big.bin`) to the host → progress moves; Cancel → the remote file is gone.
5. Copy the same file again → Replace / Keep Both / Skip; Keep Both makes `big (1).bin`. Select several existing files with Apply to all.
6. Drag a remote file, then a remote folder, onto the Finder desktop → each shows in Transfers as "→ Finder" and lands with its real name (not a `.webloc`). Drag a remote row onto the left pane → it copies, with no "→ Finder" entry.
7. Double-click a remote text file → it opens in your editor; save → the "changed. Upload?" banner → Upload → `cat` it on the host. Right-click → Open With… → tick "Always open" → double-click another file of that type → it opens in that app; Settings → SFTP lists it, Remove → back to the default app.
8. Right-click → Rename, Permissions (tick group write → octal 0664 → `ls -l` agrees), New Folder, Delete (remote asks, local goes to the Trash).
9. Bookmark a remote folder, go elsewhere, pick it from the bookmark menu; restart and it's still there.
10. Host list → right-click → Browse Files (SFTP); ⌘K → "SFTP".
11. Quit during a transfer → the alert mentions the transfer.
12. Click a pane's table → ⌘R refreshes it, ⇧⌘. toggles its hidden files (the other pane doesn't change). Switch to a terminal tab → both are greyed out in the View menu.
