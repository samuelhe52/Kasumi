# 008.004 — Mac export redesign

| | |
| --- | --- |
| **Status** | Implemented |
| **Date** | 2026-12-17 |
| **Amends** | [Mac export and copy](003-mac-export-and-copy.md) |

## Context

The Mac export sheet had no preview, forgot its settings when closed, and could not print its output. There was also no layout suited to dense reference printing.

The redesign is Mac-only apart from two new library options, `PDFExportOptions.columnCount` and `columnGap`. The default is one column. The iOS form keeps its options and defaults; only format, paper, margin and scale choices remain shared through `ReaderExportOptions.swift`.

## Two-column PDF

The document is laid out once at the column width. `DocumentPaginator` slices it at the column height, and each physical page draws two consecutive slices. Placing two finished pages on one sheet would have shrunk the text instead of setting it at a chosen size.

| Choice | Reason |
| --- | --- |
| Clip between columns at the middle of the gap. | A full-width clip would let hanging punctuation and link areas cross into the other column. Clipping at the column edge would cut the punctuation. |
| Count physical pages in footers and progress. | Slices and pages are no longer the same number. |
| Keep wide content within its column. | Spanning would need mixed-width layout. Wide inline and display equations scale to the available width before line breaking so the gutter clip cannot hide their last terms. |
| Leave the last page's columns unbalanced. | Balancing would need a second pagination rule. |

## Presets and saved settings

Each format has a Reader preset. Its unset theme, typography, spacing and font size follow the reader, except that PDF uses the preset's print size. PNG adds High Resolution, and JPG adds Share, which is 1,080 px wide. The PDF print presets use fixed Serif typography and a light theme, so a dark reader theme does not carry into print:

| PDF preset | Body | Line spacing | Margins | Columns |
| --- | --- | --- | --- | --- |
| Print | 11 pt | 1.5 | 54 pt | 1 |
| Compact | 10 pt | 1.35 | 28 pt | 1 |
| Hyper Compact | 9 pt | 1.25 | 18 pt | 2, with a 14 pt gap |

Hyper Compact also indents paragraphs, tightens heading spacing and code padding, and removes code captions and page numbers. On A4 its columns are about 273 pt wide.

`MacExportLibrary` stores named presets as they are edited. It stores the format and that format's last settings only after a successful file export, so cancelling or only printing leaves the previous settings in place. Export changes never write back to the reader.

All open sheets share one `ExportPreferences` instance. Separate copies would let one window overwrite presets saved in another. The settings form gets a new identity when the preset or format changes, and edits from the old form are ignored; otherwise a focused field could write its old value into the new preset.

If the stored library cannot be decoded as a whole, `MacExportLibrary.load` keeps each named preset and last-used setting that decodes on its own. It first copies the original data to the `export.library.v1.unreadable` defaults key. Only the first unreadable copy is kept, and the app has no interface for restoring it.

## Preview and output

- The sheet shows the preview beside the settings. A change cancels the running render. The next one starts after a 240 ms pause and only once the old one has stopped, because layout cannot be interrupted. Results from superseded requests are dropped.
- **Export…** and **Print…** stay disabled until the preview matches the current document revision, title, reader style and settings. The same check runs again after the save panel closes.
- The PDF preview opens URL links under the same rules as the reader. PDFKit handles jumps within the PDF.
- PDF export stages the previewed bytes and checks cancellation before replacing the destination. The sheet's Print uses the same PDF. Image export lays the document out again with the same style, width and options. It preloads images again first, because the cache may have dropped remote images while the save panel was open.
- The image preview encodes visible strips at no more than the output pixel density. JPG artifacts can therefore differ from the saved file.
- Images beyond the existing 32,768-pixel axis limit or 128 MiB raw bitmap budget fail in the preview, before a destination is chosen. The sheet otherwise shows the pixel size and raw bitmap size.
- The document stays locked against other output until both the export worker and any preview render have stopped.

**File ▸ Print…** is unchanged. It uses the reader style, the document's print paper and one-inch margins, not the export settings.

## Evidence

Page counts were read with PDFKit from a temporary probe, since removed. Each fixture was joined to itself with blank lines, `max(1, floor(25000 / UTF-8 byte count))` times. The one-column variant keeps Hyper Compact's other settings.

| Fixture | Print | Compact | Hyper Compact, one column | Hyper Compact |
| --- | --- | --- | --- | --- |
| `Paragraphs` | 10 | 8 | 5 | 4 |
| `LanguageAndPunctuation` | 20 | 14 | 10 | 6 |
| `Rendering` | 30 | 24 | 18 | 10 |
| `Tables` | 20 | 14 | 10 | 8 |
| `Mathematics` | 19 | 16 | 12 | 7 |
| `SyntaxHighlighting` | 29 | 24 | 15 | 8 |

Two columns used 20–47% fewer pages than one column at the same settings. These repeated fixtures are a small sample, not a general estimate. The first Hyper Compact pages of `Rendering`, `Tables` and `Mathematics` were rendered with `pdftoppm` and inspected; headers wrapped in narrow table columns.

Automated checks:

- `twoColumnPDFPairsSlicesAndPositionsLinks` covers slice order, physical page numbers, external link positions in both columns, and invalid geometry.
- `twoColumnPDFKeepsRightColumnDestinationsAndCodeCaptions` covers internal destinations in the right column and a code block continued across both columns of a page, with its caption repeated and no lines lost.
- `exportPresetsRoundTripAndResolveAgainstReader` covers storage and how presets resolve against a dark reader style.
- `unreadableExportPresetDoesNotEraseOtherPresets` covers recovery of a valid preset beside a damaged one, and the backup surviving the next save.

Runtime checks ran before the preset recovery and image reload fixes, in an isolated app bundle on macOS 27.3 with `Rendering`, `Paragraphs`, `Tables` and `Mathematics` combined into one document:

- Hyper Compact previewed two pages, and navigation reached the second. The print panel listed both pages before it was cancelled. `pdfinfo` reported two A4 pages in the saved PDF.
- `sips` confirmed a 987 × 4262 JPG at the exact width entered, and an 864 × 6773 PNG from a saved preset. The JPG width survived a relaunch; the PNG preset's name and dimensions returned when the sheet was reopened.
- A 10,000 × 78,381 px request showed the size error in the preview and disabled **Export…**. Lowering the width to 864 px enabled it again.
- An active font-size field carried its value into a newly selected preset. After the fix, reselecting Share restored 17 pt and 1,080 px.

## Open issues

- Physical printing was not checked. Printing scales pages to fit the printer's paper, and an 18 pt margin may fall inside a printer's unprintable area.
- Preset edits from several windows, an external reload while the sheet is open, and cancelling an active render were not exercised at runtime.
- No test covers hanging punctuation at the column gap.
- Schema changes still need a migration. Adding a required field to `MacExportConfiguration` would make every stored preset unreadable, and removing an enum case would drop the presets that use it.
- Preset recovery and the second image preload were not checked in the running app. No test covers the second preload.

## Refs

- [PDF layout and drawing](../../Sources/KasumiMarkdown/DocumentExporter.swift) and [pagination tests](../../Tests/KasumiMarkdownTests/ExportTests.swift)
- [Presets and recovery](../../apps/macOS/Kasumi/MacExportConfiguration.swift) and [sheet state](../../apps/macOS/Kasumi/MacExportSheet.swift)
- [Preview rendering](../../apps/macOS/Kasumi/MacExportPreview.swift) and [file export and printing](../../apps/macOS/Kasumi/MacExport.swift)
