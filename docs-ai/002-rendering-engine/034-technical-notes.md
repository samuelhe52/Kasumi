# 002.034 — Math, SVG labels and PDF margins in technical notes

## Context

A graphics note exposed several failures. Of its 79 display formulas, 52 were merged into the surrounding prose because no blank line separated them. Separately, 33 expressions, including every `\boxed` formula, appeared as raw TeX. SVG labels lost their styled spans without warning, so a denominator whose terms differed only by subscript read `z − z`. The PDF clipped punctuation at the edge of the text column.

## Decisions

| Decision | Reason |
| --- | --- |
| `$$…$$` and `\[…\]` form a display when the opener starts a line and the closer ends one. Blank lines are not needed, including in lists and quotes. | The note put most formulas directly beside their prose. CommonMark also uses `\[` for a literal bracket, so `\[x\]` within a sentence stays `[x]`. |
| The Markdown parser sees each display as a one-line heading, which becomes a math block afterward. Superseded by [036](036-display-math.md). | A heading interrupts a paragraph. Inserting blank lines instead could close a list or quote, or change list numbering. |
| One unsupported command or missing math symbol makes the whole formula fall back to its TeX source. | Dropping only the unknown part could change the meaning. The source stays visible, searchable and copyable. |
| `\text` labels and CJK characters use the document's fonts. Symbols use the math font. | A label character missing from the math font would otherwise turn the whole formula into raw TeX. |
| Brackets around tall content are assembled from the math font's extensible parts when no single glyph is large enough. | The largest ready-made bracket can still be too short for a matrix. |
| SVG spans are rewritten before SwiftDraw renders the image. Superseded by [035](035-native-svg-text.md). | SwiftDraw 0.30.0 dropped spans from ordinary text. Rewriting them kept its font, style, transform and clipping rules, and the reader and exports shared the result. |
| PDF pages clip content vertically but leave the side margins open. | Content from adjacent pages must stay hidden, while justified lines deliberately hang punctuation outside the text column. |

Formula coverage now includes `\boxed`, long arrows, more relations and set operators, scoped font declarations such as `{\rm …}`, `\substack`, `\phantom`, and `array` with `l`, `c` and `r` columns. `\(...\)` remains single-line inline math.

## Evidence

With the note unchanged, each of the three bundled math faces renders all 79 displays and 157 inline expressions natively. Inspection of all 30 PDF pages and the continuous image confirmed that six SVGs recovered their span text and three punctuation marks were no longer clipped.

## Resolved issues

- **Inline operators.** `\operatorname*` used to stack limits even inline. It now uses side scripts inline and stacks limits in display style. Resolved in `313b263`.
- **Display boundaries.** Indentation could expose a stray `#` or turn prose into code. Resolved in [036](036-display-math.md). [037](037-display-math-lists.md) covers subtraction lines that look like lists and holds the current pairing rules.
- **SVG positions.** Some positioned spans could overlap, move or lose CSS styles. Resolved in [035](035-native-svg-text.md).

[Renderer gaps](renderer-gaps.md) lists the exact limits.

