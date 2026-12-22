import Foundation
import Markdown

struct InlineRun: Equatable, Sendable {
    enum Trait: String, Sendable {
        case strong, emphasis, code, strikethrough, link, math, highlight, footnote, image
        case `subscript`, superscript, underline
    }
    var text: String
    var traits: Set<Trait> = []
    var destination: String?
    var imageSource: String?
    /// Source lines of an image that shares them with nothing else.
    var imageLines: ClosedRange<Int>? = nil
    var imageWidth: Double?
    var imageHeight: Double?
    var footnoteLabel: String?
    var footnoteDisplay: String?
    init(_ text: String, traits: Set<Trait> = [], destination: String? = nil) {
        self.text = text
        self.traits = traits
        self.destination = destination
    }
}

struct DocumentBlock: Identifiable, Sendable {
    enum ListSpacing: Sendable { case tight, loose }

    enum Kind: String, Sendable { case paragraph, heading, quote, code, rule, table, image, math, diagram }

    struct Container: Sendable {
        enum Kind: Sendable { case quote, list, item(marker: String, sourceIndent: Int) }
        let parent: Int?
        let kind: Kind
        /// Index of the first block parsed inside this container, or of the next block if it has none.
        let firstBlock: Int
    }

    let id: Int
    var kind: Kind
    var runs: [InlineRun]
    var alignment: ParagraphAlignment?
    var level: Int = 0
    var prefix = ""
    /// How this block follows the previous one inside a list; nil if it starts a list or is outside one.
    var listSpacing: ListSpacing? = nil
    /// Index of the innermost container in ParsedDocument.containers.
    var containerID: Int? = nil
    var language: String?
    var syntaxTokens: [CodeSyntax.Token] = []
    var codeSource: String?
    var rows: [[[InlineRun]]] = []
    var alignments: [String] = []
    var destination: String?
    var sourceLines: ClosedRange<Int>?
    var footnoteLabel: String?
    var footnoteDisplay: String?
    var text: String { runs.map(\.text).joined() }
}

struct ParsedDocument: Sendable {
    var blocks: [DocumentBlock]
    let containers: [DocumentBlock.Container]
    /// Directory against which relative resources in this document resolve.
    var baseURL: URL? = nil
    let languageAnalysis: DocumentLanguageAnalysis
    init(
        blocks: [DocumentBlock], containers: [DocumentBlock.Container] = [], baseURL: URL? = nil,
        declaredLanguage: String? = nil
    ) {
        self.blocks = blocks
        self.containers = containers
        self.baseURL = baseURL
        languageAnalysis = DocumentLanguageAnalysis.analyze(blocks, declaredLanguage: declaredLanguage)
    }
    var headings: [DocumentBlock] { blocks.filter { $0.kind == .heading } }
}

enum DocumentParser {
    static func parse(
        _ source: String, plainText: Bool = false, keepLineBreaks: Bool = false, baseURL: URL? = nil,
        plainTextOptions: PlainTextOptions = PlainTextOptions()
    ) -> ParsedDocument {
        if plainText && !plainTextOptions.parseAsMarkdown {
            return PlainTextParser.parse(source, options: plainTextOptions, baseURL: baseURL)
        }
        let frontMatter = DocumentFrontMatter.extract(source)
        var extensions = MarkdownExtensions(source: frontMatter.markdown)
        let hasDisplayMath = extensions.hasDisplayMath
        let ast = extensions.parse()
        var blocks: [DocumentBlock] = []
        var htmlContext = HTMLFragment.Context()
        var containers: [DocumentBlock.Container] = []
        var containerID: Int?
        func withContainer(_ kind: DocumentBlock.Container.Kind, _ body: () -> Void) {
            let parent = containerID
            containerID = containers.count
            containers.append(.init(parent: parent, kind: kind, firstBlock: blocks.count))
            body()
            containerID = parent
        }

        // The exported number (or checkbox) isn't necessarily the source list
        // marker. Read its actual width and padding for multiline math only.
        let bytes = extensions.markdown.utf8
        var itemLine = 1
        var itemLineStart = bytes.startIndex
        func sourceIndent(for item: ListItem) -> Int {
            guard extensions.hasMultilineMath, let start = item.range?.lowerBound else { return 0 }
            while itemLine < start.line {
                guard let newline = bytes[itemLineStart...].firstIndex(where: { $0 == 10 || $0 == 13 }) else { return 0 }
                itemLineStart = bytes.index(after: newline)
                if bytes[newline] == 13, itemLineStart < bytes.endIndex, bytes[itemLineStart] == 10 {
                    bytes.formIndex(after: &itemLineStart)
                }
                itemLine += 1
            }
            guard let marker = bytes.index(itemLineStart, offsetBy: start.column - 1, limitedBy: bytes.endIndex),
                marker < bytes.endIndex
            else { return 0 }
            // Count the item's own leading indent, not the surrounding quote
            // or ancestor list padding already accounted for in the path.
            var column = 0
            var parentColumn = 0
            var afterQuoteMarker = false
            for byte in bytes[itemLineStart..<marker] {
                column += byte == 9 ? 4 - column % 4 : 1
                if afterQuoteMarker, byte == 32 || byte == 9 { parentColumn += 1 }
                afterQuoteMarker = byte == 62
                if afterQuoteMarker { parentColumn = column }
            }
            var parent = containerID
            while let id = parent {
                if case .quote = containers[id].kind { break }
                if case .item(_, let indent) = containers[id].kind { parentColumn += indent }
                parent = containers[id].parent
            }
            let leadingIndent = max(0, column - parentColumn)
            return leadingIndent + MarkdownExtensions.listItemWidth(bytes[marker...], at: column)
        }
        lazy var lineStarts: [String.Index] = {
            var starts = [bytes.startIndex]
            var index = bytes.startIndex
            while index < bytes.endIndex {
                let byte = bytes[index]
                bytes.formIndex(after: &index)
                if byte == 10 || byte == 13 && (index == bytes.endIndex || bytes[index] != 10) { starts.append(index) }
            }
            return starts
        }()
        func followsBlankLine(_ node: any Markup, quoteDepth: Int) -> Bool {
            guard let line = node.range?.lowerBound.line, line > 1, line <= lineStarts.count else { return false }
            var quotes = quoteDepth
            return bytes[lineStarts[line - 2]..<lineStarts[line - 1]].allSatisfy { byte in
                if byte == 62 { quotes -= 1 }
                return byte == 62 ? quotes >= 0 : [9, 10, 13, 32].contains(byte)
            }
        }
        // One blank line between items makes the whole list loose, as in CommonMark.
        func walkItems(of list: any Markup, quoteDepth: Int, listDepth: Int, marker: (Int) -> String) {
            let isTight = !list.children.dropFirst().contains { followsBlankLine($0, quoteDepth: quoteDepth) }
            for (index, item) in list.children.enumerated() {
                let first = blocks.count
                walk(item, quoteDepth: quoteDepth, listDepth: listDepth + 1, prefix: marker(index))
                if index > 0, first < blocks.count { blocks[first].listSpacing = isTight ? .tight : .loose }
            }
        }
        func append(
            _ node: any Markup, kind: DocumentBlock.Kind, runs: [InlineRun], level: Int = 0, prefix: String = "",
            language: String? = nil, alignment: ParagraphAlignment? = nil, lines: ClosedRange<Int>? = nil
        ) {
            var block = DocumentBlock(
                id: blocks.count, kind: kind, runs: runs, alignment: alignment, level: level, prefix: prefix,
                containerID: containerID, language: language)
            block.sourceLines =
                lines
                ?? node.range.map {
                    extensions.sourceLine($0.lowerBound.line)...(extensions.sourceLine($0.upperBound.line + 1) - 1)
                }
            if let first = block.sourceLines?.lowerBound {
                block.footnoteLabel = extensions.definitionLabelsByLine[first]
            }
            if extensions.hasMultilineMath, let containerID {
                for index in runs.indices where kind == .math || runs[index].traits.contains(.math) {
                    let source = runs[index].text
                    if let firstBreak = source.firstIndex(where: \.isNewline) {
                        block.runs[index].text = mathSource(
                            source, firstBreak: firstBreak, in: containers, at: containerID)
                    }
                }
            }
            blocks.append(block)
        }
        func blockRuns(_ node: any Markup) -> (runs: [InlineRun], alignment: ParagraphAlignment?) {
            guard htmlContext.needsInlineTracking else {
                return (inline(node, extensions: extensions, keepLineBreaks: keepLineBreaks), nil)
            }
            let alignment = htmlContext.alignment
            let beganHidden = htmlContext.isHidden
            var context = HTMLFragment.InlineContext(blockContext: htmlContext)
            let runs = inlineChildren(node, context: &context, extensions: extensions, keepLineBreaks: keepLineBreaks)
            if let updated = context.blockContext { htmlContext = updated }
            return (runs, beganHidden ? htmlContext.alignment : alignment)
        }
        func walk(_ node: any Markup, quoteDepth: Int = 0, listDepth: Int = 0, prefix: String = "") {
            if htmlContext.isHidden, !(node is HTMLBlock), node.childCount == 0 || node is Markdown.Table {
                return
            }
            switch node {
            case is Paragraph, is Heading:
                let beganHidden = htmlContext.isHidden
                let content = extensions.separatingInlineSpans(in: node, quoteDepth: quoteDepth)
                let (runs, alignment) = blockRuns(content)
                if runs.isEmpty, !beganHidden, let heading = node as? Heading {
                    append(node, kind: .heading, runs: [], level: heading.level, alignment: alignment)
                }
                var start = 0
                var first = node.range.map { extensions.sourceLine($0.lowerBound.line) }
                func prose(until end: Int, before nextLine: Int?) {
                    guard start < end else { return }
                    let segment = start == 0 && end == runs.count ? runs : Array(runs[start..<end])
                    var lines: ClosedRange<Int>?
                    if let first, let nextLine, first < nextLine { lines = first...(nextLine - 1) }
                    if end == runs.count, let heading = node as? Heading {
                        append(
                            node, kind: .heading, runs: segment, level: heading.level, alignment: alignment, lines: lines)
                    } else if segment.count == 1, segment[0].traits.contains(.image) {
                        append(node, kind: .image, runs: segment, alignment: alignment, lines: lines)
                        blocks[blocks.count - 1].destination = segment[0].imageSource
                    } else {
                        append(
                            node, kind: quoteDepth > 0 ? .quote : .paragraph, runs: segment,
                            level: max(quoteDepth, listDepth), prefix: start == 0 ? prefix : "",
                            alignment: alignment, lines: lines)
                    }
                }
                // An image on its own line below text stands apart from it. Consecutive
                // images, such as badges, still flow side by side.
                let separatesImages =
                    node is Paragraph && runs.contains { $0.imageLines != nil }
                    && runs.contains { !$0.traits.contains(.image) && $0.text.contains { !$0.isWhitespace } }
                if hasDisplayMath || separatesImages {
                    // Each standalone marker has at most one soft or hard
                    // break on either side. Keep all other runs untouched.
                    func isBreak(_ index: Int) -> Bool {
                        runs.indices.contains(index) && (runs[index].text == " " || runs[index].text == "\n")
                    }
                    for index in runs.indices {
                        // Image blocks draw no marker, so an image that opens a list item stays inline.
                        if separatesImages, let lines = runs[index].imageLines, index > 0 || prefix.isEmpty {
                            if index < 2 || runs[index - 2].imageLines == nil {
                                prose(until: isBreak(index - 1) ? index - 1 : index, before: lines.lowerBound)
                                start = index
                                first = lines.lowerBound
                            }
                            if index + 2 >= runs.count || runs[index + 2].imageLines == nil {
                                prose(until: index + 1, before: lines.upperBound + 1)
                                start = index + (isBreak(index + 1) ? 2 : 1)
                                first = lines.upperBound + 1
                            }
                            continue
                        }
                        guard runs[index].text.utf8.first == 0xee, let math = extensions.math[runs[index].text], math.display else { continue }
                        prose(until: isBreak(index - 1) ? index - 1 : index, before: math.sourceLines.lowerBound)
                        append(
                            node, kind: .math, runs: [InlineRun(math.text)], level: listDepth,
                            prefix: index == 0 ? prefix : "", alignment: alignment, lines: math.sourceLines)
                        start = index + (isBreak(index + 1) ? 2 : 1)
                        first = math.sourceLines.upperBound + 1
                    }
                }
                prose(until: runs.count, before: node.range.map { extensions.sourceLine($0.upperBound.line + 1) })
            case let code as CodeBlock:
                let language = code.language?.trimmingCharacters(in: .whitespacesAndNewlines)
                append(
                    node, kind: language == "mermaid" ? .diagram : .code,
                    runs: [InlineRun(code.code.hasSuffix("\n") ? String(code.code.dropLast()) : code.code)],
                    language: language)
                blocks[blocks.count - 1].codeSource = code.code
                if blocks[blocks.count - 1].kind == .code {
                    blocks[blocks.count - 1].syntaxTokens = CodeSyntax.tokens(
                        in: blocks[blocks.count - 1].text, language: language)
                }
            case is ThematicBreak:
                append(node, kind: .rule, runs: [])
            case let table as Markdown.Table:
                append(node, kind: .table, runs: [])
                blocks[blocks.count - 1].rows =
                    [table.head.cells.map { inline($0, extensions: extensions, keepLineBreaks: true) }]
                    + table.body.rows.map { $0.cells.map { inline($0, extensions: extensions, keepLineBreaks: true) } }
                blocks[blocks.count - 1].alignments = table.columnAlignments.map { String(describing: $0) }
            case is BlockQuote:
                withContainer(.quote) {
                    let first = blocks.count
                    for child in node.children {
                        walk(
                            child, quoteDepth: quoteDepth + 1, listDepth: listDepth,
                            prefix: blocks.count == first ? prefix : "")
                    }
                }
            case let list as OrderedList:
                withContainer(.list) {
                    walkItems(of: list, quoteDepth: quoteDepth, listDepth: listDepth) {
                        "\(list.startIndex + UInt($0))."
                    }
                }
            case is UnorderedList:
                withContainer(.list) {
                    walkItems(of: node, quoteDepth: quoteDepth, listDepth: listDepth) { _ in "•" }
                }
            case let item as ListItem:
                var marker = prefix
                let task =
                    item.child(at: 0) is Paragraph
                    ? item.range.flatMap { extensions.quotedTasks[extensions.sourceLine($0.lowerBound.line)] } : nil
                if let check = item.checkbox ?? task { marker = check == .checked ? "☑" : "☐" }
                withContainer(.item(marker: marker, sourceIndent: sourceIndent(for: item))) {
                    for (index, child) in item.children.enumerated() {
                        let first = blocks.count
                        walk(child, quoteDepth: quoteDepth, listDepth: listDepth, prefix: index == 0 ? marker : "")
                        if index > 0, first < blocks.count {
                            blocks[first].listSpacing =
                                followsBlankLine(child, quoteDepth: quoteDepth) ? .loose : .tight
                        }
                    }
                }
            case let html as HTMLBlock:
                for part in HTMLFragment.blocks(html.rawHTML, context: &htmlContext) {
                    let body = part.kind == .paragraph
                    append(
                        node, kind: body && quoteDepth > 0 ? .quote : part.kind, runs: part.runs,
                        level: body ? max(quoteDepth, listDepth) : part.level,
                        prefix: body ? prefix : "", alignment: part.alignment)
                    if let line = node.range?.lowerBound.line {
                        let firstLine = extensions.sourceLine(line)
                        blocks[blocks.count - 1].sourceLines =
                            (firstLine + part.lines.lowerBound)...(firstLine + part.lines.upperBound)
                    }
                }
            default:
                for child in node.children { walk(child, quoteDepth: quoteDepth, listDepth: listDepth, prefix: prefix) }
            }
        }
        walk(ast)
        extensions.resolveFootnotes(in: &blocks)
        return ParsedDocument(
            blocks: blocks, containers: containers, baseURL: baseURL, declaredLanguage: frontMatter.language)
    }

    // The TeX between delimiters still contains the source's list and quote
    // prefixes. Remove those once, before typesetting, copying or exporting.
    private static func mathSource(
        _ value: String, firstBreak: String.Index, in containers: [DocumentBlock.Container], at container: Int
    ) -> String {
        var path = [container]
        var parent = containers[container].parent
        while let id = parent {
            path.append(id)
            parent = containers[id].parent
        }
        var result = String(value[...firstBreak])
        var remaining = value[value.index(after: firstBreak)...]
        while !remaining.isEmpty {
            let end = remaining.firstIndex(where: \.isNewline) ?? remaining.endIndex
            let (line, spaces) = removingMathSourcePrefix(from: remaining[..<end], containers: containers, path: path)
            if end == remaining.endIndex, line.allSatisfy({ $0 == " " || $0 == "\t" }) { break }
            if spaces > 0 { result += String(repeating: " ", count: spaces) }
            result += line
            if end == remaining.endIndex { break }
            result.append(remaining[end])
            remaining = remaining[remaining.index(after: end)...]
        }
        return result
    }

    private static func removingMathSourcePrefix(
        from source: Substring, containers: [DocumentBlock.Container], path: [Int]
    ) -> (Substring, Int) {
        var line = source
        var column = 0
        // A tab can span both structural indentation and the start of the TeX.
        var leadingSpaces = 0
        for id in path.reversed() {
            switch containers[id].kind {
            case .quote:
                guard leadingSpaces <= 3 else { return (line, leadingSpaces) }
                let indent = line.prefix(3 - leadingSpaces).prefix(while: { $0 == " " })
                let marker = line[indent.endIndex...]
                guard marker.first == ">" else { return (line, leadingSpaces) }
                line = marker.dropFirst()
                column += leadingSpaces + indent.count + 1
                leadingSpaces = 0
                if line.first == " " {
                    line = line.dropFirst()
                    column += 1
                } else if line.first == "\t" {
                    line = line.dropFirst()
                    leadingSpaces = 3 - column % 4
                    column += 1
                }
            case .list:
                break
            case .item(_, let sourceIndent):
                let endColumn = column + sourceIndent
                var nextColumn = column + leadingSpaces
                var index = line.startIndex
                while nextColumn < endColumn, index < line.endIndex {
                    if line[index] == " " {
                        nextColumn += 1
                    } else if line[index] == "\t" {
                        nextColumn += 4 - nextColumn % 4
                    } else {
                        break
                    }
                    line.formIndex(after: &index)
                }
                if nextColumn < endColumn {
                    return index == line.endIndex ? (line[index...], 0) : (line, leadingSpaces)
                }
                line = line[index...]
                column = endColumn
                leadingSpaces = nextColumn - endColumn
            }
        }
        return (line, leadingSpaces)
    }

    private static func inlineChildren(
        _ node: any Markup, traits: Set<InlineRun.Trait>, destination: String?,
        extensions: MarkdownExtensions, keepLineBreaks: Bool
    ) -> [InlineRun] {
        var context = HTMLFragment.InlineContext(traits: traits, destination: destination)
        return inlineChildren(node, context: &context, extensions: extensions, keepLineBreaks: keepLineBreaks)
    }

    private static func inlineChildren(
        _ node: any Markup, context: inout HTMLFragment.InlineContext,
        extensions: MarkdownExtensions, keepLineBreaks: Bool
    ) -> [InlineRun] {
        var runs: [InlineRun] = []
        for child in node.children {
            let first = runs.count
            defer {
                if runs.count == first + 1, runs[first].traits.contains(.image) {
                    runs[first].imageLines = ownLines(of: child, in: node, extensions: extensions)
                }
            }
            if let html = child as? InlineHTML {
                runs.append(contentsOf: context.runs(html.rawHTML))
            } else if !context.isHidden {
                runs.append(
                    contentsOf: inline(
                        child, traits: context.traits, destination: context.destination, extensions: extensions,
                        keepLineBreaks: keepLineBreaks))
            }
        }
        return runs
    }

    private static func ownLines(
        of child: any Markup, in parent: any Markup, extensions: MarkdownExtensions
    ) -> ClosedRange<Int>? {
        func isBreak(_ index: Int) -> Bool {
            guard index >= 0, let sibling = parent.child(at: index) else { return true }
            return sibling is SoftBreak || sibling is LineBreak
        }
        guard let range = child.range, isBreak(child.indexInParent - 1), isBreak(child.indexInParent + 1) else {
            return nil
        }
        return extensions.sourceLine(range.lowerBound.line)...extensions.sourceLine(range.upperBound.line)
    }

    private static func inline(
        _ node: any Markup, traits: Set<InlineRun.Trait> = [], destination: String? = nil,
        extensions: MarkdownExtensions, keepLineBreaks: Bool
    ) -> [InlineRun] {
        switch node {
        case let text as Markdown.Text:
            // Keep standalone markers until the block converter can split
            // the paragraph or Setext heading. Expand other contexts inline.
            if text.string.utf8.first == 0xee, extensions.math[text.string]?.display == true,
                text.parent is Paragraph || text.parent is Heading
            {
                return [InlineRun(text.string)]
            }
            return extensions.textRuns(text.string, traits: traits, destination: destination)
        case let code as InlineCode:
            return [InlineRun(code.code, traits: traits.union([.code]), destination: destination)]
        case is Strong:
            return inlineChildren(
                node, traits: traits.union([.strong]), destination: destination, extensions: extensions,
                keepLineBreaks: keepLineBreaks)
        case is Emphasis:
            return inlineChildren(
                node, traits: traits.union([.emphasis]), destination: destination, extensions: extensions,
                keepLineBreaks: keepLineBreaks)
        case is Strikethrough:
            return inlineChildren(
                node, traits: traits.union([.strikethrough]), destination: destination, extensions: extensions,
                keepLineBreaks: keepLineBreaks)
        case let link as Markdown.Link:
            return inlineChildren(
                node, traits: traits.union([.link]), destination: link.destination, extensions: extensions,
                keepLineBreaks: keepLineBreaks)
        case let image as Markdown.Image:
            var run = InlineRun(
                extensions.expandingMath(image.plainText), traits: traits.union([.image]), destination: destination)
            run.imageSource = image.source
            return [run]
        case is SoftBreak: return [InlineRun(keepLineBreaks ? "\n" : " ", traits: traits, destination: destination)]
        case is LineBreak: return [InlineRun("\n", traits: traits, destination: destination)]
        default:
            return inlineChildren(
                node, traits: traits, destination: destination, extensions: extensions, keepLineBreaks: keepLineBreaks)
        }
    }

}
