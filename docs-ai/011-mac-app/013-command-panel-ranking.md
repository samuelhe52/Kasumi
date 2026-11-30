# 011.013 — Command panel ranking and styling

## Context

After [012](012-command-panel.md), the maintainer gave three points of
feedback with screenshots of the panel and of the reference launcher:

- The panel looked too grey and had padding problems. With an always-visible
  scroller, the row highlight was inset about 11 pt on the left and about 40 pt on
  the right.
- The selected row should be grey, not the accent blue.
- A search should place commands the person uses first, ranked by match
  relevance, frequency and recency together.

Claude chose the ranking design and the styling direction. Codex
(gpt-6.2-sol, high effort) implemented them. The maintainer checked the
result by eye on 2026-11-30 and approved it.

## Change

**Styling** (`MacCommandPanel.swift`)

- The card uses `windowBackgroundColor` with a separator-colour border instead of
  `.regularMaterial`. Command titles use the primary label colour, and the menu
  path uses the secondary colour.
- The selected row has a neutral fill (`primary` at 16% opacity), and its text
  keeps the normal colours. Hover uses a 6% fill.
- The scroll indicator is hidden, so rows are inset 8 pt on both sides whatever
  the "Show scroll bars" setting is. The search icon, section headers, row text and
  footer hints share one 16 pt content edge. The sizes are kept in
  `CommandPanelLayout`, which also computes the window height.
- Section headers use sentence case: "Recent" and "Commands".

**Ranking** (`MacCommandIndex.swift`)

- `MacCommandUsage` replaces `MacCommandRecents`. For each command id, it stores
  a decayed use score and the date of last use. The data lives in the
  `mac.command-panel.usage` user default. The first write removes the old
  `mac.command-panel.recents` key. No migration was done, because the panel had
  not shipped.
- Decay is exponential with a 7-day half-life:
  `frecency = score · 2^(−elapsed / halfLife)`. Running a command sets
  `score = frecency(now) + 1`. The store keeps 200 entries and drops the ones with
  the lowest current frecency first.
- With an empty query, the Recent section shows the five enabled commands used
  most recently, ordered by date of last use.
- With a query, two tiers stay in place: enabled before disabled, and a title
  match before a match in the menu path only. Within a tier, commands are sorted
  by `matchScore + min(12, 5 · log2(1 + frecency))`, and menu order breaks ties.
  One fresh use adds 5 points. That is less than the bonus for a word start (8)
  or adjacent letters (10). Three fresh uses add 10 points. The cap of 12 stays
  below the prefix bonus (14), so a command used often still does not beat a clean
  prefix match.

Design alternatives Claude considered and did not choose:

- Always pinning matching recent commands first. This was rejected because one
  use would then outrank a much better match.
- Per-query learning, which links a typed string to the command chosen for it.
  It was left out to keep the store small. It could be added later on top of the
  usage store.
- Firefox-style visit-time buckets. Exponential decay needs only two numbers per
  command.

## Validation

- `make app-mac` passed on 2026-11-30 with no new Swift warnings, in Codex's run
  and in Claude's separate rebuild.
- Codex ran these checks at runtime on macOS 27.2.1, with a disposable copy of
  `fixtures/Rendering.md`:
  - light and dark screenshots with one row selected and another hovered;
  - row insets of 8 pt on both sides with the scroll-bar setting on Always and on
    When Scrolling;
  - usage kept across a relaunch;
  - five Recent entries;
  - keyboard scrolling;
  - window resizing for one match and for no matches.
- Ranking examples from Codex's runtime run, before and after running Zoom Out once:

  | Query | Before | After |
  | --- | --- | --- |
  | `zo` | Zoom In, Zoom Out, Window › Zoom | Zoom Out, Zoom In, Window › Zoom |
  | `ou` | Outline, Open Source Licenses, Zoom Out | Outline, Zoom Out, Open Source Licenses |
  | `zoom` | Window › Zoom, Zoom In, Zoom Out | Window › Zoom, Zoom Out, Zoom In |

- Not verified at runtime:
  - hover after typing a query (synthetic pointer input did not trigger it reliably);
  - macOS 26.

## Refs

- `apps/macOS/Kasumi/MacCommandIndex.swift` — `MacCommandUsage`, `MacCommandSearch` constants and boost
- `apps/macOS/Kasumi/MacCommandPanel.swift` — `CommandPanelLayout`, row colours, recents section
