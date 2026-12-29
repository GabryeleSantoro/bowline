# M8 Workspaces & logs: plan and notes

Spec rows: `docs/superpowers/specs/2026-11-06-bowline-design.md` (Productivity, M8). Branch `worktree-m8-workspaces-logs`, one commit + push per task. No tag until all tasks and the manual check pass. Multi-host snippet run stays M7; `AppModel.openWorkspace` is built so it can call it.

Verified: SwiftTerm `LocalProcessTerminalView.dataReceived(slice:)` is `open` (byte tap for logs and activity dots). No `bell` hook on the local view, so dots = output + exit only. OSC 7 arrives via `processDelegate.hostCurrentDirectoryUpdate` (string, `file://host/path`).

## Tasks
1. **Core model.** `PaneLayout` + `Axis` Codable. `Workspace {id, name, layout, panes:[WorkspacePane{hostID?, title?, cwd?}]}` (layout leaves are placeholder ids, `panes` zipped in reading order). `VaultData.workspaces`, `lastSession: [Workspace]?` (decodeIfPresent). `Workspace.pruned(hostIDs:)` drops panes of deleted hosts.
2. **Open/save templates.** `openTab(layout:)`; `AppModel+Workspaces`; Cmd+S saves current tab (palette + menu); list in palette.
3. **Restore on restart.** Save `lastSession` on quit only (each save rewrites `.bak`; a crash loses it). Restore after startup.
4. **Status dots + zoom.** Activity flag set on first byte after blur, cleared on focus; `zoomed` pane per tab.
5. **Cwd.** Local panes via `directory:`; OSC 7 tracked. SSH cwd restore skipped (ceiling noted).
6. **Log format (Core).** Header + length-prefixed ChaChaPoly frames (data/resize); truncated tail stops cleanly; tamper rejected; 0600 in 0700 dir.
7. **Log writer (App).** Buffer on main, flush to serial queue; log resize; skip mosh.
8. **Viewer.** Logs tab, read-only TerminalView replay at recorded size, search, bookmarks sidecar.

## Manual check (merge-blocking)
- Split a tab 2×2, Cmd+S, quit, relaunch: layout restored.
- `ls --color` / `cat` coloured output in a session, open its log: colours replay.

## What shipped
- Workspaces: Cmd+S (Terminal menu / palette) saves the tab's layout + hosts under a name (same name replaces); palette opens them. Tabs open at quit reopen on launch (Settings toggle). Local panes restore their cwd (read from the kernel, no shell cooperation).
- Status dots: blue dot on a pane that printed while unfocused; orange dot on its tab. Cmd+Shift+Return zooms the focused pane.
- Logs: opt-in (Settings → Record session logs), sealed with the vault key, in `Application Support/Bowline/logs/`. Vault sidebar → Session Logs (Cmd+Shift+L): replay scrubber, Cmd+F search over what's replayed, bookmarks with comments, delete.

## Departures and ceilings
- No bell dot: SwiftTerm's local view has no overridable bell hook. Dots are output + exit only.
- Remote (ssh) cwd isn't restored; serial panes are left out of saved workspaces.
- Last session is saved at quit only; a crash loses it.
- No UI to delete or rename a workspace template yet (edit `workspaces` via re-saving under the same name).
- "One recent log per host" is not enforced: logs are kept until deleted in Session Logs.
- Replay: resize events call `resize(cols:rows:)`, which soft-resets the emulator; the frame is fixed at the starting size. List view decrypts only each file's first frame; opening a log decrypts all of it into memory.
- Multi-host snippet run is M7's follow-up; it can call `AppModel.openWorkspace`.

## Manual check (merge-blocking for the v0.8.0 tag; not yet run)
- [ ] Open a 2×2 tab, Cmd+S, name it, quit, relaunch: the 4 panes return; palette lists the workspace and opens it.
- [ ] Local pane `cd /tmp`, quit, relaunch: that pane starts in `/tmp`.
- [ ] Settings → Record session logs on; open a local terminal, run `ls -G` / `printf '\e[31mred\e[0m\n'`, close it. Vault → Session Logs shows it; replay shows red; slider back/forward works; Cmd+F finds text; add a bookmark, relaunch, it is still there.
- [ ] Output in a background pane shows the blue dot; focusing clears it. Cmd+Shift+Return zooms and unzooms.
