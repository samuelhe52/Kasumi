# 002.036 — Display math inside Markdown paragraphs

## Why the heading failed

[034](034-technical-notes.md) used a temporary ATX heading to interrupt prose without adding blank lines. That gave Markdown the wrong indentation rules. In `- before` followed by six spaces and `$$x$$`, the next line can continue a paragraph but cannot start a heading. The reader showed the inserted `#`. Ending the paragraph also let indented prose become code and numbered prose start a list.

## Decision

`MarkdownExtensions` replaces a display with ordinary text on one line. A space inside the marker prevents a preceding `[name]:` from consuming it as a URL. Swift Markdown keeps the paragraph in its list item or quote, including lazy continuation lines. `DocumentParser` splits the paragraph at the marker, removes the adjacent line breaks and classifies each remaining segment independently. An image alone still becomes an image block. The formula carries its original line range. The gaps between formulas give the prose ranges, including footnote definitions.

Four cases need special handling.

- The preliminary parse supplies evidence about the delimiters. A closer outside the opening item or quote could absorb unrelated prose. Requiring both delimiters in one paragraph would also reject valid TeX such as a line starting with `- b`, `> b` or a lone `=`. A consistently indented lazy continuation can survive a list marker inside the formula.
- A GFM table accepts pipe-free rows. Separate it from a following display. A display can also hide the reference definition on the next line. Check for a definition in the source because emphasis can split its label across several nodes. After masking TeX, check for tables that absorbed a display or took the preceding paragraph’s source range. Separate a Setext underline directly after a display so it can become a rule. If title text follows the formula, keep that text in the heading. Restarting the paragraph there could turn an indented title into code.
- In `5*3`, `$$x*y$$`, `2*4` on successive lines, masking the middle asterisk can turn the other two into emphasis. Inserting a blank line to prevent this let numbered prose start a list and indented HTML consume later formulas. `separatingInlineSpans` restores literal delimiters only for spans crossing a display. Reusing all other inline nodes preserves multiline formatting and reference links resolved elsewhere in the document.
- An image can absorb a display into its alt text. Unwrap the image like a link that spans the formula. A link title or multiline reference definition can hide the marker entirely. `DisplayBoundaries` checks which markers survived as text. Only a missing marker needs a break for this case. Give it its enclosing list or quote prefix so a lazy continuation stays in the item and extra indentation cannot turn it into code.

## Evidence

The graphics note retained 79 displays and 157 inline formulas with each of the three bundled math fonts. The continuous 800-point image and rasterizations of all 30 PDF pages matched the pre-change render pixel for pixel. The note itself does not cover the indentation and unmatched-delimiter failures. See `displayMathKeepsIndentedParagraphContinuations` and `displayMathRejectsCrossContainerClosers`.

## Open issues

Two bare `$$` lines at top level can still pair across a blank line. Rejecting all such pairs would change the syntax for multiline displays containing blank lines.

Inside a quote, a multiline reference definition can disappear in the preliminary parse. For example, `> [a`, `> $$x$$`, `> b]: /url` on successive lines leave no paragraph to identify where the display starts. This predates the paragraph conversion. The missing-marker check only covers displays that the scanner recognized.

### A minus sign or a bullet?

The choice is deferred. These two inputs fail in opposite directions.

```markdown
$$
x
- y
- z
= 0
$$
```

Here the author means one equation. Markdown sees two list items. Kasumi currently treats the list as a boundary, so the equation falls apart. Writing `x - y - z = 0` on one line avoids the ambiguity.

```markdown
$$
unfinished
- item
  $$
  x
  $$
```

Here the first opener is unfinished. The item contains its own equation. With no blank line and only one bullet, Kasumi can use the item's opener as the first equation's closer and swallow the bullet. A blank line before the list keeps the two apart.

A possible rule would compare the closing delimiter's indentation with the opening delimiter and the list item's content. The final `$$` in the first example lines up with its opener. In the second example the next `$$` is indented inside the item. A strict rule could reject valid lazy continuations, so that decision needs both examples and `displayMathKeepsLazyOrderedListContinuations`.
