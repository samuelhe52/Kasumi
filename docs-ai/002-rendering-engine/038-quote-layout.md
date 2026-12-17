# 002.038 — Quotes and lists in nesting order

In `> - text` the bullet belongs inside the quote bar. In `- > text` it belongs outside. The old layout collapsed list and quote depth into one number, the greater of the two, so it could not tell these cases apart. It reserved no marker column for prose in either, and squeezed the bullet into the gap beside the bar. A list nested inside a quote could also add a second bar.

`DocumentTypesetter` now resolves indentation from the parsed containers, outermost first. Each list adds a marker column and each quote adds a bar. Every block type uses the resulting inset, including code, tables and images. A quote draws one bar from its first block to its last, across the gaps between items, and adjacent separate quotes keep separate bars. The default `quote_bar_gap` fell from 17 pt to 10 pt; an explicit profile value still wins.

PDF pagination ignores quote bars when choosing breaks, and page clipping splits the stroke. If a bar counted as indivisible content, a quote taller than a page would be scaled down to fit on one.

**Limit:** indentation has no depth cap, and content width stops shrinking at 12 pt. Deep nesting in a narrow layout can therefore run past the right edge and be clipped. Two-column PDFs reach that point sooner.

The regression cases are `quotedListsKeepTheirOwnColumnsAndOneContinuousBar`, `quotesInsideListsKeepTheOuterMarkerOutsideTheBar` and `paginationSplitsQuotedListsWithoutScalingTheText`.
