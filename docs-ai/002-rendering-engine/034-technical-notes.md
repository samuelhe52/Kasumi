# 002.034 — Math, SVG labels and PDF margins in technical notes

## Context

A graphics note exposed several failures. Of its 79 display formulas, 52 were merged into the surrounding prose because no blank line separated them. Separately, 33 expressions, including every `\boxed` formula, appeared as raw TeX. SVG labels lost their styled spans without warning, so a denominator whose terms differed only by subscript read `z − z`. The PDF clipped punctuation at the edge of the text column.

## Decisions

| Decision | Reason |
| --- | --- |
| `$$…$$` and `\[…\]` form a display when the opener starts a line and the closer ends one. Blank lines are not needed, including in lists and quotes. | The note put most formulas directly beside their prose. CommonMark also uses `\[` for a literal bracket, so `\[x\]` within a sentence stays `[x]`. |
| The Markdown parser sees each display as a one-line heading, which becomes a math block afterward. | A heading interrupts a paragraph. Inserting blank lines instead could close a list or quote, or change list numbering. |
| One unsupported command or missing math symbol makes the whole formula fall back to its TeX source. | Dropping only the unknown part could change the meaning. The source stays visible, searchable and copyable. |
| `\text` labels and CJK characters use the document's fonts. Symbols use the math font. | A label character missing from the math font would otherwise turn the whole formula into raw TeX. |
| Brackets around tall content are assembled from the math font's extensible parts when no single glyph is large enough. | The largest ready-made bracket can still be too short for a matrix. |
| SVG spans are rewritten before SwiftDraw renders the image. Author colors are unchanged. | SwiftDraw's ordinary text path drops spans. Rewriting them keeps its font, style, transform and clipping rules, and the reader and exports share the result. |
| PDF pages clip content vertically but leave the side margins open. | Content from adjacent pages must stay hidden, while justified lines deliberately hang punctuation outside the text column. |

Formula coverage now includes `\boxed`, long arrows, more relations and set operators, scoped font declarations such as `{\rm …}`, `\substack`, `\phantom`, and `array` with `l`, `c` and `r` columns. `\(...\)` remains single-line inline math.

## Evidence

With the note unchanged, each of the three bundled math faces renders all 79 displays and 157 inline expressions natively. Inspection of all 30 PDF pages and the continuous image confirmed that six SVGs recovered their span text and three punctuation marks were no longer clipped.

## Open decisions

This note does not cover every valid Markdown or SVG construct. These cases remain unresolved:

- **Display boundaries.** Deeply indented text next to a display can become code or show a stray `#`. Delimiters can also pair across list and quote boundaries. Close every display inside the item or quote where it starts, and avoid extra indentation around it.
- **SVG positions.** Some positioned spans can overlap, move or lose CSS styles. Giving each repositioned span a single numeric `x` and `y` avoids the overlap and movement, but not the CSS loss.
- **Inline operators.** `\operatorname*` places limits above and below even in inline math.

[Renderer gaps](renderer-gaps.md) lists the exact limits.

