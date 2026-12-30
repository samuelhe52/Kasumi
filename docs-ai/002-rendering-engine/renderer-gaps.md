# Renderer gaps

Living list of known `KasumiMarkdown` limitations. Remove an item in the commit
that fixes it; add one when a limitation is found and not fixed.

- Text: right-to-left paragraphs fall back to Core Text (no bidi painting in
  the paragraph engine); `unicode-linebreak` differs from 59 of 7,654 Unicode 15
  test vectors. Automatic hyphenation uses a bounded stopword heuristic; weak,
  unsupported and ambiguous/mixed-language samples fall back to US English.
  Choose an explicit language for reliable dictionary selection.
- Fonts: the CJK faces the presets use aren't installed on iOS until a client
  downloads them; without them, Songti falls back to Noto Serif SC/TC when
  registered, then PingFang. The open substitutes have no tuned face table, so
  their heavy, Fangsong and Xihei faces stay generic. See
  [005](../005-cjk-font-availability/000-plan.md). For partially installed
  Heiti families, see [exact face matching](../005-cjk-font-availability/005-exact-heiti-faces.md).
- Punctuation: opt-in spacing/folding uses local Han context and skips paragraphs
  containing kana/Hangul; Han-only Japanese is ambiguous under this script
  heuristic. Code, math, links, numeric separators and footnote markers stay literal.
- Themes: custom theme files are library/CLI-only; the reader selects built-ins.
  On iOS, the Classic theme's system colors resolve to
  UIKit's semantic colors, so it differs slightly from macOS.
- Code highlighting: explicit supported fence languages only; unlabeled/unknown
  blocks remain plain. Blocks above 256 KiB UTF-8, lines above 16 KiB excluding LF,
  language info above 128 bytes, and parse failures fall back to plain. The
  pure-Rust grammar bundle excludes some Oniguruma-only variants. The bridge
  visits each code block's native spans after one tokenization pass. First use
  still loads the syntax set and initializes grammar state and regexes. See
  [002.006](006-syntax-highlighting.md) and [002.025](025-one-pass-syntax-spans.md).
- Math: an unsupported command or a symbol missing from the math font makes the
  whole formula appear as TeX source. `array` columns accept only `l`, `c` and
  `r`, not rules or paragraph columns. Row spacing such as `\\[4pt]` prints the
  bracketed length, and `\big`-style sizes are ignored. `\(...\)` cannot span lines.
  A formula wider than its available space shrinks to fit with no minimum size,
  so a long one can become hard to read.
- Nesting: quote and list indentation has no depth cap. Deep nesting in a narrow
  layout can push content past the right edge, where it is clipped. See
  [quotes and lists](038-quote-layout.md).
- Display math: `$$` and `\[` must open a line, and their closers must end one.
  Otherwise `$$x$$` is inline math and `\[x\]` is bracketed text. An unmatched
  `$$` can still pair with a later `$$` across blank lines or swallow a list item
  that follows it. A final subtraction line such as `- y$$` can become a bullet
  containing `y$$`. See [list limits](037-display-math-lists.md#remaining-limits).
  Inside a quote, a multiline reference definition can
  [remove a formula](036-display-math.md#open-issues) from the output.
- Diagrams: rich HTML labels and sequence actor link menus are unsupported.
  Rendered labels support selection and Find. Flowchart and class nodes
  support URL links. See [diagram interactions](027-diagram-interactions.md).
  [Gantt](039-mermaid-gantt.md) uses a static UTC schedule. Compact rows,
  vertical markers, live today markers and custom CSS are unsupported.
- Tables: document-based exports fit every column to the page. They shrink the text
  to as little as 60% before breaking words; see [compact layout](../008-reader-export/006-compact-layout.md). Compact tables are centered; overflowing reader
  tables start at the left edge of the reading measure. Snapshot image exports
  of a scrollable `RenderedDocument` capture its initial table viewport. Reader scrolling is
  presentation state, separate from the immutable snapshot. See
  [adaptive tables](005-table-layout.md) for behavior and validation limits.
- HTML: tables fall back to lines of text. CSS and theme-specific picture
  sources are unsupported. Details stay expanded in the reader and exports.
- SVG: SwiftDraw renders a subset of SVG. The loader limits
  source data to 20 MiB and the intrinsic 3× canvas to 8,192 pixels per axis
  and 40 million pixels total. PDF embeds the intrinsic raster. See
  [reader SVG sizing](030-reader-svg-raster-size.md).
- Reader images: layout inspects source dimensions throughout the document.
  The iOS reader decodes visible images asynchronously, including cells in
  horizontally scrollable tables, and paints placeholders while pixels load.
  Display rasters target the fitted size with a roughly 4-million-pixel ceiling
  per raster and a 64 MiB decoded cache per reflow session. Remote preload still
  downloads the document's remote images to obtain dimensions. Those dimensions
  can trigger a layout refresh. See [viewport image decoding](031-viewport-image-decoding.md).
- Export: pagination details and footnote edge cases. Two-line widow and
  orphan control covers top-level prose only; list items, quotes and
  footnotes can still split one line from the rest. See
  [page breaks](033-headings-code-tabs-and-page-breaks.md).
  Two-column PDFs do not span wide content across columns or balance the last
  page. Content past the middle of the gap is clipped, which can cut hanging
  punctuation when the gap is very narrow. See
  [two-column PDF](../008-reader-export/004-mac-export-redesign.md#two-column-pdf).
  PDFs preserve resolvable links and internal destinations.
  See [PDF links](026-pdf-links.md).
  Long PNG/JPG require a complete bitmap, bounded by a configurable 128 MiB raw
  pixel default and 32,768 pixels per axis. This does not cap total process memory.
  Layout and ImageIO finalization are synchronous cancellation boundaries. See
  [008](../008-reader-export/001-action.md).
- Fonts: missing visible graphemes use a hollow square after normal font
  fallback. Reader semantic text retains the original grapheme.
  See [missing glyphs](028-missing-glyphs.md).
- Drawing: tile drawing is serialized by a lock in `RenderedDocument`, because
  Core Text line objects are shared between tiles and Apple limits each to one
  thread at a time.
- Reflow: default/full snapshots typeset the complete document. The opt-in
  viewport mode measures nearby text paragraphs with overscan, leaving indexed
  height estimates for offscreen paragraphs. Scroll/navigation requests refine
  immutable snapshots while preserving a semantic anchor. Text metadata still
  scales with document length, and one huge paragraph still breaks in full.
  Eligible offscreen text, table cells and formulas use lightweight semantic
  placeholders. Nearby tables refine together. Known image dimensions and
  diagram fallbacks retain exact geometry. A large visible table, giant attachment paragraph
  or diagram can still dominate construction. Placement and semantic-map assembly
  still visit the whole document on viewport requests; there is no persistent
  indexed block-placement tree yet. One screen of overscan buffers scrolling, and
  compatible results may publish after anchor movement only when the latest
  visible region is measured. Optional `prepareForScrolling(width:)` completes
  bounded text/table/math documents during idle time and retains one complete
  snapshot at the current width. Both reader hosts wait 200 ms after activity,
  cancel between batches and resume retained progress. The envelope is at most
  1,000 parsed blocks, 250,000 UTF-16 units, 4,000 units per block/cell and 64
  cells per table in text-only documents. The Mac harness and opt-in iOS
  launches also prepare documents with up to 256 image occurrences from known
  local or embedded sources, 128 cells per table, and 512 cells across tables.
  Remote images and diagrams keep viewport refinement. Idle preparation trades memory
  and CPU work for complete coverage after readiness. Cold jumps, width changes,
  interrupted warmup and documents outside the envelope can still outrun
  viewport refinement; this does not establish UIKit tile presentation behavior.
  Resize requests are coalesced by the reader. `DocumentReflowSession` retains
  attributed text, measured input and semantic metadata between widths. Normal
  sessions also retain paragraph items; optional idle preparation releases these
  items after exact geometry becomes reusable, rebuilding them after a width
  change when needed. Idle batches skip unused attributed-text assembly. Active
  break candidates accumulate totals rather than rescanning each line. Plain paragraphs
  skip decoration processing after preparation finds no candidates. Image/math
  paragraphs bypass preparation reuse to preserve width-dependent attachments
  and independent Core Text ownership. Session-prepared paragraphs materialize
  fragment CTLines on access under the snapshot lock, keeping only the last
  fallback fragment per line. Line-local immutable paint references survive
  shared-cache eviction, preserving fast revisits. Single-glyph paints and
  endpoint-only carets use compact storage; paragraph factories share equal
  resolved colors in bounded snapshot-local palettes. Deferred fragment wrappers
  are projected from a shared immutable, tightly sized geometry array. Underline
  construction touches genuinely decorated lines while other lines stay lazy.
  Session-prepared measured paragraphs also reuse
  immutable source-range font/color/glyph/position and bounded natural caret
  values through a synchronized cache. Prepared paragraphs share a session-wide
  cache with an 8 MB cost hint and 8,192 entry hint, using separate paragraph
  namespaces; these hints exclude line-local paint and are not absolute process
  bounds. The abandoned shared-cache-only prototype caused substantial return
  latency regressions. [Compact preparation](024-compact-idle-preparation.md) now
  restores return latency in the measured workloads, but first-traversal p99 is
  still 0.6–2.2 ms higher. The standalone 200k engine peaks near 140 MB footprint;
  the whole native Mac fast-check process peaks near 229 MB. iPhone memory and
  frame presentation remain unmeasured. Width-dependent plain/decorated paragraph
  geometry and eligible table widths are also retained; hyphenated and legacy
  paragraphs keep their measurement path. CTLine/CTRun/CTTypesetter ownership
  remains snapshot-local. Cold misses
  and unsupported paint still need extraction/fallback. Warm paint-value hits skip
  snapshot-local fragment CTLines; ordinary interaction also reuses bounded natural
  caret geometry. Long fragments and non-grapheme UTF-16 positions retain their
  existing materialization fallback. Unprepared attachment paragraphs remain eager. Exact line breaking and
  logical CTLines build only for measured paragraphs in viewport mode. First-use
  painting incurs materialization on misses, long fragments or unsupported paint.
  Selection lookup seeks into overlapping semantic
  spans and source intervals rather than scanning the document per match. Reader
  Find reuses semantic matching across unchanged text and builds highlight paths
  around an overscanned viewport. A conservative envelope can include extra table
  candidates, and a giant match still requests broad selection geometry. Direct `ranges(matching:)` calls
  perform full text search. Old snapshot disposal can also add UI-thread cost. See
  [reflow preparation](013-reflow-preparation.md), [metadata reuse](014-reflow-metadata.md),
  [lazy fragments](015-lazy-fragments.md), [viewport layout](016-viewport-layout.md),
  [glyph paint reuse](017-glyph-paint-reuse.md), [paint-only reuse](020-paint-without-caret-materialization.md),
  [incremental reflow](022-incremental-reflow.md), [idle preparation](023-fast-scroll-coverage.md), [compact preparation](024-compact-idle-preparation.md),
  [live reflow](../004-ios-reader/006-live-reflow.md),
  [mixed coverage](018-mixed-viewport-coverage.md), [selection lookup](019-selection-range-indexing.md),
  [retained Find matches](../007-reader-interactions/003-retained-find-matches.md),
  [viewport highlights](../007-reader-interactions/004-viewport-find-highlights.md),
  and [reader anchor lifecycle](../004-ios-reader/007-reflow-anchor-lifecycle.md).
- Live preview still parses the complete document and creates fresh preparation
  after source edits. Visible paragraph layout follows the viewport reflow path
  above. The app coalesces source edits and skips layout while the preview is
  hidden. Source and preview scroll independently. See [009](../009-source-editor/000-plan.md) and
  [editor continuity](../009-source-editor/002-editor-experience.md).

Performance measurements use the [reader benchmark suite](../../benchmarks/reader/README.md). They do not cover physical-device frame delivery or UIKit memory.
