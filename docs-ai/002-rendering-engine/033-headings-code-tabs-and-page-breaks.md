# 002.033 — Heading alignment, code tabs and prose page breaks

## Context

A two-line H1 at a 362 pt measure spread its first line across four very wide
gaps. Markdown headings took the body alignment, which is justified by
default. The title missed fitting one more word by 0.2 pt, and the remaining
84 pt went into four spaces. The stretch ratio was about 7, inside the default
tolerance of 10. The narrow-measure ragged rule uses the body size, so it did
not apply to the 26 pt heading.

The same layout audit found two more gaps. A leading tab in a code block landed
about 7 pt short of four spaces, because verbatim layout used Core Text's
default tab interval. PDF pagination kept headings with the following text,
but could leave one line of a prose paragraph alone at the bottom or top of a
page.

## Change

- **Headings align separately from body text.** A new `[profile] heading_align`
  key (`left`, `center`, `justify`; default `left`) and an optional
  `RenderStyle.headingAlignment` override drive heading layout. A block's
  explicit alignment still wins. Headings are ragged-right by default, so they
  also wrap on the ragged path. In the 362 pt case, the last word now stays on
  line two at natural spacing. Justified headings remain available as an
  opt-in.
- **Code tabs use four-space stops.** Verbatim paragraphs set a default tab
  interval of four times the code font's space advance, so a leading tab
  matches four spaces and a mid-line tab advances to the next four-column stop.
  Soft-wrapped continuation lines carry the source line's tab offset, which
  keeps tab stops on the same grid. Copied text keeps the literal tab.
- **Prose keeps two lines on each side of a page break.** Top-level body
  paragraphs (no list, quote or footnote prefix) must keep at least two lines
  on each side of a break. When no legal split fits, the paragraph moves to the
  next page whole. A paragraph that already starts the page and has no legal
  split keeps the plain cut so pagination always advances. The paragraph moves
  only when the fresh page can hold the moved lines legally: either the rest of
  the paragraph fits, or a split with two lines on each side does, after
  reserving any repeated code caption. Otherwise the original cut stays. A
  short paragraph whose last line is nearly a page tall would otherwise move,
  still break off that line, and add a page. Heading
  keep-with-next, code continuation headers and non-prose bands are unchanged.

Rejected: keeping justified headings with a heading-specific stretch limit.
Wide gaps would still appear at slightly different widths, and ragged headings
are the common typographic default. Rejected: tab stops at a fixed point
interval. Code font size varies with presets, so stops have to track the code
font.

## Refs

- Commits: `0fa5e36` (heading alignment), `333038a` (code tabs), and the
  pagination commit that adds this note. A follow-up `fix:` commit adds the
  fresh-page check after review.
- `Sources/KasumiMarkdown/RenderStyle.swift` (`TypographyAlignment`,
  `RenderStyle.headingAlignment`), `Sources/KasumiMarkdown/Typography.swift`,
  `Sources/KasumiMarkdown/ProfileField.swift`,
  `Sources/KasumiMarkdown/Bundled/ProfileSchema.json`,
  `Sources/KasumiMarkdown/DocumentLayout.swift`.
- `Sources/KasumiMarkdown/VerbatimTypesetter.swift`,
  `Sources/KasumiMarkdown/DocumentReflowSession.swift`.
- `Sources/KasumiMarkdown/DocumentPagination.swift`.
- Tests: `headingAlignmentDefaultsToLeadingAndSupportsOverrides`,
  `verbatimTabsAdvanceToFourSpaceColumns`,
  `paginationKeepsAtLeastTwoProseLinesAcrossBreaks`, plus the profile field
  count and default expectations in `ProfileTests.swift`.

## Validation

- `make test` on macOS on 2026-11-30: 319 tests in 29 suites passed, including
  the frozen paragraph geometry and pagination reference cases. No
  `fixtures/reference/` expectation changed.
- After the fresh-page check, `make test` on macOS on 2026-11-30: 319 tests
  in 29 suites passed. The new tall-last-line case keeps the original two
  pages.
- `make render` checks on macOS, run by the implementing agent: the 362 pt
  title keeps its last word on line two, a leading tab and four spaces start
  at the same pixel, and a former one-line PDF spill now carries two lines to
  the next page.
- Not verified: iOS simulator rendering, and widow/orphan behavior for list
  items, quotes and footnotes, which this change leaves unprotected.
