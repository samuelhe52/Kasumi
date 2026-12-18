# 008.005 — iOS export settings

| | |
| --- | --- |
| **Status** | Implemented |
| **Date** | 2026-12-18 |
| **Amends** | [Export options](002-export-options.md), [Mac export redesign](004-mac-export-redesign.md) |

## Decision

iOS exports from the same `ExportConfiguration` and built-in presets as the Mac, so a preset applies the same settings in both apps. iOS keeps its own form and has no preview or named preset management.

The form adds theme and appearance, typography and font size, PDF columns and a custom margin, and image output pixel width and uniform padding. An Advanced page holds line spacing, paragraph style, the three code block toggles and, for two-column PDF, the column gap. These cover the built-ins: Print and Compact use margins that match no margin preset, and Share is defined by its 1,080 px output.

Settings without an iOS control, such as heading spacing, keep the preset's values. Resetting spacing to the typography's discards them too, so after that reset Hyper Compact loses its tighter heading spacing.

PDF, PNG and JPG keep separate drafts, replacing the separate PDF and image font sizes from [002](002-export-options.md). The sheet remembers the format and its draft only after the share sheet reports a completed activity. Cancelling, dismissing the share sheet and printing leave the last saved settings unchanged.

## Evidence

On a booted iPhone 18 Pro simulator, with the `Paragraphs` fixture:

- A Hyper Compact PDF saved to Files, and the sheet restored Hyper Compact after relaunch.
- After editing the margin to 28 pt and line spacing to 1.30 and switching formats, each format kept its own modified draft.
- `sips` measured a JPG with Share overridden to 960 px and a PNG at High Resolution at 2,400 px. Both activity sheets were cancelled, and the sheet reopened to an unmodified Hyper Compact PDF.

## Open issues

- Physical printing was not tested.
- iOS drafts share the stored `ExportConfiguration` schema, so [004's migration warning](004-mac-export-redesign.md#open-issues) applies to them.
