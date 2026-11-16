# Bowline M3 — Terminal Power

**Goal:** split panes with broadcast input, a command palette, themes and fonts, find, and the §6 terminal behaviours.

**Spec:** `docs/superpowers/specs/2026-11-06-bowline-design.md` (M3 row of §7; §5 "Terminal" rows marked 3; §6)

## What shipped

| Feature | Where |
|---|---|
| Split panes (≤16): ⌘D right, ⇧⌘D down, ⌘] / ⌘[ next/previous pane, drag dividers | `PaneLayout` (core, tested) · `PaneTree` in `RootView.swift` (native `HSplitView`/`VSplitView`) |
| Connect several hosts in one split tab (host multi-select, group menu) | `AppModel.connectInSplit` · `PaneLayout.grid` |
| Broadcast input (⌘B): every pane in the tab gets the keys, ⌃C included, and pastes | key monitor in `AppModel.init` → `TermView.mirror` |
| Find (⌘F, ⌘G, ⇧⌘G) | SwiftTerm's own find bar, reached through `performTextFinderAction` |
| Command palette (⌘K: hosts, tabs, actions) · tab jump (⌘J) | `Views/CommandPalette.swift` |
| 15 bundled themes, separate light/dark choice, per-host/group theme (inherited) | `Themes.swift` · `ConnectionSettings.themeName` |
| Font family (installed fixed-pitch), size, zoom ⌘+ / ⌘− / ⌘0 | Settings · `AppModel.zoom` |
| Tabs: drag to reorder, double-click or right-click to rename, middle-click close | `TabStrip` |
| §6: scrollback 10 000, cursor style + blink, Option-as-Meta toggle, right-click menu (Copy, Paste, Select All, Clear Scrollback, Find), paste guard over 5 lines | `TermView`, Settings |

## Deviations from the spec

1. **Broadcast mirrors key events, not bytes.** `LocalProcessTerminalView` writes typed bytes straight to the pty (`inputSender.replaceDelivery`), so no byte stream can be tapped. A local `keyDown` monitor hands each non-⌘ key event to every other pane's `keyDown`, so each pane encodes it for its own terminal modes (application cursor keys etc.). Terminal replies (cursor reports, focus and mouse events) are never mirrored. Ceiling: IME marked text is composed per pane.
2. **Customisable shortcuts** use macOS itself: System Settings → Keyboard → Keyboard Shortcuts → App Shortcuts rebinds any Bowline menu item by title. No in-app editor.
3. **Not built (add when asked):** keyword highlighting, "Move tab to new window" and pane pop-out (the app has one window scene), dragging panes to rearrange, `.itermcolors` import, per-host font size, copy-on-select, a custom bell (SwiftTerm's `bell` is a protocol-extension default, so it can't be overridden; it beeps).
4. **Themes:** 15 bundled palettes rather than 40+.
5. **Option as Meta** defaults to off (as in Terminal.app), so Option still types characters on non-US layouts.
6. **Split** opens a fresh session to the focused pane's host (or a new local shell).

## Verification

- `swift test`: `PaneLayoutTests` (split, remove/collapse, grid) and `themeInheritsNearestFirst`.
- Driven once with a throwaway in-app driver (temp data dir, not committed): four local panes laid out 2×2, all in the window with real frames; `uname` typed as key events reached only the focused pane with broadcast off and all four with broadcast on; the ⌘K palette rendered over the panes.

### Manual checklist

1. Connect a host, ⌘D three times → four panes. ⌘B, type `uname` ⏎ → all four answer. ⌘B again → only the focused pane gets keys.
2. ⌘K, type part of a host name, ⏎ → it connects in a new tab. ⌘J lists tabs only.
3. ⌘F in a pane → find bar; ⌘G steps through matches.
4. Settings → Theme: switch macOS light/dark → panes follow. Set a theme on a group → its hosts use it on the next connect.
5. Drag a tab past another; double-click a tab to rename it.
6. Paste six lines → confirm dialog.
