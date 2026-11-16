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
