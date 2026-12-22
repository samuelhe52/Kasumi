import CoreText
import Foundation

#if canImport(AppKit)
    import AppKit
#else
    import UIKit
#endif

struct PlacedText {
    let paragraph: ParagraphLayout
    var origin: CGPoint
    let textOffset: Int
    var tableIndex: Int? = nil
    var isBodyParagraph = false
    var isMarker = false
    var bounds: CGRect {
        CGRect(
            x: origin.x, y: origin.y,
            width: paragraph.estimate?.width ?? (paragraph.lines.map { $0.origin.x + $0.width }.max() ?? 0),
            height: paragraph.height)
    }
    /// Unknown lines can paint outside their estimated body box, notably quote
    /// bars centered on cap height. Allow one line height on each edge, at least
    /// two points for the fixed-width quote stroke at tiny text sizes. This does
    /// not change placement or the scroll extent.
    var estimatedPaintBounds: CGRect {
        bounds.insetBy(dx: 0, dy: -(paragraph.estimate.map { max(2, $0.lineHeight) } ?? 0))
    }
}
struct PaintedRect {
    var rect: CGRect
    let color: PlatformColor
    var radius: CGFloat = 0
    var tableIndex: Int? = nil
}
struct PaintedRule {
    let start: CGPoint
    var end: CGPoint
    let color: PlatformColor
    var width: CGFloat = 1
    var tableIndex: Int? = nil
    var isQuoteBar = false
}
public struct DocumentInsets: Sendable, Equatable {
    public var top: CGFloat
    public var left: CGFloat
    public var bottom: CGFloat
    public var right: CGFloat
    public init(top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }
    public static let reader = DocumentInsets(top: 28, left: 40, bottom: 48, right: 40)
    public static let zero = DocumentInsets(top: 0, left: 0, bottom: 0, right: 0)
}
struct SourceBlockPosition {
    let lines: ClosedRange<Int>
    let start: CGFloat
    let top: CGFloat
}

struct DocumentLayout {
    var width: CGFloat
    var height: CGFloat
    var text: NSAttributedString
    var textMap: DocumentTextMap
    var paragraphs: [PlacedText]
    var backgrounds: [PaintedRect]
    var rules: [PaintedRule]
    var headingPositions: [Int: CGFloat]
    var anchorPositions: [String: CGFloat]
    /// Occupied image rectangles, including inline images, for pagination/hit testing.
    var imageBounds: [CGRect]
    var readerImages: [PlacedReaderImage]
    var paginationGroups: [Range<CGFloat>]
    /// Paragraphs that lead into the block after them, and groups that lead into the next group.
    var introductions: Set<Int> = []
    var introductoryGroups: [Range<CGFloat>] = []
    var continuedTables: [ContinuedBlock] = []
    var tables: [RenderedTable] = []
    var codeBlocks: [CodeBlockLayout] = []
    var semanticContent: DocumentSemanticContent? = nil
    var diagrams: [Int: PlacedDiagram] = [:]
    var sourceBlocks: [SourceBlockPosition] = []
}

enum DocumentTypesetter {
    private struct ContainerColumn {
        var inset: CGFloat = 0
        var markerX: CGFloat = 0
        var slot: CGFloat = 0
        var quoteID: Int?
    }

    // Resolve from the outside in: `> - text` and `- > text` have the same
    // total indent, but the marker and bar trade places.
    private static func containerColumns(
        _ containers: [DocumentBlock.Container], style: Typography, markerInset: CGFloat, markerGap: CGFloat,
        bulletDiameter: CGFloat, quoteStep: CGFloat
    ) -> [ContainerColumn] {
        var columns = Array(repeating: ContainerColumn(), count: containers.count)
        let minimum = style.size * 0.78
        for container in containers {
            guard case .item(let marker, _) = container.kind, let list = container.parent else { continue }
            let width: CGFloat
            if marker == "•" || marker == "☐" || marker == "☑" {
                width = bulletDiameter
            } else {
                let line = CTLineCreateWithAttributedString(style.attributed([InlineRun(marker)]))
                width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            }
            columns[list].slot = max(columns[list].slot, minimum, width)
        }
        for (id, container) in containers.enumerated() {
            var column = container.parent.map { columns[$0] } ?? ContainerColumn()
            switch container.kind {
            case .list:
                column.slot = columns[id].slot
                column.markerX = column.inset + markerInset
                column.inset = column.markerX + column.slot + markerGap
            case .item:
                break
            case .quote:
                column.quoteID = id
                column.inset += quoteStep
            }
            columns[id] = column
        }
        return columns
    }

    static func layout(
        _ document: ParsedDocument, width: CGFloat, style unresolvedStyle: Typography, insets: DocumentInsets = .reader,
        scrollableTables: Bool = false, preparation: ReflowPreparation? = nil, viewport: ViewportConstruction? = nil,
        buildSemanticContent: Bool = true, buildTextStorage: Bool = true
    )
        -> DocumentLayout
    {
        precondition(buildTextStorage || !buildSemanticContent)
        var style = unresolvedStyle
        if style.profileValues.resolved(.hyphenationLanguage).string == "auto" {
            style.profileValues[.hyphenationLanguage] = .string(document.languageAnalysis.hyphenationLanguage)
        }
        let available = max(20, width - insets.left - insets.right)
        let pageMeasure = style.limitWidth ? min(available, style.widthLimit) : available
        let pageLeft = insets.left + (available - pageMeasure) / 2
        let theme = style.documentTheme
        let codeStyle = style.codeBlockStyle.resolved
        let markerInset = style.profileValues.resolved(.markerInset).number! * style.size
        let markerGap = style.profileValues.resolved(.listMarkerGap).number!
        let bulletDiameter = style.profileValues.resolved(.listBulletSize).number! * style.size
        let barWidth: CGFloat = 3
        let quoteGap = style.profileValues.resolved(.quoteBarGap).number!
        let quoteStep = markerInset + barWidth + quoteGap
        let columns = containerColumns(
            document.containers, style: style, markerInset: markerInset, markerGap: markerGap,
            bulletDiameter: bulletDiameter, quoteStep: quoteStep)
        var quoteRules: [Int: Int] = [:]
        var y = insets.top
        let storage = NSMutableAttributedString(string: "")
        var storageLength = 0
        var paragraphs: [PlacedText] = []
        var backgrounds: [PaintedRect] = []
        var rules: [PaintedRule] = []
        var headings: [Int: CGFloat] = [:]
        var anchors: [String: CGFloat] = [:]
        var headingCounts: [String: Int] = [:]
        var imageBounds: [CGRect] = []
        var readerImages: [PlacedReaderImage] = []
        var paginationGroups: [Range<CGFloat>] = []
        var introductions: Set<Int> = []
        var introductoryGroups: [Range<CGFloat>] = []
        var continuedTables: [ContinuedBlock] = []
        var tables: [RenderedTable] = []
        var codeBlocks: [CodeBlockLayout] = []
        var diagrams: [Int: PlacedDiagram] = [:]
        var sourceBlocks: [SourceBlockPosition] = []
        var paragraphValues = style.profileValues
        paragraphValues[.hangingPunctuation] = .flag(style.hangingPunctuation)
        paragraphValues[.autoRaggedNarrow] = .flag(style.narrowMeasureRagged)
        paragraphValues[.autoRaggedMeasureEm] = .number(style.narrowMeasureEm)
        let defaultFont = style.font()
        var preparationBlock = -1
        var preparationSlot = 0
        var forceExactParagraphs = false
        var deferBlock = false
        func attributed(
            _ runs: [InlineRun], size: Double? = nil, heading: Bool = false, code: Bool = false,
            headingLevel: Int? = nil, attachmentWidth: CGFloat? = nil, allowPlaceholder: Bool = true,
            syntax: [CodeSyntax.Token] = []
        ) -> NSAttributedString {
            let slot = preparationSlot
            preparationSlot += 1
            if allowPlaceholder, deferBlock, let preparation {
                return preparation.placeholder(block: preparationBlock, slot: slot, runs: runs)
            }
            func build() -> NSAttributedString {
                // Color inside the cached build: ReflowPreparation reuses shaping by
                // the identity of the string it retains, so coloring afterwards
                // would miss that cache on every reflow.
                MissingGlyphFallback.applying(
                    to: CodeSyntax.applying(
                        syntax,
                        to: style.attributed(
                            runs, size: size, heading: heading, code: code, headingLevel: headingLevel,
                            baseURL: document.baseURL, imageMaxWidth: attachmentWidth ?? pageMeasure,
                            mathMaxWidth: attachmentWidth ?? .infinity),
                        theme: theme))
            }
            func prepared() -> NSAttributedString {
                preparation?.attributed(
                    block: preparationBlock, slot: slot, runs: runs, size: size, heading: heading, code: code,
                    level: headingLevel, build: build) ?? build()
            }
            if let viewport { return viewport.attributed(block: preparationBlock, slot: slot, build: prepared) }
            return prepared()
        }
        func attachment(_ build: () -> NSAttributedString?) -> NSAttributedString? {
            if let viewport { return viewport.attachment(block: preparationBlock, build: build) }
            return build()
        }
        func diagram(_ block: DocumentBlock, measure: CGFloat) -> NSAttributedString? {
            attachment {
                guard
                    let scene = try? MermaidTypesetter.layout(
                        block.text, size: 14, fontFamily: style.latinFamily, dark: style.dark,
                        textStyle: .native(style),
                        theme: style.documentTheme)
                else { return nil }
                return MermaidAttachment(
                    source: block.text, scene: scene, fontSize: 14, fontFamily: style.latinFamily, dark: style.dark,
                    maximumWidth: measure, renderScale: style.size / 16
                ).attributed()
            }
        }
        func place(
            _ attributed: NSAttributedString, x: CGFloat, y: CGFloat, width: CGFloat, size: CGFloat,
            alignment: ParagraphAlignment, indent: CGFloat = 0, verbatim: Bool = false,
            isBodyParagraph: Bool = false
        ) -> CGFloat {
            let offset = storageLength
            storageLength += attributed.length + 1
            if buildTextStorage {
                storage.append(attributed)
                storage.append(NSAttributedString(string: "\n"))
            }
            let prepared = preparation?.paragraph(attributed, fontSize: size, verbatim: verbatim)
            let index = paragraphs.count
            let paragraph: ParagraphLayout
            if let existing = viewport?.exact[index] {
                paragraph = existing
            } else if let viewport, !forceExactParagraphs, !viewport.selected.contains(index),
                let preparation, let prepared
            {
                paragraph = ParagraphLayout(
                    attributed: prepared.attributed, lines: [],
                    height: preparation.height(
                        at: index, width: max(1, width), prepared: prepared, lineHeight: size * style.lineSpacing),
                    semanticContent: prepared.semanticContent, estimate: (max(1, width), size * style.lineSpacing))
            } else {
                paragraph = ParagraphTypesetter.layout(
                    attributed, width: max(1, width), fontSize: size, lineSpacing: style.lineSpacing,
                    alignment: alignment, indent: indent, verbatim: verbatim, profileValues: paragraphValues,
                    outerWidth: pageMeasure, baseEm: style.size, preparation: prepared, deferFragments: prepared != nil)
                viewport?.exact[index] = paragraph
                preparation?.measuredHeight(paragraph.height, at: index, width: max(1, width))
            }
            paragraphs.append(
                PlacedText(
                    paragraph: paragraph, origin: CGPoint(x: x, y: y), textOffset: offset,
                    isBodyParagraph: isBodyParagraph))
            for line in paragraph.lines {
                attributed.enumerateAttribute(.kasumiImage, in: line.range) { value, range, _ in
                    guard let image = value as? ImageAttachment else { return }
                    let offset = line.offset(forStringIndex: range.location)
                    let rect = CGRect(
                        x: x + line.origin.x + offset, y: y + line.origin.y - image.size.height,
                        width: image.size.width, height: image.size.height)
                    imageBounds.append(rect)
                    if let request = image.readerRequest {
                        readerImages.append(PlacedReaderImage(rect: rect, request: request, tableIndex: nil))
                    }
                }
                attributed.enumerateAttribute(.kasumiDiagram, in: line.range) { value, range, _ in
                    guard let diagram = value as? MermaidAttachment else { return }
                    let top = y + line.origin.y - diagram.size.height
                    paginationGroups.append(top..<(top + diagram.size.height))
                    let left = x + line.origin.x + line.offset(forStringIndex: range.location)
                    diagrams[index] = PlacedDiagram(
                        attachment: diagram, topLeft: CGPoint(x: left, y: top),
                        renderedOffset: offset + range.location)
                }
            }
            return paragraph.height
        }
        var firstBodyParagraph = true
        for (blockIndex, block) in document.blocks.enumerated() {
            let top = y
            let column = block.containerID.map { columns[$0] } ?? ContainerColumn()
            var left = pageLeft + column.inset
            var measure = max(12, pageMeasure - column.inset)
            func extendQuotes(from start: CGFloat, to end: CGFloat) {
                var quote = column.quoteID
                while let id = quote {
                    if let index = quoteRules[id] {
                        rules[index].end.y = end
                    } else {
                        let x = pageLeft + columns[id].inset - quoteGap - barWidth / 2
                        quoteRules[id] = rules.count
                        rules.append(
                            PaintedRule(
                                start: CGPoint(x: x, y: start), end: CGPoint(x: x, y: end),
                                color: style.ruleColor, width: barWidth, isQuoteBar: true))
                    }
                    quote = document.containers[id].parent.flatMap { columns[$0].quoteID }
                }
            }
            defer {
                if let lines = block.sourceLines, y > top {
                    sourceBlocks.append(SourceBlockPosition(lines: lines, start: top, top: headings[block.id] ?? top))
                }
            }
            preparationBlock = blockIndex
            preparationSlot = 0
            // One block can open several items, as in `1. - text`. Outermost first.
            var openedItems: [(column: ContainerColumn, marker: String)] = []
            var container = block.containerID
            while let id = container, document.containers[id].firstBlock == blockIndex {
                if case .item(let marker, _) = document.containers[id].kind {
                    openedItems.insert((columns[id], marker), at: 0)
                }
                container = document.containers[id].parent
            }
            let markerCount = openedItems.count + (block.footnoteLabel == nil ? 0 : 1)
            let count: Int
            if block.kind == .table, let first = block.rows.first {
                count = markerCount + block.rows.reduce(0) { $0 + min(first.count, $1.count) }
            } else {
                count = markerCount + 1
            }
            let selected =
                viewport.map { viewport in
                    (paragraphs.count..<(paragraphs.count + count)).contains { viewport.selected.contains($0) }
                } ?? true
            // Resource-dependent images and diagram fallbacks retain their exact
            // storage path. Other offscreen blocks need only semantic text.
            deferBlock =
                viewport != nil && !selected && block.kind != .image && block.kind != .diagram
                && !block.runs.contains(where: { $0.traits.contains(.image) })
                && !block.rows.joined().joined().contains(where: { $0.traits.contains(.image) })
            forceExactParagraphs = !deferBlock && [.table, .image, .math, .diagram].contains(block.kind)
            func displayMath(width: CGFloat) -> NSAttributedString {
                deferBlock
                    ? preparation!.placeholder(block: blockIndex, slot: preparationSlot, runs: block.runs)
                    : attachment {
                        MissingGlyphFallback.applying(
                            to:
                                MathAttachment(
                                    source: block.text, size: style.size, display: true, options: style.mathOptions,
                                    textStyle: style, maximumWidth: width
                                )
                                .attributed(
                                    color: style.textColor,
                                    fallbackFont: style.font(size: style.size * 0.88, code: true)))
                    }!
            }
            // Every kind of block can open an item or a footnote, so draw their markers first.
            let isDiagram = block.kind == .diagram && style.mermaidEnabled
            let markerTop = y + (block.kind == .math || isDiagram ? style.size * 0.5 : 0)
            var markers: [(paragraph: Int, bullet: Int?, baseline: CGFloat)] = []
            if let label = block.footnoteLabel, let display = block.footnoteDisplay {
                // Styled like the in-text reference: script size, raised by the superscript shift.
                let marker = attributed([InlineRun(display, traits: [.footnote])])
                var markerAscent: CGFloat = 0
                let markerWidth = CGFloat(
                    CTLineGetTypographicBounds(CTLineCreateWithAttributedString(marker), &markerAscent, nil, nil))
                // Footnote text shares the quote text column; the marker hangs before it.
                let markerSep = style.size * style.profileValues.resolved(.footnoteMarkSep).number!
                let inset = max(quoteStep, markerWidth + markerSep)
                if anchors["fn-" + label] == nil {
                    anchors["fn-" + label] = markerTop
                    // Lines set their baseline at max(ascent, size); the raised marker's
                    // ascent can exceed the size, so lift it to share the body baseline.
                    _ = place(
                        marker, x: left + inset - markerSep - markerWidth,
                        y: markerTop - max(0, markerAscent - style.size),
                        width: max(1, markerWidth + 1), size: style.size, alignment: .leading)
                }
                left += inset
                measure = max(12, measure - inset)
            }
            for item in openedItems {
                let slot = item.column.slot
                let x = pageLeft + item.column.markerX
                let label = NSMutableAttributedString(
                    attributedString: attributed([InlineRun(item.marker)], allowPlaceholder: false))
                var bullet: Int?
                if item.marker == "•" {
                    label.addAttribute(
                        .foregroundColor, value: PlatformColor.clear, range: NSRange(location: 0, length: label.length))
                    bullet = backgrounds.count
                    let baseline = max(defaultFont.ascender, style.size)
                    backgrounds.append(
                        PaintedRect(
                            rect: CGRect(
                                x: x + (slot - bulletDiameter) / 2,
                                y: markerTop + baseline - defaultFont.xHeight / 2 - bulletDiameter / 2,
                                width: bulletDiameter, height: bulletDiameter), color: style.textColor,
                            radius: bulletDiameter / 2))
                }
                let index = paragraphs.count
                _ = place(label, x: x, y: markerTop, width: slot + 1, size: style.size, alignment: .trailing)
                paragraphs[index].isMarker = true
                if let line = paragraphs[index].paragraph.lines.first {
                    markers.append((index, bullet, markerTop + line.origin.y))
                }
            }
            // Han text, headings and tall formulas sit lower than a Latin marker placed alone.
            // Markers of images and diagrams stay at the top.
            func alignMarkers(to baseline: CGFloat) {
                for marker in markers {
                    let shift = baseline - marker.baseline
                    paragraphs[marker.paragraph].origin.y += shift
                    // A bullet centers on lowercase Latin. Han glyphs center higher, which
                    // offsets their lower baseline; follow only taller content.
                    if let bullet = marker.bullet {
                        backgrounds[bullet].rect.origin.y += max(0, shift - style.size * 0.06)
                    }
                }
            }
            if block.kind == .heading {
                let size = style.size * style.headingScale(block.level)
                let fontSize = style.headingSize(block.level)
                if y > insets.top { y += size * style.headingSpaceBefore }
                firstBodyParagraph = true
                let headingTop = y
                headings[block.id] = headingTop
                let slug = anchorSlug(block.text)
                let duplicate = headingCounts[slug, default: 0]
                anchors[slug + (duplicate == 0 ? "" : "-\(duplicate)")] = y
                headingCounts[slug] = duplicate + 1
                y += place(
                    attributed(block.runs, size: fontSize, heading: true, headingLevel: block.level, attachmentWidth: measure),
                    x: left, y: y, width: measure, size: size, alignment: block.alignment ?? style.headingAlignment)
                if let line = paragraphs.last?.paragraph.lines.first { alignMarkers(to: headingTop + line.origin.y) }
                extendQuotes(from: headingTop, to: y)
                y += size * style.headingSpaceAfter
            } else if block.kind == .image {
                y += place(
                    attributed(block.runs, attachmentWidth: measure), x: left, y: y, width: measure, size: style.size,
                    alignment: block.alignment ?? .centered)
                extendQuotes(from: top, to: y)
                y += style.size * 0.65
            } else if isDiagram, let diagram = diagram(block, measure: measure) {
                y += style.size * 0.5
                let diagramTop = y
                y += place(diagram, x: left, y: y, width: measure, size: style.size, alignment: .centered)
                extendQuotes(from: diagramTop, to: y)
                y += style.size * 0.65
            } else if block.kind == .rule {
                y += style.size * 0.75
                rules.append(
                    PaintedRule(
                        start: CGPoint(x: left, y: y), end: CGPoint(x: left + measure, y: y), color: style.ruleColor))
                y += style.size * 1.25
                extendQuotes(from: top, to: y)
            } else if block.kind == .table, let first = block.rows.first, !first.isEmpty {
                let grid = style.profileValues.resolved(.tableStyle).string == "grid"
                let columns = first.count
                var size = CGFloat(style.size)
                var horizontalPadding = size * 0.6
                var cells = block.rows.enumerated().map { row, cells in
                    cells.map { attributed($0, heading: row == 0) }
                }
                // File exports cannot scroll. When even the longest words do not
                // fit side by side, tighten the columns, then shrink the text.
                if !scrollableTables, preparation == nil {
                    func scale(padding: CGFloat) -> CGFloat {
                        TableColumns(
                            cells: cells, count: columns, em: size, padding: padding,
                            options: ParagraphProfileOptions(values: paragraphValues)
                        ) { ParagraphPreparation($0, fontSize: size, verbatim: false) }.wordScale(measure: measure)
                    }
                    if scale(padding: horizontalPadding) < 1 {
                        // Optical sizes and rounded code sizes do not shrink in
                        // proportion, so measure again after each step.
                        let smallest = size * 0.6
                        for _ in 0..<3 {
                            let fitted = scale(padding: size * 0.3)
                            guard fitted < 1, size > smallest else { break }
                            size = max(smallest, size * fitted * 0.995)
                            cells = block.rows.enumerated().map { row, cells in
                                cells.map { attributed($0, size: size, heading: row == 0) }
                            }
                        }
                        horizontalPadding = size * 0.3
                    }
                }
                let verticalPadding = size * 0.3
                let widths = viewport?.tableWidths[blockIndex] ?? {
                    let options = ParagraphProfileOptions(values: paragraphValues)
                    func build() -> TableColumns? {
                        guard !deferBlock else { return nil }
                        return TableColumns(
                            cells: cells, count: columns, em: size, padding: horizontalPadding, options: options
                        ) { cell in
                            preparation?.paragraph(cell, fontSize: size, verbatim: false)
                                ?? ParagraphPreparation(cell, fontSize: size, verbatim: false)
                        }
                    }
                    let metrics = if let preparation {
                        preparation.tableColumns(
                            block: blockIndex, rows: block.rows, em: size,
                            padding: horizontalPadding, options: options, build: build)
                    } else {
                        build()
                    }
                    return metrics?.widths(measure: measure, scrollable: scrollableTables)
                        ?? Array(repeating: measure / CGFloat(columns), count: columns)
                }()
                if !deferBlock { viewport?.tableWidths[blockIndex] = widths }
                let tableWidth = widths.reduce(0, +)
                let tableLeft = left + max(0, (measure - tableWidth) / 2)
                let paragraphStart = paragraphs.count
                let textStart = storageLength
                let imageStart = readerImages.count
                let backgroundStart = backgrounds.count
                let ruleStart = rules.count
                let top = y
                var rowTops: [CGFloat] = []
                for (rowIndex, row) in block.rows.enumerated() {
                    let rowStart = paragraphs.count
                    let rowTop = y
                    var x = tableLeft
                    var height: CGFloat = size * style.lineSpacing + verticalPadding * 2
                    for (column, cell) in row.enumerated() where column < columns {
                        let attr =
                            cell.contains(where: { $0.traits.contains(.image) || $0.traits.contains(.math) })
                            ? attributed(
                                cell, size: size, heading: rowIndex == 0,
                                attachmentWidth: max(1, widths[column] - horizontalPadding * 2))
                            : cells[rowIndex][column]
                        let alignment: ParagraphAlignment =
                            column < block.alignments.count && block.alignments[column].lowercased().contains("right")
                            ? .trailing
                            : column < block.alignments.count
                                && block.alignments[column].lowercased().contains("center") ? .centered : .leading
                        height = max(
                            height,
                            place(
                                attr, x: x + horizontalPadding, y: y + verticalPadding,
                                width: widths[column] - horizontalPadding * 2, size: size,
                                alignment: alignment) + verticalPadding * 2)
                        x += widths[column]
                    }
                    // Han and Latin faces have different ascents; share one baseline.
                    let aligned = (rowStart..<paragraphs.count).filter { index in
                        paragraphs[index].paragraph.lines.first.map { !containsAttachment($0, in: paragraphs[index]) }
                            ?? false
                    }
                    let baseline = aligned.compactMap { paragraphs[$0].paragraph.lines.first?.origin.y }.max() ?? 0
                    for index in aligned {
                        let shift = baseline - paragraphs[index].paragraph.lines[0].origin.y
                        paragraphs[index].origin.y += shift
                        height = max(height, shift + paragraphs[index].paragraph.height + verticalPadding * 2)
                    }
                    if rowIndex == 0 {
                        if !aligned.isEmpty { alignMarkers(to: rowTop + verticalPadding + baseline) }
                        backgrounds.append(
                            PaintedRect(
                                rect: CGRect(x: tableLeft, y: y, width: tableWidth, height: height),
                                color: theme.color("table_header_background")!))
                    }
                    y += height
                    rowTops.append(rowTop)
                    if rowIndex == 0 || grid {
                        rules.append(
                            PaintedRule(
                                start: CGPoint(x: tableLeft, y: y), end: CGPoint(x: tableLeft + tableWidth, y: y),
                                color: style.ruleColor))
                    }
                }
                if grid {
                    var edge = tableLeft
                    for column in 0...columns {
                        rules.append(
                            PaintedRule(
                                start: CGPoint(x: edge, y: top), end: CGPoint(x: edge, y: y), color: style.ruleColor))
                        if column < columns { edge += widths[column] }
                    }
                }
                for edge in [top, y] {
                    rules.append(
                        PaintedRule(
                            start: CGPoint(x: tableLeft, y: edge), end: CGPoint(x: tableLeft + tableWidth, y: edge),
                            color: style.textColor, width: 1.2))
                }
                // Keep the header with the first row and the last two rows together.
                // The outer groups include the full width of the table's edge rules.
                let rowEdges = [max(0, top - 0.6)] + rowTops.dropFirst(2) + [y + 0.6]
                for (index, start) in rowEdges.dropLast().enumerated() {
                    let group = start..<rowEdges[index + 1]
                    if index == rowEdges.count - 3 {
                        introductoryGroups.append(group)
                    } else {
                        paginationGroups.append(group)
                    }
                }
                if rowTops.count > 2 {
                    continuedTables.append(
                        ContinuedBlock(range: top..<y, header: max(0, top - 0.6)..<(rowTops[1] + 0.5)))
                }
                let tableIndex = tables.count
                for index in paragraphStart..<paragraphs.count { paragraphs[index].tableIndex = tableIndex }
                for index in imageStart..<readerImages.count { readerImages[index].tableIndex = tableIndex }
                for index in backgroundStart..<backgrounds.count { backgrounds[index].tableIndex = tableIndex }
                for index in ruleStart..<rules.count { rules[index].tableIndex = tableIndex }
                tables.append(
                    RenderedTable(
                        id: tableIndex,
                        frame: CGRect(x: tableLeft, y: top - 1, width: min(measure, tableWidth), height: y - top + 2),
                        contentWidth: tableWidth, textOffsets: textStart..<max(textStart, storageLength - 1)))
                extendQuotes(from: top, to: y)
                y += style.size
            } else {
                let isCode = block.kind == .code || block.kind == .diagram
                let isMath = block.kind == .math
                if isMath { y += style.size * 0.5 }
                let codePadding = isCode ? codeStyle.padding(fitting: measure) : .zero
                let inset = codePadding.left
                let contentWidth = max(12, measure - inset - codePadding.right)
                let top = y
                if isCode { y += (codeStyle.caption?.height ?? 0) + codePadding.top }
                let codeContentTop = y
                if block.kind == .diagram && style.mermaidEnabled {
                    let reason: String
                    do {
                        _ = try MermaidTypesetter.layout(
                            block.text, size: 14, fontFamily: style.latinFamily, dark: style.dark,
                            textStyle: .native(style), theme: style.documentTheme)
                        reason = "unavailable"
                    } catch let error as MermaidError { reason = error.explanation } catch {
                        reason = "layout unavailable"
                    }
                    let caption = attributed([InlineRun("Mermaid · not rendered: " + reason)], size: style.size * 0.75)
                    y +=
                        place(
                            caption, x: left + inset, y: y, width: contentWidth, size: style.size * 0.75,
                            alignment: .leading) + 4
                }
                let attr =
                    isMath
                    ? displayMath(width: contentWidth)
                    : attributed(
                        block.runs, size: style.size * (isCode ? 0.88 : 1), code: isCode, attachmentWidth: contentWidth,
                        syntax: block.syntaxTokens)
                let alignment: ParagraphAlignment =
                    isCode ? .leading : (block.alignment ?? (isMath ? .centered : style.alignment))
                let bodyParagraph =
                    block.kind == .paragraph && block.level == 0 && block.prefix.isEmpty && block.footnoteLabel == nil
                if bodyParagraph { y += style.size * style.paraSpaceBefore }
                let firstRun =
                    attr.length > 0
                    ? attr.attribute(.kasumiParagraphRun, at: 0, effectiveRange: nil) as? ParagraphRunStyle : nil
                let firstRunEm = firstRun.map { CTFontGetSize($0.baseFont) } ?? defaultFont.pointSize
                var indent =
                    bodyParagraph && block.alignment == nil && (style.indentFirstParagraph || !firstBodyParagraph)
                    ? firstRunEm * style.firstLineIndent : 0
                if indent > 0, attr.length > 0,
                    let math = attr.attribute(.kasumiMath, at: 0, effectiveRange: nil) as? MathAttachment
                {
                    indent = min(indent, max(0, contentWidth - math.width))
                }
                y += place(
                    attr, x: left + inset, y: y, width: contentWidth, size: style.size * (isCode ? 0.88 : 1),
                    alignment: alignment, indent: indent, verbatim: isCode, isBodyParagraph: bodyParagraph)
                if let body = paragraphs.last, let line = body.paragraph.lines.first {
                    alignMarkers(to: body.origin.y + line.origin.y)
                }
                if column.quoteID != nil, !isCode {
                    if !isMath, let placed = paragraphs.last, let first = placed.paragraph.lines.first,
                        let last = placed.paragraph.lines.last
                    {
                        // Center the outer ends on the cap-height band, not the leading below each line.
                        let center = placed.origin.y - defaultFont.capHeight / 2
                        let halfLine = style.size * style.lineSpacing / 2
                        var start = center + first.origin.y - halfLine
                        var end = center + last.origin.y + halfLine
                        // Images and tall formulas can reach past the band.
                        if first.ascent > style.size * 1.5 {
                            start = min(start, placed.origin.y + first.origin.y - first.ascent)
                        }
                        if last.descent > style.size {
                            end = max(end, placed.origin.y + last.origin.y + last.descent)
                        }
                        extendQuotes(from: start, to: end)
                    } else {
                        extendQuotes(from: top, to: y)
                    }
                }
                if isMath {
                    y += style.size * 0.65
                    continue
                }
                if bodyParagraph { firstBodyParagraph = false }
                if isCode {
                    let contentFrame = CGRect(
                        x: left + inset, y: codeContentTop, width: contentWidth, height: y - codeContentTop)
                    y += codePadding.bottom
                    extendQuotes(from: top, to: y)
                    let frame = CGRect(x: left, y: top, width: measure, height: y - top)
                    if codeStyle.drawsBackground {
                        backgrounds.append(
                            PaintedRect(
                                rect: frame,
                                color: codeStyle.backgroundColor?.nsColor ?? theme.color("code_block_background")!,
                                radius: codeStyle.cornerRadius))
                    }
                    codeBlocks.append(
                        CodeBlockLayout(
                            id: block.id, frame: frame, contentFrame: contentFrame, language: block.language,
                            source: block.codeSource ?? block.text, style: style))
                    // Keep the decorative header with the first two code lines, and
                    // the rounded bottom padding with the final two. Long
                    // blocks can still paginate between their ordinary lines.
                    var headerBottom = codeContentTop
                    if let body = paragraphs.last, let second = body.paragraph.lines.prefix(2).last {
                        headerBottom = max(headerBottom, body.origin.y + second.origin.y + second.descent)
                    }
                    if headerBottom > top { paginationGroups.append(top..<headerBottom) }
                    if let last = paragraphs.last, let line = last.paragraph.lines.suffix(2).first {
                        paginationGroups.append((last.origin.y + line.origin.y - line.ascent)..<y)
                    } else {
                        paginationGroups.append(top..<y)
                    }
                }
                let next = blockIndex + 1 < document.blocks.count ? document.blocks[blockIndex + 1] : nil
                let nextIsBody =
                    next?.kind == .paragraph && next?.level == 0 && next?.prefix.isEmpty == true
                    && next?.footnoteLabel == nil
                if !isCode, let placed = paragraphs.last {
                    let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let displays: [DocumentBlock.Kind] = [.table, .image, .diagram, .code]
                    if text.hasSuffix(":") || text.hasSuffix("：")
                        || placed.paragraph.lines.count == 1 && next.map({ displays.contains($0.kind) }) == true
                    {
                        introductions.insert(paragraphs.count - 1)
                    }
                }
                let spaceAfter: Double
                if let next, next.kind == block.kind, !isCode, let spacing = next.listSpacing {
                    // Items of a tight list are lines, not paragraphs. In a loose list, markers
                    // separate them as an indent separates paragraphs.
                    spaceAfter =
                        spacing == .tight
                        ? 0
                        : next.prefix.isEmpty
                            ? style.paraSpaceAfter : min(style.paraSpaceBetween, style.paraSpaceAfter)
                } else if bodyParagraph && nextIsBody {
                    spaceAfter = style.paraSpaceBetween
                } else if next?.kind == .math {
                    spaceAfter = min(style.paraSpaceBetween, style.paraSpaceAfter)
                } else {
                    spaceAfter = style.paraSpaceAfter
                }
                y += style.size * spaceAfter
            }
        }
        let semantic =
            buildSemanticContent ? preparation?.semanticContent(paragraphs: paragraphs, storage: storage) : nil
        let textMap =
            buildSemanticContent
            ? (semantic?.textMap ?? DocumentTextMap(storage)) : DocumentTextMap(NSAttributedString(string: ""))
        return DocumentLayout(
            width: width, height: y + insets.bottom, text: storage,
            textMap: textMap,
            paragraphs: paragraphs, backgrounds: backgrounds, rules: rules, headingPositions: headings,
            anchorPositions: anchors, imageBounds: imageBounds, readerImages: readerImages,
            paginationGroups: paginationGroups, introductions: introductions,
            introductoryGroups: introductoryGroups, continuedTables: continuedTables, tables: tables,
            codeBlocks: codeBlocks, semanticContent: semantic, diagrams: diagrams, sourceBlocks: sourceBlocks)
    }

    /// Images and diagrams record their page bounds when placed, so their lines must not move.
    private static func containsAttachment(_ line: ShapedLine, in placed: PlacedText) -> Bool {
        var found = false
        placed.paragraph.attributed.enumerateAttributes(in: line.range) { values, _, stop in
            if values[.kasumiImage] != nil || values[.kasumiDiagram] != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    static func anchorSlug(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(.whitespaces).union(CharacterSet(charactersIn: "-_"))
        let filtered = String(text.lowercased().unicodeScalars.filter { allowed.contains($0) })
        return filtered.split(whereSeparator: \.isWhitespace).joined(separator: "-")
    }

    /// Draw in a top-left, downward-positive graphics coordinate space.
    static func draw(
        _ layout: DocumentLayout, in context: CGContext, sourceRange: Range<CGFloat>? = nil,
        excludingScrollableTables: Bool = false, tableIndex: Int? = nil, pdfLinks: PDFLinkAnnotations? = nil,
        highlights: [(rects: [CGRect], color: CGColor)] = []
    ) {
        func include(_ index: Int?) -> Bool {
            if let tableIndex { return index == tableIndex }
            if excludingScrollableTables, let index { return !layout.tables[index].isScrollable }
            return true
        }
        func clipTable(_ index: Int?) {
            if tableIndex == nil, let index, layout.tables[index].isScrollable {
                context.clip(to: layout.tables[index].frame)
            }
        }
        let clip = context.boundingBoxOfClipPath
        for background in layout.backgrounds where include(background.tableIndex) && background.rect.intersects(clip) {
            context.saveGState()
            defer { context.restoreGState() }
            clipTable(background.tableIndex)
            context.setFillColor(background.color.cgColor)
            if background.radius > 0 {
                context.addPath(
                    CGPath(
                        roundedRect: background.rect, cornerWidth: background.radius, cornerHeight: background.radius,
                        transform: nil))
                context.fillPath()
            } else {
                context.fill(background.rect)
            }
        }
        // A single winding fill keeps overlapping rectangles at one opacity.
        // Paint under the glyphs so their colors survive selection and Find.
        for highlight in highlights where !highlight.rects.isEmpty {
            context.setFillColor(highlight.color)
            context.beginPath()
            context.addRects(highlight.rects)
            context.fillPath()
        }
        if tableIndex == nil {
            for code in layout.codeBlocks { code.drawLabel(in: context) }
        }
        for rule in layout.rules where include(rule.tableIndex) {
            let bounds = CGRect(
                x: min(rule.start.x, rule.end.x), y: min(rule.start.y, rule.end.y),
                width: abs(rule.end.x - rule.start.x), height: abs(rule.end.y - rule.start.y)
            ).insetBy(dx: -rule.width / 2, dy: -rule.width / 2)
            guard bounds.intersects(clip) else { continue }
            context.saveGState()
            defer { context.restoreGState() }
            clipTable(rule.tableIndex)
            context.setStrokeColor(rule.color.cgColor)
            context.setLineWidth(rule.width)
            context.move(to: rule.start)
            context.addLine(to: rule.end)
            context.strokePath()
        }
        for (index, item) in layout.paragraphs.enumerated() where include(item.tableIndex) {
            context.saveGState()
            defer { context.restoreGState() }
            clipTable(item.tableIndex)
            for line in item.paragraph.lines {
                if let sourceRange {
                    let top = item.origin.y + line.origin.y - line.ascent
                    // Tightly spaced lines overlap; a page shows only those based on it.
                    let baseline = item.origin.y + line.origin.y
                    guard baseline > sourceRange.lowerBound, top < sourceRange.upperBound else { continue }
                }
                // Include a generous em-sized allowance for italic glyph ink
                // beyond advances, accents and decoration. This keeps a page
                // export from repainting every off-page CTLine in the document.
                let ink = CGRect(
                    x: item.origin.x + line.origin.x, y: item.origin.y + line.origin.y - line.ascent, width: line.width,
                    height: line.ascent + line.descent
                ).insetBy(dx: -max(4, line.ascent), dy: -4)
                guard ink.intersects(clip) else { continue }
                if let pdfLinks {
                    if let diagram = layout.diagrams[index] {
                        for link in diagram.linkRects {
                            pdfLinks.write(link.target, rect: link.rect, clip: clip, in: context)
                        }
                    }
                    let attributed = item.paragraph.attributed
                    attributed.enumerateAttribute(.link, in: line.range) { value, range, _ in
                        guard let value else { return }
                        for rect in line.linkRects(for: range, in: attributed) {
                            pdfLinks.write(
                                value,
                                rect: rect.offsetBy(
                                    dx: item.origin.x + line.origin.x, dy: item.origin.y + line.origin.y),
                                clip: clip, in: context)
                        }
                    }
                }
                context.saveGState()
                context.translateBy(x: item.origin.x + line.origin.x, y: item.origin.y + line.origin.y)
                context.scaleBy(x: 1, y: -1)
                context.textPosition = .zero
                let attributes = item.paragraph.attributed
                func decorationRect(_ range: NSRange, ascent: CGFloat, descent: CGFloat) -> CGRect {
                    let start = line.offset(forStringIndex: range.location)
                    let end = line.offset(forStringIndex: NSMaxRange(range), affinity: .precedingFragment)
                    return CGRect(
                        x: min(start, end), y: -descent - 1, width: abs(end - start), height: ascent + descent + 2)
                }
                attributes.enumerateAttribute(.backgroundColor, in: line.range) { value, range, _ in
                    guard let color = value as? PlatformColor else { return }
                    var ascent: CGFloat = 0
                    var descent: CGFloat = 0
                    attributes.enumerateAttributes(in: range) { values, _, _ in
                        guard let font = values[.font] as? PlatformFont else { return }
                        let baseline = values[.baselineOffset] as? CGFloat ?? 0
                        ascent = max(ascent, font.ascender + baseline)
                        descent = max(descent, -font.descender - baseline)
                    }
                    context.setFillColor(color.cgColor)
                    if line.fragments.isEmpty {
                        for span in CoreTextRangeGeometry.extents(in: line.line, for: range) {
                            context.fill(
                                CGRect(
                                    x: span.lowerBound, y: -descent - 1,
                                    width: span.upperBound - span.lowerBound, height: ascent + descent + 2))
                        }
                    } else {
                        var rect = decorationRect(range, ascent: ascent, descent: descent)
                        if NSMaxRange(range) == NSMaxRange(line.range), let hyphen = line.hyphen {
                            rect.size.width = max(rect.maxX, hyphen.x + hyphen.width) - rect.minX
                        }
                        context.fill(rect)
                    }
                }
                attributes.enumerateAttribute(.kasumiCodeCapsule, in: line.range) { value, range, _ in
                    guard let capsule = value as? InlineCodeCapsule else { return }
                    context.setFillColor(capsule.color.cgColor)
                    var rect = decorationRect(range, ascent: capsule.ascent, descent: capsule.descent)
                    let fragments = line.fragments.filter { NSIntersectionRange($0.range, range).length > 0 }
                    if let left = fragments.map({ $0.x - $0.capsuleLeft }).min(),
                        let right = fragments.map({ $0.x + $0.width + $0.capsuleRight }).max()
                    {
                        rect.origin.x = left
                        rect.size.width = max(0, right - left)
                    }
                    context.addPath(
                        CGPath(
                            roundedRect: rect, cornerWidth: capsule.radius, cornerHeight: capsule.radius, transform: nil
                        ))
                    context.fillPath()
                }
                drawLineContent(line, attributed: attributes, in: context)
                context.restoreGState()
            }
            for underline in item.paragraph.underlines {
                let rect = underline.rect.offsetBy(dx: item.origin.x, dy: item.origin.y)
                guard rect.intersects(clip) else { continue }
                context.setFillColor(underline.color.cgColor)
                context.fill(rect)
            }
        }
    }

    /// Paint shaped glyphs and their attachments in the line's baseline coordinates.
    static func drawLineContent(
        _ line: ShapedLine, attributed attributes: NSAttributedString, in context: CGContext,
        textColor: CGColor? = nil
    ) {
        ParagraphGlyphDrawing.draw(line, attributed: attributes, in: context, foregroundColor: textColor)
        attributes.enumerateAttribute(.kasumiImage, in: line.range) { value, range, _ in
            guard let image = value as? ImageAttachment else { return }
            let x = line.offset(forStringIndex: range.location)
            context.saveGState()
            context.translateBy(x: x, y: 0)
            image.draw(in: context)
            context.restoreGState()
        }
        attributes.enumerateAttribute(.kasumiMath, in: line.range) { value, range, _ in
            guard let math = value as? MathAttachment else { return }
            let x = line.offset(forStringIndex: range.location)
            context.saveGState()
            context.translateBy(x: x, y: 0)
            context.scaleBy(x: math.scale, y: math.scale)
            // Formula glyphs inherit the current document foreground.
            let color =
                attributes.attribute(.kasumiMathColor, at: range.location, effectiveRange: nil)
                as? PlatformColor ?? .black
            math.result.box.draw(in: context, color: textColor ?? color.cgColor)
            context.restoreGState()
        }
        attributes.enumerateAttribute(.kasumiDiagram, in: line.range) { value, range, _ in
            guard let diagram = value as? MermaidAttachment else { return }
            let x = line.offset(forStringIndex: range.location)
            context.saveGState()
            context.translateBy(x: x, y: 0)
            diagram.draw(in: context, labelColor: textColor)
            context.restoreGState()
        }
    }
}
