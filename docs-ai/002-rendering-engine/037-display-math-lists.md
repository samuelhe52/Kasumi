# 002.037 — Display delimiters inside apparent lists

## Decision

In the [first example in 036](036-display-math.md#a-minus-sign-or-a-bullet), the second `$$` closes an equation containing two subtraction lines. In the second example it opens a new equation inside a list item. Counting bullets cannot distinguish these cases because repeated subtraction looks like a list with several items.

Once the container checks pass, `permitsDisplay` compares a bare `$$` with the start of the text in the outermost list item entered since the opener, if any.

- **Left of the text**, it closes the original equation.
- **At or beyond the text**, it belongs to the item. The first opener stays literal and this `$$` is tried as a new opener.

## Which delimiters pair

An opener must start its line, apart from indentation and list or quote markers. A closer must end its line. Kasumi tries each `$$` opener only against the next unescaped `$$`. If that pair is rejected, the opener stays literal.

Each row below follows an opening `$$` line and a line containing `x`. A `·` marks a leading space.

| Next lines | Pairs? | Reason |
| --- | --- | --- |
| `- y`, `- z`, `$$` | Yes | The closer is left of the item text. |
| `- y`, `·$$` | Yes | One space is still left of the text. |
| `- y`, `··$$` | No | The delimiter belongs to the item. |
| `- y`, `··= 0$$` | Yes | This `$$` does not start its line, so it cannot open another display. |
| `- y$$` | No | The closer is on the line that starts the item. |
| `1. y`, `$$` | Yes | One numbered item is treated like a bullet. |
| `1. y`, `2. z`, `$$` | No | Several numbered items form a boundary. |
| blank line, `- y`, `$$` | No | A blank line before a new item or quote forms a boundary. |
| `> y`, `$$` | Yes | The closer is outside the apparent quote. |
| `> y`, `> $$` | No | The closer is explicitly inside a quote the opener is not in. |
| blank line, `y`, `$$` | Yes | Blank lines in ordinary prose do not stop pairing. |

The comparison is skipped for `\]`, which can only close a display. The container rules in [036](036-display-math.md#choosing-delimiters) apply to both kinds of delimiter.

## Details to preserve

- **Compare with the outermost new item.** After `- item` and `··- sub`, a line containing `··$$` starts left of the nested text but still belongs to the parent item.
- **Measure columns in the source.** Markdown can report the same column for the closers in both examples. Tabs expand to their actual tab stops. Inside a quote, columns count from the quote's content.
- **Do not require the closer to align with the opener.** That would reject the one-space closer above. It could also take a nested item's opener when the two happen to line up.

`displayMathProtectsMarkdownLookingTeX` covers equations that contain apparent lists. `displayMathRecoversInsideLaterListItems` covers unfinished openers, including nested items, tabs and quotes.

## Remaining limits

- An unfinished `$$`, adjacent bullets and an unindented `$$` look like subtraction. Kasumi accepts them as an equation.
- After an unfinished `$$`, a single `1. item` followed by `··$$` is swallowed because the item's text starts three columns in.
- After an unfinished `$$`, an item whose later line ends in `$$`, such as `··done$$`, is also swallowed.
- If the last line is `- y$$`, Markdown renders a bullet containing `y$$` and the opening dollars remain visible.

To avoid them, indent a formula inside a list to the item's text. When an equation contains subtraction lines, put its closing `$$` on a separate line to the left of the text after the minus sign.
