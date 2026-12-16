# 002.038 — Lists inside block quotes

`> - text` puts the bullet inside the bar. `- > text` puts it outside. The old layout took the greater of list depth and quote depth, so both cases reserved only the quote gap for the bullet. A nested list could even add a second bar.

`DocumentTypesetter` now follows the parsed containers in source order. Each list reserves its own marker column. Each quote owns one bar from its first block to its last, including the spaces between items. Separate quotes at the same depth keep separate bars. The default `quote_bar_gap` is 10 pt instead of 17 pt; an explicit profile value still wins.

PDF pagination must ignore the bar when deciding what fits on a page. Otherwise one continuous stroke would force the entire quote onto one page at a reduced scale. Page clipping splits the stroke instead.
