# 008.004 — Mac export redesign

| | |
| --- | --- |
| **Status** | Implemented |
| **Date** | 2026-12-17 |
| **Amends** | [Mac export and copy](003-mac-export-and-copy.md) |

## Context

The Mac export sheet had no preview, forgot its settings when closed, and could not print its output. There was also no layout suited to dense reference printing.

The sheet itself is Mac-only. [005](005-ios-export-settings.md) later gave iOS the same built-in presets and renderer settings. Two library changes reach further: `PDFExportOptions` gains `columnCount` (default 1) and `columnGap`, and formulas too wide for their space now shrink in every reader and export.

## Two-column PDF

The document is laid out once at the column width and paginated at the column height. Each physical page then draws two consecutive slices. Placing two finished pages on one sheet would have shrunk the text instead of setting it at a chosen size.

| Choice | Reason |
| --- | --- |
| Clip between columns at the middle of the gap. | A full-width clip would let hanging punctuation and link areas cross into the other column. Clipping at the column edge would cut the punctuation. |
| Count physical pages in footers and progress. | Slices and pages are no longer the same number. |
| Keep wide content within its column. | Spanning would need mixed-width layout. |
| Shrink a formula that is wider than its column or table cell. | A formula cannot break across lines, so the gutter clip would hide its last terms. Scaling happens before line breaking, so line layout uses the reduced size. |
| Leave the last page's columns unbalanced. | Balancing would need a second pagination rule. |

These rules do not guarantee that everything fits. Formula scaling has no minimum, so a very long equation can become too small to read. Content that extends past half the gap is cut, which can affect hanging punctuation when the gap is very narrow; the sheet allows a gap of 0. [Deep nesting](../002-rendering-engine/038-quote-layout.md) can also push content past the column.

## Presets and saved settings

Each format has a Reader preset that follows the reader's theme, typography, spacing and font size, except that PDF uses the typography's print size. PNG adds High Resolution, and JPG adds Share, which is 1,080 px wide. The PDF print presets use fixed Serif typography and a light theme, so a dark reader theme does not carry into print:

| PDF preset | Body | Line spacing | Margins | Columns |
| --- | --- | --- | --- | --- |
| Print | 11 pt | 1.5 | 54 pt | 1 |
| Compact | 10 pt | 1.35 | 28 pt | 1 |
| Hyper Compact | 9 pt | 1.25 | 18 pt | 2, with a 14 pt gap |

Hyper Compact also indents paragraphs, tightens heading spacing and code padding, and removes code captions and page numbers. On A4 its columns are about 273 pt wide.

Saving, updating, renaming or deleting a named preset takes effect immediately. The sheet remembers the selected format and its settings only after a successful file export. Cancelling or printing leaves the last export settings intact. Export changes never write back to the reader.

Two choices prevent silent preset damage:

- All open sheets share one `ExportPreferences` instance. Separate copies would let one window overwrite presets saved in another.
- The settings form gets a new identity when the preset or format changes, and edits from the old form are ignored. Otherwise a focused field could write its old value into the new preset.

If the stored library cannot be decoded as a whole, `ExportLibrary.load` keeps each named preset and last-used setting that decodes on its own. It first copies the original data to the `export.library.v1.unreadable` defaults key. Only the first unreadable copy is kept, and the app has no interface for restoring it.

## Preview and output

**Preview.** Layout cannot be interrupted, so a settings change cancels the running render, and the next one waits for it to stop. **Export…** and **Print…** stay disabled until the preview matches the current document revision, title, reader style and settings. Export checks this again after the save panel closes. URL links in the PDF preview follow the reader's link rules: web and mail links open externally, supported local files open in Kasumi, and other URLs are refused.

**PDF.** Export saves the previewed bytes, and the sheet's Print uses the same PDF. Export checks for cancellation after writing a temporary file and before replacing the destination.

**Images.** PNG and JPG are laid out again at export with the same document and settings. Remote images are preloaded again first, because the cache may have dropped them while the save panel was open. If a linked image changes in that time, the saved output can differ from the preview in content or height. The preview encodes visible strips at no more than the output pixel density, so JPG artifacts can also differ.

**Image limits.** An image beyond the existing 32,768-pixel axis limit or 128 MiB raw bitmap budget normally fails in the preview, before a destination is chosen. The limits apply again at export, so a changed linked image can still cause a late failure.

**Output lock.** The document accepts no other output until both the export worker and any preview render have stopped.

**File ▸ Print…** remains separate. It uses the reader style, the document's print paper and one-inch margins, not the export settings.

## Evidence

These page counts were read with PDFKit from a temporary probe, since removed. They predate formula scaling and were not measured again, so counts for fixtures with wide formulas may have changed. Each fixture was joined to itself with blank lines, `max(1, floor(25000 / UTF-8 byte count))` times. The one-column variant keeps Hyper Compact's other settings.

| Fixture | Print | Compact | Hyper Compact, one column | Hyper Compact |
| --- | --- | --- | --- | --- |
| `Paragraphs` | 10 | 8 | 5 | 4 |
| `LanguageAndPunctuation` | 20 | 14 | 10 | 6 |
| `Rendering` | 30 | 24 | 18 | 10 |
| `Tables` | 20 | 14 | 10 | 8 |
| `Mathematics` | 19 | 16 | 12 | 7 |
| `SyntaxHighlighting` | 29 | 24 | 15 | 8 |

On these six samples, switching Hyper Compact from one column to two reduced page counts by 20% to 47%. The repeated fixtures do not establish a typical saving for other documents.

Regression tests:

- `twoColumnPDFPairsSlicesAndPositionsLinks` and `twoColumnPDFKeepsRightColumnDestinationsAndCodeCaptions` cover slice order, page numbers, links in both columns, and code continued across columns.
- `twoColumnPDFFitsTheLastTermOfWideMath` rasterizes the page, because PDF text extraction also reports clipped glyphs. `wideInlineMathStaysInsideIndentedParagraphsAndTableCells` covers the other places a formula can overflow.
- `cancellingPreviewPDFSavePreservesDestination` requests cancellation as the write starts and checks that the original file survives and the temporary file is removed.
- `unreadableExportPresetDoesNotEraseOtherPresets` covers recovery beside a damaged preset, and the backup surviving the next save.

In the Mac app, Hyper Compact's preview and saved PDF had the same page count. PNG and JPG exports matched the previewed dimensions. The sheet restored saved settings after relaunch and allowed export again after an oversized image request was reduced. A later two-column preview showed the last term of a wide display equation, and an internal link jumped from page 1 to page 2.

## Open issues

- The print panel showed the expected pages, but physical printing was not checked. An 18 pt margin may fall inside a printer's unprintable area.
- Runtime checks did not cover preset recovery, simultaneous preset edits in several windows, external reloads, the second image preload or cancellation during rendering or saving.
- No automated test covers the second preload, URL handling in the preview or hanging punctuation at the column gap.
- Schema changes need a migration. Adding a required field to `ExportConfiguration` would make every stored preset unreadable, on the Mac and in iOS drafts,, and removing an enum case would drop the presets that use it.

## Refs

- [PDF layout and drawing](../../Sources/KasumiMarkdown/DocumentExporter.swift), [formula scaling](../../Sources/KasumiMarkdown/MathAttachment.swift) and [export tests](../../Tests/KasumiMarkdownTests/ExportTests.swift)
- [Presets and recovery](../../apps/Common/ExportConfiguration.swift) and [sheet state](../../apps/macOS/Kasumi/MacExportSheet.swift)
- [Preview rendering](../../apps/macOS/Kasumi/MacExportPreview.swift) and [file export and printing](../../apps/macOS/Kasumi/MacExport.swift)
