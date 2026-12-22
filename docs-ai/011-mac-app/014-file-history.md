# 011.014 — File history

## Context

The navigator's Recent tab showed the newest eight entries of AppKit's Open Recent list, which has no open dates, search or per-entry removal. The maintainer asked for a history like a browser's, owned by the app and reachable from the sidebar and the menu bar.

## Decision

`MacHistory` records each successful open and each first save or Save As. Switching tabs and restoring windows at launch add nothing. The History tab groups entries by day; the History menu shows today's files and a submenu for each of the six previous days with entries.

| Choice | Reason |
| --- | --- |
| History replaces the Recent tab. | Maintainer choice over a third tab, which would crowd a sidebar that can be 165 pt wide. |
| A file appears once per day. | Maintainer choice. Once in total would erase what was read on earlier days; every open would fill the list with repeats. |
| Clear History also clears Open Recent. | Maintainer choice. Otherwise file names would remain in the menus after clearing. |
| Open Recent stays, and history starts empty. | AppKit owns that list, and it has no dates to import. |
| Visits refer to files by ID in one property list under Application Support. | A rename then changes one record and reaches every day. Visits are kept for a year, up to 5,000. |
| No Back or Forward. | Each file has its own tab, so a tab has no earlier pages. |
| Reopen Last Closed File covers only the current launch. | Window restoration already covers files open at quit. |
| The command panel skips history files. | It is built from every menu, so file names would mix with commands and enter its usage ranking. |

**Following moved files.** An open file reports its own move. For a closed file, the stored path is tried first, then a bookmark. A bookmark follows a move or rename, but it stops resolving once a safe save has replaced the file on disk: a standalone check on macOS 27.3 failed for every order of replacing and moving. Kasumi therefore refreshes the bookmark when it opens, saves or closes a file. Files in the Trash count as missing.

**Keyboard focus.** The search field is the first text field in the window, so AppKit gave it the keyboard whenever a document opened. `initialFirstResponder` fixed only the first window, not ones shown as tabs. `readerDidLayOut()` now focuses the reader's page on its first layout, which also makes scroll keys work as soon as a file opens.

## Evidence

- `MacHistoryRecordTests` covers daily deduplication, search, moves onto a file already in history, removal, and the age and count limits.
- Checked in a copy of the app with its own bundle identifier and home folder: reopening a closed tab, renaming an open file, moving a closed one, the missing-file alert, first save, clearing, and a relaunch that restored a window without changing history.
- AppKit's Show Tab Bar item has no key equivalent, so ⇧⌘T is free.

## Open issues

- If another app replaces a file while it is closed in Kasumi and the file is then moved, its entry can't be followed. Opening it offers to remove the entry.

## Refs

- `apps/macOS/Kasumi/MacHistory.swift`, `MacHistoryRecord.swift`, `MacHistoryMenu.swift`, `MacHistoryList.swift`
