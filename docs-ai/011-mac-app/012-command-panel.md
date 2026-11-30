# 011.012 — Command panel

## Context

Many Mac commands live only in the menu bar, for example Copy Path, Copy
Document As, Export, the heading levels and the Option-key alternate Save As….
The maintainer asked for a panel on ⇧⌘P that brings these commands together.
The panel layout follows a command palette the maintainer pointed to in another
app. The styling was refined for Kasumi, and no code was taken from that app.
That app's license (FSL-1.1) does not allow copying its code into Kasumi.

## Change

**View › Command Panel…** (⇧⌘P) opens a borderless child panel near the top of
the key document window. The maintainer decided these choices from an HTML plan:

| Choice | Decision and alternative |
| --- | --- |
| Command source | The menu bar itself. `MacCommandIndex.collect` walks `NSApp.mainMenu`, so a new menu item appears in the panel without more work. A separate command list was not considered, because it would drift from the menus. |
| Host | A child `NSPanel` over the whole window, with its own key focus. A SwiftUI overlay in the reader pane was rejected because it would leave the sidebars uncovered. |
| Contents | Commands only. Listing document headings after a `#` prefix was rejected because the Outline pane already does this. |
| Disabled commands | Shown in the tertiary label colour, after all enabled ones. Return and clicks do nothing on them. Hiding them was the proposed default. The maintainer chose to show them. |
| Recents | The last five commands that ran, stored as `menu path › title` strings under the `mac.command-panel.recents` user default. With an empty query, enabled recents come first in a Recent section. Replaced by a decayed usage store that also ranks search results; see [013](013-command-panel-ranking.md). |

Rules the implementation depends on:

- Reader commands validate only while the document window is key
  (`MacDocumentWindowController.commandSession`). The index therefore calls
  `NSMenu.update()` and takes each item's enabled state before the panel takes key
  focus.
- The index skips the Services menu, the window list in the Window menu, hidden
  items, and the panel's own item. Alternates such as Save As… stay in.
- To run a command, the panel closes, makes the document window key again and
  restores the saved first responder. Then it calls
  `NSMenu.performActionForItem(at:)`, so `performReaderCommand(_:)` receives the
  real menu item, and Cut, Copy and Undo reach the source editor.
- The panel closes on Esc, on ⇧⌘P, and when it resigns key (a click outside or a
  window switch).
- Search uses Kasumi's own subsequence scorer in `MacCommandSearch`. The query
  letters must appear in order. Word starts, adjacent letters and a prefix score
  higher. Any title match ranks above a match in the menu path only. Usage now
  adds a capped boost within each tier; see [013](013-command-panel-ranking.md).
- AppKit inserts its tab commands at the start of the View menu. A
  `menuNeedsUpdate(_:)` delegate moves Command Panel… back to the top.

## Validation

- `make app-mac` passed on 2026-11-30 with no new Swift warnings. Xcode reported
  only its existing App Intents metadata warning. Claude rebuilt it
  independently after each implementation turn.
- The implementing agent tested at runtime on macOS 27.2.1 with a disposable copy of
  `fixtures/Rendering.md`. It checked:
  - fuzzy ranking, keyboard movement and list scrolling;
  - grey Reader-mode commands;
  - Esc, an outside click and a window switch closing the panel;
  - Show Source run with Return, and Copy Path run with a click;
  - Copy using the restored editor selection, and Bold and Undo reaching the editor;
  - the menu item disabled in the Settings and Licenses windows;
  - recents capped at five and kept across a relaunch.
- Not verified at runtime:
  - the final disabled-row colour and the ⇧⌘P toggle (build-only, because the
    screen was locked);
  - hover styling;
  - macOS 26.

## Open questions

- During one test relaunch, Kasumi was unresponsive before the panel opened. A
  process sample showed the main thread blocked in the synchronous `open()` in
  `MacFileEvents.changes(at:)` while saved windows were being restored. The app
  opened normally with restoration disabled. Whether this stall also happens
  without the command panel was not tested.

## Refs

- `apps/macOS/Kasumi/MacCommandIndex.swift` — menu walk, shortcut labels, recents, scorer
- `apps/macOS/Kasumi/MacCommandPanel.swift` — panel window, SwiftUI list, keys, running
- `apps/macOS/Kasumi/MacCommands.swift` — View menu item and `MacViewMenu`
- `apps/macOS/Kasumi/MacDocumentWindowController.swift` — `showCommandPanel(_:)` and its validation
