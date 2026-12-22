# 008.006 — Compact layout for Chinese notes

| | |
| --- | --- |
| **Status** | Implemented |
| **Date** | 2026-12-22 |
| **Amends** | [Mac export redesign](004-mac-export-redesign.md), [adaptive tables](../002-rendering-engine/005-table-layout.md) |

## Context

A long set of Chinese course notes exported with Hyper Compact had loose lists, text stacked one character per line, and overlapping table headers. Most causes were in the shared renderer, so the fixes also affect the reader and the other presets.

## Decisions

| Choice | Reason |
| --- | --- |
| Give tight lists no extra space between items in either paragraph style. | A list with no blank lines between its items is tight, as in CommonMark: its items are lines, not paragraphs. The parser had dropped the distinction, so every list took the paragraph gap. Within an item, a nested list keeps a gap only if a blank line precedes it. |
| Space loose list items like paragraphs. | Their items do contain paragraphs. They get the paragraph gap in the spaced style and none in the indented style, where the marker already separates them. |
| Keep the paragraph gap above and below a list in both styles. | Without it, a lead-in such as `中断处理过程：` runs into the lists around it: its first-line indent lines up with the item text. |
| Give an image alone on its source line its own block, even without a blank line above it. | Joined to the text by a space, a large image sat beside its lead-in whenever the window was wide enough. Consecutive images stay inline so that badges share a row. |
| Draw list and footnote markers before any kind of block, from the containers that the block opens. | Only text, quotes and formulas drew markers, so an item that opened with an image, code block, table, heading or nested list lost its number or checkbox. Markers share the first text baseline; beside images and diagrams they stay at the top. |
| Count at most 0.15 em of descent for Han text when advancing lines. | Songti, Kaiti and PingFang declare 1.4 em of height, so any line spacing below 1.4 had no effect on Chinese. Line boxes can now overlap, so pagination trims each line at the next one. Without the trim, a whole list would count as indivisible and shrink to fit a page. |
| Retry line breaking without the stretch limit when a paragraph with a formula or image overflows or stacks. | The limit rejects a short line before a wide formula, but a single character has no glue and escapes it. The retry is limited to formulas and images because the frozen paragraph references include plain Han text that stacks in very narrow columns. |
| In exports, tighten table columns, then shrink the text, down to 60%, before breaking words. | File exports cannot scroll. Proportional compression made columns narrower than their words. |
| Repeat table headers after a break, and keep a lead-in with the block it introduces. | A lead-in ends with a colon, or is one line before a table, image, diagram or code block. It moves only if both fit on one page at full size. |
| Reject a closing `$` between an opening bracket or comma and a letter. | `$31（$ra）` and `$t1,20($s2)` are register names. Rejecting every letter after `$` would break `$n$th`. |

Table cells and list numbers also share a baseline with the text beside them. Rule spacing now scales with the text size. Rows in `aligned` and similar environments gain TeX's 0.3 em gap. An image without alt text no longer disappears after other text; shaping had mistaken it for inline code padding.

## Evidence

The notes went from 10 pages to 8 with the same preset, measured before the gap around lists was restored. The 10-column table kept every word whole. `CompactExportTests` and `dollarPrefixedNamesAreNotMath` cover the regressions. No frozen reference changed.

## Open issues

- A table that still does not fit at 60% breaks words as before.
- Justified lines with few Latin gaps can still look loose in a narrow column, because Latin spaces stretch much more than Han gaps.
- An image that does not fit in the rest of a column leaves blank space; images do not float.
- The iOS and Mac readers were not checked interactively.
