# 002.036 — Display math inside Markdown paragraphs

Kasumi extracts display math from paragraphs so that a formula can interrupt prose without changing the surrounding list or quote. See [037](037-display-math-lists.md) for how delimiters pair around lists.

## Why the heading failed

[034](034-technical-notes.md) replaced each display with a temporary ATX heading, which interrupts prose without adding blank lines. A heading follows different indentation rules from the paragraph around it.

```markdown
- before
      $$x$$
```

The indented line can continue the paragraph but cannot start a heading, so the reader showed the inserted `#`. Ending the paragraph also changed the text after a display. Indented prose could become code and numbered prose could start a list.

## Decision

Keep the paragraph whole while Markdown parses it, then split it.

1. `MarkdownExtensions` replaces each display with a one-line text marker. Swift Markdown therefore keeps the paragraph in its list item or quote, including lazy continuation lines. A space inside the marker stops a preceding `[name]:` from taking it as a URL.
2. `DocumentParser` splits the paragraph at each marker and removes the adjacent line breaks. It classifies every remaining segment on its own, so an image alone still becomes an image block.
3. Each formula keeps its original line range. The gaps between formulas give the prose ranges, including in footnote definitions.

### Choosing delimiters

A parse of the original source shows which item or quote holds each delimiter. A closer outside the opener's item or quote is rejected because it could absorb unrelated prose.

Requiring both delimiters in one paragraph would be simpler, but it rejects valid TeX. A formula line such as `- b`, `> b` or a lone `=` ends the paragraph in that parse. For the same reason, a formula in a lazy continuation may run past the apparent end of its item if every line is nonblank and keeps the opener's indentation.

### Where a blank line is still needed

Breaking around every display caused regressions. In `5*3`, `$$x$$`, `2. 2*4` on successive lines, a break turns the numbered prose into a list. A break before indented HTML let it consume later formulas. Kasumi adds a blank line only in these cases.

| Case | Why |
| --- | --- |
| A display follows table rows, or a table follows a display | GFM accepts lines without pipes as rows. A table also takes over the source range of the paragraph before it. The check runs again after TeX is masked because masking can hide pipes and create a table. |
| A reference definition directly follows a display | The definition would become paragraph text. The check reads the source because emphasis can split the label across several nodes. |
| A Setext underline directly follows a display | A line such as `---` should become a rule. If title text comes between the display and the underline, the heading stays intact, since a break could turn an indented title into code. |
| A link title or multiline reference definition hides the marker | The formula would disappear. `DisplayBoundaries` finds markers that did not survive as text. The new line gets the prefix of its enclosing item or quote, so it neither leaves the container nor becomes code. |

### Markup that crosses a display

Masking can create emphasis that the source did not have. In `5*3`, `$$x*y$$`, `2*4` on successive lines, hiding the middle asterisk pairs the other two. Links and images can also wrap a display, and an image would absorb it into its alt text.

`separatingInlineSpans` restores the literal delimiters of spans that cross a display. It reuses all other inline nodes, which preserves multiline formatting and reference links defined elsewhere in the document.

## Regression tests

These `DocumentTests.swift` tests cover the less obvious cases.

| Test | Protects |
| --- | --- |
| `displayMathKeepsIndentedParagraphContinuations` | The failure that ruled out headings |
| `displayMathDoesNotReinterpretContinuationSyntax` | Numbered, quoted and HTML-like prose after a display |
| `displayMathRejectsCrossContainerClosers` | Closers outside the opener's item or quote |
| `displayMathProtectsMarkdownLookingTeX` | TeX lines that look like lists, quotes or underlines |
| `displayMathKeepsLazyOrderedListContinuations` | Formulas indented less than the item's content |
| `displayMathKeepsCrossingMarkupLiteral` | Links, images and emphasis around a display |

## Evidence

This comparison was made for the redesign, before the list rule in 037. The graphics note retained 79 displays and 157 inline formulas with each of the three bundled math fonts. The continuous 800-point image and rasterizations of all 30 PDF pages matched the pre-change render pixel for pixel. The note does not contain the indentation or unmatched-delimiter failures, so only the tests cover those.

## Open issues

- Two bare `$$` lines can still pair across a blank line in ordinary prose. Rejecting all such pairs would break multiline displays that contain blank lines.
- Inside a quote, a paragraph that begins as a multiline reference definition can remove a formula from the output. With `> [a`, `> $$x$$`, `> b]: /url` on successive lines, the first parse has no paragraph to show where the display starts, so the scanner never recognizes it. The hidden-marker check covers only recognized displays. This predates the redesign.

### A minus sign or a bullet?

Resolved in [037](037-display-math-lists.md). The redesign left these two inputs failing in opposite directions.

```markdown
$$
x
- y
- z
= 0
$$
```

The author means one equation, but Markdown sees two list items. Kasumi treated any list with several items as a boundary, so the equation fell apart.

```markdown
$$
unfinished
- item
  $$
  x
  $$
```

The first opener is unfinished and the item contains its own equation. With one bullet and no blank line, Kasumi closed the first equation at the item's opener and swallowed the bullet.
