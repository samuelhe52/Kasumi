# 002.035 — SVG labels without the span rewrite

## Context

SwiftDraw 0.30.0 dropped `<tspan>` content from ordinary labels, so [034](034-technical-notes.md) rewrote the SVG before rendering. The rewrite had faults of its own. Splitting a label moved its `id` to a group, so `text#id` CSS rules stopped matching. A span that changed only `y` jumped back to the label's earlier `x`, `dx` and `dy` were ignored, and some position lists made parts of a label overlap. Where a span starts depends on the width of the text before it, which is known only after the renderer shapes that text. A rewrite beforehand can't fix that in general.

## Decision

Upgrade to SwiftDraw 0.31.0, which handles all of these cases itself, and delete the rewrite. `SVGImageDecoder` now passes the SVG through unchanged. Subscripts and superscripts use the font's own offsets when it provides them. In Menlo, for example, subscripts now drop less than before.

The newer release was found only after the rewrite was finished and a replacement renderer had been prototyped. When a dependency falls short, check its latest release first.

## Why not resvg

resvg 0.51.0 also positioned the labels correctly, but Chinese text was unreliable:

- On macOS, its system font search fell back to Arial Unicode MS. Given the PingFang file that Core Text uses, it selected the font but drew blank labels.
- With the fonts from the iOS 27.3 simulator runtime, some Chinese labels became missing-glyph boxes.

SwiftDraw gets font fallback from Core Text. Kasumi [doesn't bundle a CJK font](../005-cjk-font-availability/000-plan.md), so resvg would need a dependable way to find one on iOS before it is worth reconsidering.

Speed didn't change the choice. These are median times on macOS to parse and draw the graphics note's 17 diagrams at reader size, with peak memory for the process:

| Renderer | Time | Memory |
| --- | ---: | ---: |
| SwiftDraw 0.30.0 with the rewrite | 157 ms | 25 MiB |
| SwiftDraw 0.31.0 | 177 ms | 24 MiB |
| resvg, system font search | 210 ms | 218 MiB |
| resvg, nine chosen macOS font files | 56 ms | 26 MiB |

The upgrade costs about 1 ms per diagram. resvg was faster only with a fixed list of macOS fonts, including Arial Unicode MS for Chinese.

## Evidence

Two tests in `ImageTests.swift` fail with the rewrite and pass without it: `svgPositionedSpansKeepTheTextSelectorAndCurrentPen` and `svgFontRelativePositionListAfterAnAbsoluteSpanKeepsEveryRun`. In the graphics note, all 69 spans across six diagrams were visible, including the Chinese labels and subscripts.

## Open issues

Rendering was checked only on macOS. The iOS app builds, but SVG labels haven't been inspected on a simulator or device with this version.
