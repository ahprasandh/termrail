# TermRail

A workspace sidebar for the **native macOS Terminal.app**. TermRail does no terminal emulation:
it is a translucent rail on the left of the screen that groups Terminal windows into workspaces
and drives them through AppleScript. Terminal itself (profiles, ⌘T, scrollback, Ctrl+R) is untouched.

![TermRail: workspaces in a sidebar beside Terminal.app](docs/illustration.svg)

- **Workspace = a group of tabs.** One window's tabs can belong to different workspaces
  (e.g. window 1 tabs 1–2 → "api", tabs 3–7 → "web"), and a workspace can span windows.
- **Search:** the box at the top of the rail (or ⌃⌥F) filters all tabs by name, folder, program,
  title or workspace; every word must match. Enter opens the top result, Esc returns to Terminal.
- **Organizing fast:** click the checklist icon at the top of the rail (Organize mode). Every workspace
  opens up, each tab gets a checkbox; click tabs to tick them, then *Move to → workspace / Unsorted /
  New workspace…*. Stays in Organize mode until *Done*, so you can sort several batches.
  You can also drag a tab (or a ticked selection) onto a workspace or *Unsorted*, and ⌘-click works
  as a quick select outside Organize mode.
- **Reorder tabs in a workspace:** drag a tab onto another tab to put it just above it (a blue line
  shows where), or right-click → *Move up / Move down*. This sets the rail order and the ⌃⌥←/→ order;
  Terminal's own tab bar order can't be changed by scripts.
- **After Terminal restarts** (quit, reboot, update), tabs come back with new IDs. TermRail waits for the
  restored tabs to settle, then puts each back by its folder, but only when the folder is unambiguous:
  exactly one workspace remembers it and no more tabs are open there than that workspace had.
  Anything else stays in Unsorted, and the rail says how many were restored and left.
- Tabs not in any workspace are listed under **Unsorted**, grouped by window.
  Right-click a tab → *Rename tab…*, *Move to*, *New workspace from this tab…*, *Remove from workspace*.
  Renaming sets Terminal's own tab title (same as Shell → Edit Title, ⇧⌘I), so it shows in both places.
  Right-click a window header → *New workspace from these tabs…* or *Move all to*.
- Click a workspace → its window comes forward, the tab you last used in it is selected,
  and the window snaps to the right of the rail. The rail lists only that workspace's tabs.
- **⌘T joins the workspace you're in**: the new tab is added to the workspace of the tab you were on.
- Terminal's own tab bar still shows every tab in the window; the grouping lives in the rail.
  Use ⌃⌥← / ⌃⌥→ to move between tabs of the current workspace only.
- **New workspace** creates an empty group; no Terminal window opens. Fill it by right-clicking tabs →
  *Move to*, or right-click the workspace → *New tab in this workspace* (opens in the window you're in).
- Each workspace's tab folders are recorded every ~30 s. If all of its tabs are closed, right-click it →
  *Reopen tabs* to get them back in a new window. A plain click never opens windows.
- The rail only shows while Terminal is the frontmost app.
- **⋯ menu** at the top of the rail: New workspace…, Hide rail (⌃⌥0 or open TermRail from Spotlight to bring it back), Quit TermRail.

## Build and install

Needs the Xcode Command Line Tools (`xcode-select --install`), macOS 13+.

```bash
cd ~/workspace/personal/termrail
chmod +x build.sh
./build.sh
```

This installs `~/Applications/TermRail.app`. Open it with Spotlight: ⌘Space → **TermRail**.
To start it at login: System Settings → General → Login Items → add TermRail.

## Permissions (first run)

1. **Automation → Terminal**: macOS asks the first time TermRail reads Terminal. Allow it.
2. **Accessibility**: only needed for the rail's *New tab* button and for rebuilding workspaces with
   several tabs (Terminal's AppleScript can't create tabs, so TermRail sends ⌘T).
   System Settings → Privacy & Security → Accessibility → add TermRail.

The build is ad-hoc signed, so after each rebuild macOS may ask for these again.
If it stops working after a rebuild, remove TermRail from both lists and re-add it.

## Keys

| Key | Action |
| --- | --- |
| ⌘T | New tab, added to the current workspace |
| ⌘N | New window → its tab appears under Unsorted |
| ⌃1 … ⌃9 | Jump to workspace 1–9 (order in the rail; right-click → Move up/down) |
| ⌃⌥↑ / ⌃⌥↓ | Previous / next workspace |
| ⌃⌥← / ⌃⌥→ | Previous / next tab within the current workspace |
| ⌃⌥0 | Show / hide the rail |
| ⌃⌥F | Search tabs (Enter opens the first match, Esc closes) |

These keys only work while Terminal is the frontmost app; other apps keep their shortcuts.
macOS's "Switch to Desktop 1–9" shortcuts also use ⌃1–9 and win if they're on; the rail warns
if so. Turn them off in System Settings → Keyboard → Keyboard Shortcuts → Mission Control.

## Shell hook (recommended)

TermRail learns about Terminal through events instead of polling:

- **Tabs opened / closed / switched**: macOS accessibility notifications from Terminal
  (uses the Accessibility permission TermRail already has).
- **Each tab's folder and running command**: a tiny zsh hook. Add this to `~/.zshrc`:

  ```zsh
  source ~/workspace/personal/termrail/shell/termrail.zsh
  ```

  On every prompt and command it writes `~/.termrail/tabs/<tty>` (builtins only, no extra
  processes); TermRail watches that folder. Existing tabs pick it up after `exec zsh` or reopening.

Without the hook, TermRail falls back to one batched `ps` + `lsof` every 30 s for those tabs.
A slow safety re-read of Terminal runs every 15 s (60 s when Terminal isn't in front).

## Recommended Terminal settings

- **Pro theme, transparent**: Terminal → Settings → Profiles → Pro → Window → Background
  color & effects: Opacity ~75%, Blur ~50%. Click **Default** to make Pro the default profile.
- **Tabs stay in the project**: Terminal → Settings → General → *New tabs open with*: **Same Working Directory**.
- **Don't merge windows**: System Settings → Desktop & Dock → *Prefer tabs when opening documents*: **Never**
  (the rail warns if it's set to Always).

## Shell history (Ctrl+R)

TermRail doesn't change history. Terminal's default behavior applies: each tab searches the shared
history from closed tabs plus its own commands, not what other open tabs are typing.
A workspace rebuilt by TermRail opens fresh tabs, which behave like any new Terminal tab.

## Known limits

- The rail and the Terminal window are separate windows. Dragging a Terminal window away unsnaps it
  until you click its workspace again.
- Workspaces remember **folders**, not scrollback. Rebuilding a closed workspace gives fresh tabs;
  on-screen output is not restored.
- Tabs are tracked by their tty. If Terminal restarts, memberships are cleared (new tabs reuse tty
  names); click a workspace to rebuild it from its folders, or re-sort restored tabs from Unsorted.
- ⌘T assignment uses the tab that was selected a moment ago (TermRail checks once a second).
  If you switch tabs and press ⌘T within that second, move the new tab with right-click → *Move to*.
- Avoid native full screen for Terminal; use a normal window.

## Files

- `Sources/TermRail/Terminal.swift`: all AppleScript to Terminal (read windows/tabs, focus, frame, new tab/window, tab cwd).
- `Sources/TermRail/Store.swift`: workspaces (tab groups by tty), ⌘T auto-assign, navigation, persistence (`~/Library/Application Support/TermRail/workspaces.json`).
- `Sources/TermRail/SidebarView.swift`: the rail UI (SwiftUI).
- `Sources/TermRail/main.swift`: app, translucent non-activating panel, global hotkeys.
