import Darwin
import Foundation
import Markdown

/// Evidence from the unmodified Markdown. Only the opener and closer need
/// container context. TeX between them can resemble arbitrary Markdown.
private struct ExtensionContext: MarkupWalker {
    let lineStarts: [Int]
    let source: [UInt8]
    var ranges: [Range<Int>] = []
    var scriptRanges: [Range<Int>] = []
    var contentStarts = Set<Int>()
    var containers: [Int: (lines: ClosedRange<Int>, quotes: Int)] = [:]
    // Innermost first, keyed by the source offset of a line-opening $$.
    var dollarItems: [Int: [SourceLocation]] = [:]
    var paragraphEnds: [Int: Int] = [:]
    var definitionCandidates = IndexSet()
    var tableRows: [Int: Int] = [:]
    var tableHeaders = IndexSet()
    var literalBlocks = IndexSet()
    var separatedContainers = IndexSet()
    var quotedTasks: [Int: (start: Int, checkbox: Checkbox)] = [:]

    mutating func visitParagraph(_ paragraph: Paragraph) {
        recordLines(paragraph)
        descendInto(paragraph)
    }

    mutating func visitHeading(_ heading: Heading) {
        recordLines(heading)
        descendInto(heading)
    }

    mutating func visitTable(_ table: Markdown.Table) {
        // GFM attributes any preceding paragraph to the table's source range.
        // The first body row, when present, follows the header and delimiter.
        if let last = table.range?.upperBound.line {
            let firstRow = table.body.range?.lowerBound.line ?? last + 1
            if firstRow >= 3 { tableHeaders.insert(firstRow - 2) }
            if firstRow <= last {
                for line in firstRow...last { tableRows[line] = last }
            }
        }
        recordLines(table)
        descendInto(table)
    }

    private mutating func recordLines(_ block: any Markup) {
        guard let range = block.range, let start = byteOffset(range.lowerBound) else { return }
        var ancestor = block.parent
        var container: ClosedRange<Int>?
        var items: [SourceLocation] = []
        var quotes = 0
        while let node = ancestor {
            if node is BlockQuote { quotes += 1 }
            if node is ListItem, let marker = node.range?.lowerBound { items.append(marker) }
            if container == nil, node is ListItem || node is BlockQuote, let span = node.range {
                container = span.lowerBound.line...span.upperBound.line
            }
            ancestor = node.parent
        }
        // Use byte offsets only on the first line. On lazy continuations cmark
        // reports columns relative to the first line's content indentation.
        for line in range.lowerBound.line...min(range.upperBound.line, lineStarts.count) {
            var pos = line == range.lowerBound.line ? start : lineStarts[line - 1]
            var remaining = pos == start ? 0 : quotes
            while pos < source.count {
                if source[pos] == 62, remaining > 0 {
                    remaining -= 1
                } else if source[pos] != 32 && source[pos] != 9 {
                    break
                }
                pos += 1
            }
            if !(block is Markdown.Table), range.lowerBound.line < range.upperBound.line {
                paragraphEnds[line] = range.upperBound.line
            }
            // cmark leaves the checkbox as text on tasks nested inside quotes.
            if pos == start, let item = block.parent as? ListItem, item.checkbox == nil,
                item.range?.lowerBound.line == line, pos + 3 < source.count,
                source[pos] == 91, source[pos + 2] == 93, [32, 88, 120].contains(source[pos + 1]),
                source[pos + 3] == 32 || source[pos + 3] == 9
            {
                pos += 4
                while pos < source.count, source[pos] == 32 || source[pos] == 9 { pos += 1 }
                quotedTasks[pos] = (start, source[start + 1] == 32 ? .unchecked : .checked)
            }
            if pos < source.count, source[pos] == 91 {
                // A definition can be indented by at most three spaces
                // beyond its container. Deeper lines are continuation text.
                let prefix = source[lineStarts[line - 1]..<pos]
                var indent = 0
                if block.parent is ListItem, let marker = items.first {
                    indent = itemContent(at: marker).column
                } else if let quote = prefix.lastIndex(of: 62) {
                    indent = quote - prefix.startIndex + 2
                }
                if position(after: prefix).column <= indent + 3 { definitionCandidates.insert(line) }
            }
            if pos < source.count, source[pos] == 36 || source[pos] == 92 {
                contentStarts.insert(pos)
                if !items.isEmpty, source[pos...].starts(with: [36, 36]) { dollarItems[pos] = items }
            }
            if let container { containers[line] = (container, quotes) }
        }
    }

    // Tab stops use absolute columns. A quote marker and its optional
    // following space can move between lines without changing list depth.
    private func position(after prefix: ArraySlice<UInt8>) -> (column: Int, quoteStart: Int) {
        var column = 0
        var quoteStart = 0
        for index in prefix.indices {
            column += prefix[index] == 9 ? 4 - column % 4 : 1
            if prefix[index] == 62 {
                quoteStart = column
                if index + 1 < prefix.endIndex, prefix[index + 1] == 32 || prefix[index + 1] == 9 {
                    quoteStart += 1
                }
            }
        }
        return (column, quoteStart)
    }

    private func itemContent(at marker: SourceLocation) -> (column: Int, quoteStart: Int) {
        guard let offset = byteOffset(marker) else { return (marker.column + 1, 0) }
        let start = position(after: source[lineStarts[marker.line - 1]..<offset])
        let width = MarkdownExtensions.listItemWidth(source[offset...], at: start.column)
        return (start.column + width, start.quoteStart)
    }

    // The body may parse as several blocks. Only use the container that
    // owns the opener, ignoring any container introduced by earlier TeX.
    func permitsDisplay(
        from opener: Int, to closer: Int, lines: ClosedRange<Int>, consumed: IndexSet
    ) -> Bool {
        let first = lines.lowerBound
        let last = lines.upperBound
        let outer = containers[first]
        if let outer, !consumed.contains(outer.lines.lowerBound), !outer.lines.contains(last) {
            // A lazy continuation of "1. text" may have just two spaces.
            // A TeX line like "- b" ends the preliminary list early. Accept
            // only an unbroken run with the same explicit indentation.
            let indent = source[lineStarts[first - 1]..<opener]
            guard outer.quotes == 0, first > outer.lines.lowerBound, !indent.isEmpty,
                indent.allSatisfy({ $0 == 32 || $0 == 9 }),
                (first + 1...last).allSatisfy({ line in
                    let end = line < lineStarts.count ? lineStarts[line] : source.count
                    let body = source[lineStarts[line - 1]..<end]
                    return body.starts(with: indent) && body.contains { ![9, 10, 13, 32].contains($0) }
                })
            else { return false }
        }
        // A bare closer can be a lazy continuation of a quote or list
        // introduced by TeX. Reject a new explicit container or a new
        // item/quote after a blank line.
        guard let inner = containers[last], inner.lines.lowerBound > first else { return true }
        let start = inner.lines.lowerBound
        let prefix = source[lineStarts[last - 1]..<closer]
        let quotes = prefix.prefix(while: { $0 == 32 || $0 == 9 || $0 == 62 }).count { $0 == 62 }
        guard start < last, quotes <= (outer?.quotes ?? 0),
            !separatedContainers.intersects(integersIn: (first + 1)...last)
        else { return false }

        // A bare $$ may open an equation in a later item. A lazy continuation
        // of a nested item can still be explicitly inside its parent. Compare
        // the actual source column with the outermost item entered since $$.
        if let item = dollarItems[closer]?.last(where: { $0.line > first }) {
            let delimiter = position(after: prefix)
            let content = itemContent(at: item)
            return delimiter.column - delimiter.quoteStart < content.column - content.quoteStart
        }
        return true
    }

    mutating func defaultVisit(_ markup: any Markup) {
        // Consecutive signs in TeX look like bullets. Keep numbered lists
        // with multiple items and blank-separated items or quotes as boundaries.
        if markup is ListItem || markup is BlockQuote || markup is OrderedList,
            let start = markup.range?.lowerBound.line, start > 1,
            (markup is OrderedList && markup.childCount > 1)
                || source[lineStarts[start - 2]..<lineStarts[start - 1]].allSatisfy({ [9, 10, 13, 32, 62].contains($0) })
        {
            separatedContainers.insert(start)
        }
        if markup.childCount > 0 { descendInto(markup) }
    }

    mutating func visitCodeBlock(_ codeBlock: CodeBlock) { recordBlock(codeBlock.range) }
    mutating func visitInlineCode(_ inlineCode: InlineCode) { record(inlineCode.range) }
    mutating func visitHTMLBlock(_ html: HTMLBlock) { recordBlock(html.range) }

    private mutating func recordBlock(_ range: SourceRange?) {
        if let range { literalBlocks.insert(integersIn: range.lowerBound.line...range.upperBound.line) }
        record(range)
    }

    mutating func visitInlineHTML(_ html: InlineHTML) { record(html.range) }
    mutating func visitImage(_ image: Markdown.Image) {
        if let range = offsets(image.range) { scriptRanges.append(range) }
        descendInto(image)
    }

    mutating func visitLink(_ link: Markdown.Link) {
        if let range = offsets(link.range) {
            let lastChild = link.childCount > 0 ? link.child(at: link.childCount - 1) : nil
            let labelEnd = lastChild.flatMap { offsets($0.range)?.upperBound } ?? range.lowerBound
            if labelEnd < range.upperBound { scriptRanges.append(labelEnd..<range.upperBound) }
        }
        descendInto(link)
    }

    private mutating func record(_ range: SourceRange?) {
        if let range = offsets(range) { ranges.append(range) }
    }

    private func offsets(_ range: SourceRange?) -> Range<Int>? {
        guard let range, let lower = byteOffset(range.lowerBound), let upper = byteOffset(range.upperBound)
        else { return nil }
        return lower..<upper
    }

    private func byteOffset(_ location: SourceLocation) -> Int? {
        guard location.line > 0, location.line <= lineStarts.count, location.column > 0 else { return nil }
        return min(source.count, lineStarts[location.line - 1] + location.column - 1)
    }
}

/// Find displays absorbed by Markdown syntax after masking TeX, which can
/// itself look like a list or an underline.
private struct DisplayBoundaries: MarkupWalker {
    let markerLines: [String: Int]
    let displays: IndexSet
    var before = IndexSet()
    var visible = IndexSet()
    var containers: [Int: SourceLocation] = [:]

    mutating func defaultVisit(_ node: any Markup) {
        if node is ListItem || node is BlockQuote, let range = node.range {
            let lines = range.lowerBound.line...range.upperBound.line
            for line in displays[displays.indexRange(in: lines)] {
                containers[line] = range.lowerBound
            }
        }
        if node.childCount > 0 { descendInto(node) }
    }

    mutating func visitParagraph(_ paragraph: Paragraph) {
        if let range = paragraph.range,
            displays.intersects(integersIn: range.lowerBound.line...range.upperBound.line)
        {
            descendInto(paragraph)
        }
    }

    mutating func visitText(_ text: Markdown.Text) {
        if let line = markerLines[text.string] { visible.insert(line) }
    }

    mutating func visitHeading(_ heading: Heading) {
        descendInto(heading)
        // Only separate an underline immediately after a display. If there
        // is a real title, the converter keeps its inline tree and level.
        guard heading.childCount > 0,
            let last = heading.child(at: heading.childCount - 1) as? Markdown.Text,
            let line = markerLines[last.string]
        else { return }
        before.insert(line + 1)
    }

    mutating func visitTable(_ table: Markdown.Table) {
        // cmark drops the preceding paragraph's source range and attributes
        // its lines to the table unless we separate the actual header.
        guard let range = table.range,
            displays.intersects(integersIn: range.lowerBound.line...range.upperBound.line)
        else { return }
        descendInto(table)
        let header = (table.body.range?.lowerBound.line ?? range.upperBound.line + 1) - 2
        // Protecting inline TeX can hide pipes and create a table which
        // wasn't present in the preliminary tree.
        if let body = table.body.range, let first = displays.integerGreaterThanOrEqualTo(body.lowerBound.line),
            first <= body.upperBound.line
        {
            before.insert(first)
        }
        if displays.contains(header) {
            before.insert(header + 1)
        } else if header > range.lowerBound.line, displays.intersects(integersIn: range.lowerBound.line..<header) {
            before.insert(header)
        }
    }
}

/// Protects math and script syntax before Markdown consumes their delimiters.
struct MarkdownExtensions {
    struct MathSource {
        let text: String
        let display: Bool
        let sourceLines: ClosedRange<Int>
    }
    private(set) var markdown: String
    private var separators = IndexSet()
    private var displayLines: [String: Int] = [:]
    private var protectedLines: [Substring]?
    let math: [String: MathSource]
    private let scripts: [String: InlineRun]
    let mathPrefix: String
    let definitionLabelsByLine: [Int: String]
    let definitionOrder: [String]
    private let lineOffsets: [(line: Int, offset: Int)]
    let hasMultilineMath: Bool
    var hasDisplayMath: Bool { !displayLines.isEmpty }
    let quotedTasks: [Int: Checkbox]

    /// Multiline expressions collapse to one line. A separator introduced
    /// at a Markdown boundary shares the next line's source number.
    func sourceLine(_ parsedLine: Int) -> Int {
        let line = separators.isEmpty ? parsedLine : parsedLine - separators.count(in: 1..<parsedLine)
        var low = 0
        var high = lineOffsets.count
        while low < high {
            let mid = (low + high) / 2
            if lineOffsets[mid].line < line { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? line : line + lineOffsets[low - 1].offset
    }

    /// Width of the list marker and its padding in columns. An empty item
    /// or more than four columns of whitespace contributes one padding column.
    static func listItemWidth<Bytes: Collection>(_ bytes: Bytes, at column: Int) -> Int where Bytes.Element == UInt8 {
        let digits = bytes.prefix(while: { (48...57).contains($0) })
        guard digits.endIndex < bytes.endIndex else { return 0 }
        let markerWidth = digits.count + 1
        var index = bytes.index(after: digits.endIndex)
        var padding = 0
        while index < bytes.endIndex, padding < 5 {
            if bytes[index] == 32 {
                padding += 1
            } else if bytes[index] == 9 {
                padding += 4 - (column + markerWidth + padding) % 4
            } else {
                break
            }
            bytes.formIndex(after: &index)
        }
        let hasContent = index < bytes.endIndex && bytes[index] != 10 && bytes[index] != 13
        return markerWidth + ((1...4).contains(padding) && hasContent ? padding : 1)
    }

    private static let defaultMathPrefix = "\u{E000}kasumi.math."
    private static let defaultInlinePattern = inlinePattern(prefix: defaultMathPrefix)
    private static let footnoteDefinition = try! NSRegularExpression(pattern: #"^ {0,3}\[\^([^\]]+)\]:[ \t]*(.*)$"#)
    private static let footnoteReference = try! NSRegularExpression(pattern: #"\[\^([^\]]+)\]"#)

    private static func inlinePattern(prefix: String) -> NSRegularExpression {
        let pattern = NSRegularExpression.escapedPattern(for: prefix) + #" ?[0-9]+\uE001|==([^\n=]+)=="#
        return try! NSRegularExpression(pattern: pattern)
    }

    private static func escaped<Bytes: RandomAccessCollection>(_ index: Int, in bytes: Bytes) -> Bool
    where Bytes.Index == Int, Bytes.Element == UInt8 {
        var before = index
        while before > 0, bytes[before - 1] == 92 { before -= 1 }
        return (index - before) % 2 == 1
    }

    /// One delimiter on each side, with nonempty content on the same line.
    /// A backslash can quote punctuation or a space. GFM handles doubled tildes.
    private static func scriptEnd<Bytes: RandomAccessCollection>(
        _ start: Int, in bytes: Bytes, before limit: Int
    ) -> Int? where Bytes.Index == Int, Bytes.Element == UInt8 {
        let delimiter = bytes[start]
        guard start + 2 < limit,
            !escaped(start, in: bytes),
            start == 0 || bytes[start - 1] != delimiter || escaped(start - 1, in: bytes),
            bytes[start + 1] != delimiter
        else { return nil }
        var end = start + 1
        while end < limit {
            switch bytes[end] {
            case 9, 10, 13, 32: return nil
            case 92 where end + 1 < limit:
                let next = bytes[end + 1]
                if next == 32 || isASCIIPunctuation(next) { end += 1 }
            case delimiter:
                return end + 1 == bytes.endIndex || bytes[end + 1] != delimiter ? end : nil
            default: break
            }
            end += 1
        }
        return nil
    }

    private static func isASCIIPunctuation(_ byte: UInt8) -> Bool {
        (33...47).contains(byte) || (58...64).contains(byte) || (91...96).contains(byte) || (123...126).contains(byte)
    }

    private static func scriptText(_ source: ArraySlice<UInt8>) -> String {
        guard source.contains(92) else { return String(decoding: source, as: UTF8.self) }
        var output: [UInt8] = []
        var cursor = source.startIndex
        while cursor < source.endIndex {
            if source[cursor] == 92, cursor + 1 < source.endIndex {
                let next = source[cursor + 1]
                if next == 32 {
                    // Pandoc's escaped space is nonbreaking.
                    output.append(contentsOf: [0xc2, 0xa0])
                    cursor += 2
                    continue
                }
                if isASCIIPunctuation(next) { cursor += 1 }
            }
            output.append(source[cursor])
            cursor += 1
        }
        return String(decoding: output, as: UTF8.self)
    }

    init(source: String) {
        // Delimiters are ASCII bytes. Grapheme-aware substring searches over a
        // long CJK document can cost more than the parse they are meant to skip.
        @inline(__always) func markers(in bytes: UnsafeBufferPointer<UInt8>)
            -> (extensions: Bool, footnotes: Bool, privateUse: Bool)
        {
            guard let start = bytes.baseAddress else { return (false, false, false) }
            let hasDollar = memchr(start, 36, bytes.count) != nil
            let privateUse = memchr(start, 0xee, bytes.count) != nil
            // libc's byte search skips the delimiter loop for ordinary prose.
            // Only a caret can require footnote setup after finding math.
            if memchr(start, 94, bytes.count) == nil,
                hasDollar || (memchr(start, 92, bytes.count) == nil && memchr(start, 126, bytes.count) == nil)
            {
                return (hasDollar, false, privateUse)
            }
            var previous: UInt8 = 0
            var result = (extensions: hasDollar, footnotes: false, privateUse: privateUse)
            for index in bytes.indices {
                let byte = bytes[index]
                switch byte {
                case 40, 91:
                    if previous == 92 { result.extensions = true }
                case 94 where previous == 91:
                    result.footnotes = true
                    result.extensions = true
                case 94, 126:
                    if !result.extensions, Self.scriptEnd(index, in: bytes, before: bytes.count) != nil {
                        result.extensions = true
                    }
                default: break
                }
                previous = byte
            }
            return result
        }
        let found =
            source.utf8.withContiguousStorageIfAvailable { markers(in: $0) }
            ?? Array(source.utf8).withUnsafeBufferPointer { markers(in: $0) }
        let hasFootnotes = found.footnotes
        if !found.extensions {
            markdown = source
            math = [:]
            scripts = [:]
            var prefix = Self.defaultMathPrefix
            if found.privateUse {
                while source.contains(prefix) { prefix += "." }
            }
            mathPrefix = prefix
            definitionLabelsByLine = [:]
            definitionOrder = []
            lineOffsets = []
            hasMultilineMath = false
            quotedTasks = [:]
            return
        }
        let initial = Markdown.Document(parsing: source)
        var codeLines: Set<Int> = []
        func gatherCodeLines(_ node: any Markup) {
            if node is CodeBlock, let range = node.range {
                codeLines.formUnion(range.lowerBound.line...range.upperBound.line)
            } else {
                node.children.forEach(gatherCodeLines)
            }
        }
        if hasFootnotes { gatherCodeLines(initial) }
        var lines = hasFootnotes ? source.components(separatedBy: "\n") : []
        var labels: [Int: String] = [:]
        var order: [String] = []
        var active: String?
        for index in lines.indices {
            let line = lines[index]
            if let label = active, line.hasPrefix("    ") || line.hasPrefix("\t") {
                lines[index] = String(line.dropFirst(line.hasPrefix("\t") ? 1 : 4))
                labels[index + 1] = label
                continue
            }
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            active = nil
            guard !codeLines.contains(index + 1) else { continue }
            let ns = line as NSString
            if let match = Self.footnoteDefinition.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
            {
                let label = ns.substring(with: match.range(at: 1))
                labels[index + 1] = label
                if !order.contains(label) { order.append(label) }
                active = label
                lines[index] = ns.substring(with: match.range(at: 2))
            }
        }
        definitionLabelsByLine = labels
        definitionOrder = order
        let prepared = hasFootnotes ? lines.joined(separator: "\n") : source
        let bytes = Array(prepared.utf8)
        var lineStarts = [0]
        for (index, byte) in bytes.enumerated() {
            if byte == 10 || (byte == 13 && (index + 1 == bytes.count || bytes[index + 1] != 10)) {
                lineStarts.append(index + 1)
            }
        }
        var context = ExtensionContext(lineStarts: lineStarts, source: bytes)
        context.visit(labels.isEmpty ? initial : Markdown.Document(parsing: prepared))
        var excluded = context.ranges
        excluded.sort { $0.lowerBound < $1.lowerBound }
        let scriptExcluded = context.scriptRanges.sorted { $0.lowerBound < $1.lowerBound }
        var prefix = Self.defaultMathPrefix
        if found.privateUse {
            while prepared.contains(prefix) { prefix += "." }
        }
        mathPrefix = prefix
        var tokens: [String: MathSource] = [:]
        var scriptTokens: [String: InlineRun] = [:]
        var output: [UInt8] = []
        var cursor = 0
        var copied = 0
        var exclusion = 0
        var scriptExclusion = 0
        var offsets: [(line: Int, offset: Int)] = []
        var tasks: [Int: Checkbox] = [:]
        var consumed = IndexSet()

        // A table can absorb a second table with an intervening display.
        // Its delimiter row then looks like an ordinary row to GFM.
        func startsTable(at line: Int) -> Bool {
            if context.tableHeaders.contains(line) { return true }
            guard line < lineStarts.count, context.tableRows[line] != nil else { return false }
            let end = line + 1 < lineStarts.count ? lineStarts[line + 1] : bytes.count
            let delimiter = bytes[lineStarts[line]..<end]
            return delimiter.contains(124) && delimiter.contains(45)
                && delimiter.allSatisfy { whitespace($0) || [45, 58, 62, 124].contains($0) }
        }

        // A reference label can itself contain emphasis. Look at its
        // source before the inline parser divides it into separate nodes.
        func startsDefinition(at line: Int) -> Bool {
            guard context.definitionCandidates.contains(line) else { return false }
            let end = line < lineStarts.count ? lineStarts[line] : bytes.count
            let body = bytes[lineStarts[line - 1]..<end].drop { whitespace($0) || $0 == 62 }
            guard body.first == 91 else { return false }
            // A CommonMark label can span lines and contain escaped brackets.
            // Bound the scan by the maximum UTF-8 size of 999 characters.
            let start = body.startIndex + 1
            for index in start..<min(bytes.count, start + 4 * 999 + 1) {
                if bytes[index] == 91, !Self.escaped(index, in: bytes) { return false }
                if bytes[index] == 93, !Self.escaped(index, in: bytes) {
                    return index + 1 < bytes.count && bytes[index + 1] == 58
                }
            }
            return false
        }

        func separate(before sourceLine: Int, at line: Int) {
            let start = lineStarts[sourceLine - 1]
            output.append(contentsOf: bytes[copied..<start])
            copied = start
            let prefix = bytes[start...].prefix { $0 == 32 || $0 == 9 || $0 == 62 }
            if let quote = prefix.lastIndex(of: 62) { output.append(contentsOf: prefix[...quote]) }
            output.append(bytes[start - 1])
            offsets.append((line, sourceLine - line - 1))
        }

        func insertMarker(endingAt finish: Int, displayLine: Int? = nil) -> String {
            // A space keeps a standalone marker from becoming the destination
            // of a reference definition on the preceding line.
            let separator = displayLine == nil ? "" : " "
            let marker = prefix + separator + String(tokens.count + scriptTokens.count) + "\u{E001}"
            var start = cursor
            if let displayLine, let task = context.quotedTasks[cursor] {
                start = task.start
                tasks[displayLine] = task.checkbox
            }
            output.append(contentsOf: bytes[copied..<start])
            output.append(contentsOf: marker.utf8)
            cursor = finish
            copied = finish
            return marker
        }
        func whitespace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 || byte == 13 }
        func lineBreak(_ byte: UInt8) -> Bool { byte == 10 || byte == 13 }
        // `$31（$ra）` and `$t1,20($s2)` name registers or variables. A second
        // dollar between an opening bracket or comma and a letter starts another.
        func opensName(_ index: Int) -> Bool {
            guard index + 1 < bytes.count, (65...90).contains(bytes[index + 1] & 0xDF) else { return false }
            let before = bytes[..<index]
            return ["(", "[", "{", ",", "（", "，", "、"].contains { before.suffix($0.utf8.count).elementsEqual($0.utf8) }
        }
        func lineNumber(at offset: Int) -> Int {
            var lower = 0
            var upper = lineStarts.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if lineStarts[middle] <= offset { lower = middle + 1 } else { upper = middle }
            }
            return lower
        }
        // `\[` is also CommonMark's escaped bracket. Only container prefixes
        // can precede a display; let Markdown identify actual list markers.
        func opensLine(_ index: Int) -> Bool {
            if context.contentStarts.contains(index) { return true }
            var before = index
            while before > 0, index - before < 3, bytes[before - 1] == 32 { before -= 1 }
            return before == 0 || lineBreak(bytes[before - 1])
        }
        func closesLine(_ index: Int) -> Bool {
            var after = index
            while after < bytes.count && (bytes[after] == 32 || bytes[after] == 9) { after += 1 }
            return after == bytes.count || lineBreak(bytes[after])
        }
        var lastTableEnd = 0
        while cursor < bytes.count {
            while exclusion < excluded.count && excluded[exclusion].upperBound <= cursor { exclusion += 1 }
            if exclusion < excluded.count && excluded[exclusion].contains(cursor) {
                cursor = excluded[exclusion].upperBound
                continue
            }
            if bytes[cursor] == 126 || bytes[cursor] == 94 {
                while scriptExclusion < scriptExcluded.count && scriptExcluded[scriptExclusion].upperBound <= cursor {
                    scriptExclusion += 1
                }
                let nextLiteral = exclusion < excluded.count ? excluded[exclusion].lowerBound : bytes.count
                let nextDestination =
                    scriptExclusion < scriptExcluded.count
                    ? scriptExcluded[scriptExclusion].lowerBound : bytes.count
                if cursor == 0 || bytes[cursor - 1] != 91 || bytes[cursor] != 94,
                    let end = Self.scriptEnd(cursor, in: bytes, before: min(nextLiteral, nextDestination))
                {
                    let trait: InlineRun.Trait = bytes[cursor] == 126 ? .subscript : .superscript
                    let text = Self.scriptText(bytes[(cursor + 1)..<end])
                    let marker = insertMarker(endingAt: end + 1)
                    scriptTokens[marker] = InlineRun(text, traits: [trait])
                    continue
                }
            }
            // Literal ranges protect openers. Inside math, e.g. x<y>z, the
            // preliminary parser's inline HTML and code are part of the TeX.
            let display: Bool
            let contentStart: Int
            let closing: Int?
            let width: Int
            if bytes[cursor] == 36, !Self.escaped(cursor, in: bytes) {
                let delimiter = cursor + 1 < bytes.count && bytes[cursor + 1] == 36 ? 2 : 1
                contentStart = cursor + delimiter
                guard contentStart < bytes.count, delimiter == 2 || !whitespace(bytes[contentStart]) else {
                    cursor += delimiter
                    continue
                }
                var end = contentStart
                var found: Int?
                while end < bytes.count {
                    if delimiter == 1 && lineBreak(bytes[end]) { break }
                    if bytes[end] == 36 && !Self.escaped(end, in: bytes) {
                        guard delimiter == 2 else {
                            if end > contentStart && !whitespace(bytes[end - 1])
                                && !(end + 1 < bytes.count && (48...57).contains(bytes[end + 1]))
                                && !opensName(end)
                            {
                                found = end
                            }
                            break
                        }
                        if end + 1 < bytes.count && bytes[end + 1] == 36 {
                            found = end
                            break
                        }
                    }
                    end += 1
                }
                display = delimiter == 2 && opensLine(cursor) && found.map { closesLine($0 + 2) } == true
                closing = found
                width = delimiter
            } else if bytes[cursor] == 92, cursor + 1 < bytes.count, bytes[cursor + 1] == 40 || bytes[cursor + 1] == 91,
                !Self.escaped(cursor, in: bytes)
            {
                display = bytes[cursor + 1] == 91
                guard !display || opensLine(cursor) else {
                    cursor += 2
                    continue
                }
                contentStart = cursor + 2
                let close: UInt8 = display ? 93 : 41
                var end = contentStart
                var found: Int?
                while end + 1 < bytes.count {
                    if !display && lineBreak(bytes[end]) { break }
                    if bytes[end] == 92 {
                        if display, bytes[end + 1] == 91, opensLine(end) { break }
                        if bytes[end + 1] == close {
                            if end > contentStart && (!display || closesLine(end + 2)) { found = end }
                            break
                        }
                        end += 2
                        continue
                    }
                    end += 1
                }
                closing = found
                width = 2
            } else {
                cursor += 1
                continue
            }
            guard let closing else {
                cursor += width
                continue
            }
            let finish = closing + width
            let lowerLine = lineNumber(at: cursor)
            let upperLine = lineNumber(at: finish)
            if upperLine > lowerLine {
                let inBounds =
                    display
                    ? context.permitsDisplay(from: cursor, to: closing, lines: lowerLine...upperLine, consumed: consumed)
                    : upperLine <= (context.paragraphEnds[lowerLine] ?? lowerLine)
                guard inBounds,
                    !context.literalBlocks.contains(upperLine),
                    labels[lowerLine] == labels[upperLine],
                    !(width == 2 && bytes[cursor] == 36 && opensLine(closing) && !closesLine(finish))
                else {
                    cursor += width
                    continue
                }
                consumed.insert(integersIn: (lowerLine + 1)...upperLine)
            }
            var line = lowerLine - (offsets.last?.offset ?? 0)
            if display, lowerLine > lastTableEnd, let end = context.tableRows[lowerLine] {
                // GFM accepts even pipe-free lines as rows. End the table
                // once, before the first display in its original body.
                separate(before: lowerLine, at: line)
                lastTableEnd = end
                line += 1
            }
            let marker = insertMarker(endingAt: finish, displayLine: display ? lowerLine : nil)
            if upperLine > lowerLine { offsets.append((line, upperLine - line)) }
            if display { displayLines[marker] = line }
            if display, upperLine < lineStarts.count,
                startsTable(at: upperLine + 1) || startsDefinition(at: upperLine + 1)
            {
                lastTableEnd = upperLine
                separate(before: upperLine + 1, at: line + 1)
                cursor = copied
            }
            tokens[marker] = MathSource(
                text: String(decoding: bytes[contentStart..<closing], as: UTF8.self), display: display,
                sourceLines: lowerLine...upperLine)
        }
        output.append(contentsOf: bytes[copied...])
        markdown = String(decoding: output, as: UTF8.self)
        math = tokens
        scripts = scriptTokens
        lineOffsets = offsets
        hasMultilineMath = !consumed.isEmpty
        quotedTasks = tasks
    }

    mutating func parse() -> Markdown.Document {
        let tree = Markdown.Document(parsing: markdown)
        guard hasDisplayMath else { return tree }
        var boundaries = DisplayBoundaries(markerLines: displayLines, displays: IndexSet(displayLines.values))
        boundaries.visit(tree)
        // A multiline reference definition has no node in the tree. Link
        // titles likewise hide their contents from the inline converter.
        // Interrupt those constructs only when a marker actually disappeared.
        let missing = boundaries.displays.subtracting(boundaries.visible)
        boundaries.before.formUnion(missing)
        guard !boundaries.before.isEmpty else { return tree }

        let lines = sourceLines
        // After a paragraph break a lazy continuation can escape its item,
        // and an over-indented one can become code. Give the marker the
        // explicit continuation prefix of its innermost container.
        func continuation(at line: Int) -> String {
            guard let start = boundaries.containers[line] else { return "" }
            let source = lines[start.line - 1]
            let prefix = source.prefix(start.column - 1)
            var result = String(prefix.map { $0 == ">" || $0 == "\t" ? $0 : " " })
            let marker = source.dropFirst(prefix.count)
            if marker.first == ">" { return result + "> " }
            let width = marker.prefix(while: { $0.isNumber }).count + 1
            let padding = marker.dropFirst(width).prefix { $0 == " " || $0 == "\t" }
            result += String(repeating: " ", count: width)
            result += (1...4).contains(padding.count) ? String(padding) : " "
            return result
        }

        var result: [Substring] = []
        for (index, original) in lines.enumerated() {
            var line = original
            if missing.contains(index + 1) {
                let text = line.drop { $0 == " " || $0 == "\t" || $0 == ">" }
                line = Substring(continuation(at: index + 1) + text)
            }
            if boundaries.before.contains(index + 1) {
                let prefix = line.prefix { $0 == " " || $0 == "\t" || $0 == ">" }
                separators.insert(result.count + 1)
                result.append(prefix.lastIndex(of: ">").map { prefix[...$0] } ?? "")
            }
            result.append(line)
        }
        markdown = result.joined(separator: "\n")
        return Markdown.Document(parsing: markdown)
    }

    private var sourceLines: [Substring] {
        markdown.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }
    }

    /// Only unwrap spans whose delimiters straddle a display. All other
    /// children retain their original Markdown interpretation, including
    /// reference links resolved elsewhere in the document.
    mutating func separatingInlineSpans(in paragraph: any Markup, quoteDepth: Int) -> any Markup {
        guard hasDisplayMath, let start = paragraph.range?.lowerBound else { return paragraph }
        func crossesDisplay(_ child: any Markup) -> Bool {
            // GFM strikethrough can report only its first line as its range.
            guard child is Strong || child is Emphasis || child is Strikethrough || child is Markdown.Link
                || child is Markdown.Image
            else { return false }
            return (child as? InlineMarkup)?.plainText.contains(mathPrefix + " ") == true
        }
        guard paragraph.children.contains(where: crossesDisplay) else { return paragraph }
        if protectedLines == nil { protectedLines = sourceLines }
        guard let lines = protectedLines else { return paragraph }

        // cmark omits leading reference definitions when counting inline
        // lines. Anchor relative positions to the marker in the source.
        func lineShift(in node: any Markup) -> Int? {
            if let text = node as? Markdown.Text, let line = text.range?.lowerBound.line,
                displayLines[text.string] != nil, let end = paragraph.range?.upperBound.line,
                line > 0, line <= end, end <= lines.count,
                let actual = (line...end).first(where: { lines[$0 - 1].contains(text.string) })
            {
                return actual - line
            }
            for child in node.children {
                if let shift = lineShift(in: child) { return shift }
            }
            return nil
        }
        let shift = lineShift(in: paragraph) ?? 0

        // cmark measures inline columns from the first line's content
        // column even when a continuation is indented differently.
        func content(_ line: Int) -> Substring.UTF8View {
            let raw = lines[line - 1].utf8
            if line == start.line { return raw.dropFirst(start.column - 1) }
            var quotes = quoteDepth
            return raw.drop { byte in
                if byte == 62, quotes > 0 {
                    quotes -= 1
                    return true
                }
                return byte == 32 || byte == 9
            }
        }

        // Link destinations can span lines. cmark counts their normalized
        // newlines as bytes in the label's final column.
        func spelling(at location: SourceLocation, length: Int) -> String {
            var line = location.line + shift
            guard line > 0, line <= lines.count else { return "" }
            let offset = max(0, location.column - start.column)
            var bytes = Array(content(line).dropFirst(offset).prefix(length))
            while bytes.count < length, line < lines.count {
                bytes.append(10)
                line += 1
                bytes.append(contentsOf: content(line).prefix(length - bytes.count))
            }
            return String(decoding: bytes, as: UTF8.self)
        }

        var result: [InlineMarkup] = []
        func append(_ child: any Markup) {
            guard crossesDisplay(child), let range = child.range else {
                if let inline = child as? InlineMarkup { result.append(inline) }
                return
            }
            let opening: String
            let closing: String
            if child is Markdown.Link || child is Markdown.Image {
                opening = child is Markdown.Image ? "![" : "["
                let end = range.upperBound
                // A final soft break has no range. In that case the closing
                // bracket starts the next line.
                var labelEnd = child.children.compactMap { $0.range?.upperBound }.last ?? end
                if labelEnd.line < end.line {
                    labelEnd = end
                    labelEnd.column = start.column
                }
                let literal = spelling(at: labelEnd, length: max(0, end.column - labelEnd.column))
                closing = literal.hasPrefix("]") ? literal : "]"
            } else {
                let literal = spelling(at: range.lowerBound, length: 2)
                if child is Strikethrough {
                    opening = literal.hasPrefix("~~") ? "~~" : "~"
                } else {
                    opening = String(repeating: literal.hasPrefix("_") ? "_" : "*", count: child is Strong ? 2 : 1)
                }
                closing = opening
            }
            result.append(Markdown.Text(opening))
            for nested in child.children { append(nested) }
            for (index, part) in closing.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if index > 0 { result.append(SoftBreak()) }
                if !part.isEmpty { result.append(Markdown.Text(String(part))) }
            }
        }
        for child in paragraph.children { append(child) }
        return Paragraph(result)
    }

    /// Replace math placeholders with their TeX source, leaving every other character literal.
    func expandingMath(_ text: String) -> String {
        guard !math.isEmpty, text.contains(mathPrefix) else { return text }
        var result = ""
        var remaining = text[...]
        while let start = remaining.range(of: mathPrefix) {
            result += remaining[..<start.lowerBound]
            if let end = remaining[start.upperBound...].firstIndex(of: "\u{E001}"),
                let source = math[String(remaining[start.lowerBound...end])]
            {
                result += source.text
                remaining = remaining[remaining.index(after: end)...]
            } else {
                result += remaining[start]
                remaining = remaining[start.upperBound...]
            }
        }
        return result + remaining
    }

    func textRuns(_ text: String, traits: Set<InlineRun.Trait>, destination: String?) -> [InlineRun] {
        // Ordinary prose needs neither the marker regex nor two generic UTF-8
        // walks. Check both ASCII '=' and the private-use marker's leading byte
        // together, using direct buffer access when String can provide it.
        let hasMarkers =
            text.utf8.withContiguousStorageIfAvailable { bytes in
                for byte in bytes where byte == 0xee || byte == 61 { return true }
                return false
            } ?? text.utf8.contains(where: { $0 == 0xee || $0 == 61 })
        guard hasMarkers else {
            return text.isEmpty ? [] : [InlineRun(text, traits: traits, destination: destination)]
        }
        let regex =
            mathPrefix == Self.defaultMathPrefix ? Self.defaultInlinePattern : Self.inlinePattern(prefix: mathPrefix)
        let ns = text as NSString
        var cursor = 0
        var result: [InlineRun] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > cursor {
                result.append(
                    InlineRun(
                        ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)),
                        traits: traits, destination: destination))
            }
            let value = ns.substring(with: match.range)
            if let math = math[value] {
                result.append(InlineRun(math.text, traits: traits.union([.math]), destination: destination))
            } else if let script = scripts[value] {
                result.append(InlineRun(script.text, traits: traits.union(script.traits), destination: destination))
            } else if match.range(at: 1).location != NSNotFound {
                result.append(
                    contentsOf: textRuns(
                        ns.substring(with: match.range(at: 1)), traits: traits.union([.highlight]),
                        destination: destination))
            } else {
                result.append(InlineRun(value, traits: traits, destination: destination))
            }
            cursor = NSMaxRange(match.range)
        }
        if cursor < ns.length {
            result.append(InlineRun(ns.substring(from: cursor), traits: traits, destination: destination))
        }
        return result
    }

    func resolveFootnotes(in blocks: inout [DocumentBlock]) {
        let labels = Set(definitionOrder)
        guard !definitionOrder.isEmpty else { return }
        let regex = Self.footnoteReference
        var referenced: [String] = []
        func annotate(_ runs: [InlineRun]) -> [InlineRun] {
            runs.flatMap { run -> [InlineRun] in
                guard !run.traits.contains(.code), !run.traits.contains(.math), !run.traits.contains(.image) else {
                    return [run]
                }
                let ns = run.text as NSString
                var cursor = 0
                var result: [InlineRun] = []
                for match in regex.matches(in: run.text, range: NSRange(location: 0, length: ns.length)) {
                    let label = ns.substring(with: match.range(at: 1))
                    guard labels.contains(label) else { continue }
                    if match.range.location > cursor {
                        result.append(
                            InlineRun(
                                ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)),
                                traits: run.traits, destination: run.destination))
                    }
                    var mark = InlineRun(label, traits: run.traits.union([.footnote]), destination: "#fn-" + label)
                    mark.footnoteLabel = label
                    result.append(mark)
                    if !referenced.contains(label) { referenced.append(label) }
                    cursor = NSMaxRange(match.range)
                }
                if cursor < ns.length {
                    result.append(
                        InlineRun(ns.substring(from: cursor), traits: run.traits, destination: run.destination))
                }
                return result
            }
        }
        for index in blocks.indices where ![.code, .diagram, .math, .image].contains(blocks[index].kind) {
            blocks[index].runs = annotate(blocks[index].runs)
            for row in blocks[index].rows.indices {
                for cell in blocks[index].rows[row].indices {
                    blocks[index].rows[row][cell] = annotate(blocks[index].rows[row][cell])
                }
            }
        }
        let ordered = referenced + definitionOrder.filter { !referenced.contains($0) }
        let display = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element, String($0.offset + 1)) })
        for index in blocks.indices {
            if let label = blocks[index].footnoteLabel { blocks[index].footnoteDisplay = display[label] }
            func fill(_ runs: [InlineRun]) -> [InlineRun] {
                runs.map { run in
                    var result = run
                    if let label = run.footnoteLabel { result.footnoteDisplay = display[label] }
                    return result
                }
            }
            blocks[index].runs = fill(blocks[index].runs)
            for row in blocks[index].rows.indices {
                for cell in blocks[index].rows[row].indices {
                    blocks[index].rows[row][cell] = fill(blocks[index].rows[row][cell])
                }
            }
        }
    }
}
