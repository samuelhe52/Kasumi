import Testing

@testable import KasumiMarkdown

@Test func nestedFormattingPreservesTextAndTraits() {
    let parsed = DocumentParser.parse("# Heading\n\nA **bold *nested*** and [link](https://example.com).\n")
    #expect(parsed.headings.map(\.text) == ["Heading"])
    #expect(parsed.blocks[1].text == "A bold nested and link.")
    let nested = parsed.blocks[1].runs.first { $0.text == "nested" }
    #expect(nested?.traits == [.strong, .emphasis])
    #expect(parsed.blocks[1].runs.first { $0.destination != nil }?.destination == "https://example.com")
}

@Test func tablesAndListHierarchyAreStructured() {
    let parsed = DocumentParser.parse("- Parent\n  - Child\n\n| A | B |\n|---|---:|\n| x | y |\n")
    #expect(parsed.blocks[0].prefix == "•")
    #expect(parsed.blocks[1].level > parsed.blocks[0].level)
    let table = parsed.blocks.first { $0.kind == .table }
    #expect(table?.rows.count == 2)
    #expect(table?.rows[1][1].map(\.text).joined() == "y")
}

@Test func plaintextDoesNotInterpretMarkdown() {
    let parsed = DocumentParser.parse("Chapter IV\n**literal**\n", plainText: true)
    #expect(parsed.blocks.first?.kind == .heading)
    #expect(parsed.blocks.last?.text == "**literal**")
    #expect(parsed.blocks.last?.runs.first?.traits.isEmpty == true)
}

@Test func displayMathStaysSeparateFromInlineMath() {
    let parsed = DocumentParser.parse("Inline $x+y$.\n\n$$\n\\frac{1}{2}\\,dx\n$$\n")
    #expect(parsed.blocks[0].runs.contains { $0.text == "x+y" && $0.traits.contains(.math) })
    #expect(parsed.blocks[1].kind == .math)
    #expect(parsed.blocks[1].text.contains("\\frac{1}{2}\\,dx"))
}

@Test func displayMathInterruptsProseWithoutChangingSourceLines() {
    let source = #"""
        **First** $i$
        continued
        $$
        x_i
        $$
        \[y_j\]
        [Next](https://example.org)
        $$z$$
        \[
        w
        \]
        *Last*
        # End
        """#
    for keepBreaks in [false, true] {
        let parsed = DocumentParser.parse(source, keepLineBreaks: keepBreaks)
        #expect(parsed.blocks.map(\.kind) == [.paragraph, .math, .math, .paragraph, .math, .math, .paragraph, .heading])
        #expect(
            parsed.blocks.map(\.text) == [
                keepBreaks ? "First i\ncontinued" : "First i continued", "\nx_i\n", "y_j", "Next", "z", "\nw\n",
                "Last", "End",
            ])
        #expect(parsed.blocks.map(\.sourceLines) == [1...2, 3...5, 6...6, 7...7, 8...8, 9...11, 12...12, 13...13])
        #expect(parsed.headings.map(\.text) == ["End"])
        let runs = parsed.blocks.flatMap(\.runs)
        #expect(runs.first?.traits == [.strong])
        #expect(runs.first { $0.text == "Next" }?.destination == "https://example.org")
        #expect(runs.first { $0.text == "Last" }?.traits == [.emphasis])
    }
}

@Test func displayMathPreservesListMarkersAndSemanticTeX() throws {
    let source = #"""
        9. Start
           \[
           x_i
           \]
           more
        1. $$y$$
           done
        1. End

        > - [x] \[z\]
        >   $$
        >     a
        >   $$
        >   next
        """#
    let parsed = DocumentParser.parse(source)
    #expect(parsed.blocks.map(\.text) == ["Start", "\nx_i\n", "more", "y", "done", "End", "z", "\n  a\n", "next"])
    #expect(parsed.blocks.map(\.prefix) == ["9.", "", "", "10.", "", "11.", "☑", "", ""])
    #expect(parsed.blocks.filter { $0.kind == .math }.map(\.sourceLines) == [2...4, 6...6, 10...10, 11...13])
    let page = DocumentTypesetter.layout(parsed, width: 400, style: Typography())
    #expect(page.textMap.string.contains("10.\ny\ndone\n11."))
    #expect(page.textMap.string.contains("☑\nz\n\n  a\n\nnext"))
    let match = try #require(page.textMap.matches("x_i").first)
    #expect(page.textMap.substring(in: match) == "\nx_i\n")
}

@Test func displayMathKeepsLazyOrderedListContinuations() {
    let source = #"""
        1. First
          \[
          x
          \]

        1. Second
          $$y$$
        1. Third
        """#
    let blocks = DocumentParser.parse(source).blocks
    #expect(blocks.map(\.prefix) == ["1.", "", "2.", "", "3."])
    #expect(blocks.filter { $0.kind == .math }.map(\.level) == [1, 1])
}

@Test func displayMathPreservesLazyContainerBoundaries() {
    let source = "> first\n$$x$$\n> second\n\n- $$x$$\ncontinued\n\n- > first\n  > \\[y\\]\nlast"
    let blocks = DocumentParser.parse(source).blocks
    #expect(blocks.map(\.text) == ["first", "x", "second", "x", "continued", "first", "y", "last"])
    for group in [blocks.prefix(3), blocks.dropFirst(3).prefix(2), blocks.suffix(3)] {
        #expect(group.first?.containerID != nil)
        #expect(Set(group.map(\.containerID)).count == 1)
    }
    #expect(blocks.filter { $0.kind == .math }.map(\.quoteDepth) == [1, 0, 1])
    #expect(blocks.last?.kind == .quote)
}

@Test func displayMathKeepsNumberedProseAndSingleQuoteMarkers() {
    let source = "- $$x$$\n  2. Version two\n  7. Version seven\n\n- > $$x$$\n  > $$y$$"
    let blocks = DocumentParser.parse(source).blocks
    #expect(blocks.map(\.text) == ["x", "2. Version two 7. Version seven", "x", "y"])
    #expect(blocks.compactMap { $0.prefix.isEmpty ? nil : $0.prefix } == ["•", "•"])

    let ordered = DocumentParser.parse("$$x$$\n\n2. Second\n7. Third")
    #expect(ordered.blocks.map(\.prefix) == ["", "2.", "3."])
}

@Test func displayMathDoesNotPromoteLiteralQuoteCharacters() {
    let parsed = DocumentParser.parse("before\n    > $$x$$\nafter")
    #expect(parsed.blocks.map(\.text) == ["before > x after"])
    #expect(parsed.blocks.first?.runs.contains { $0.traits.contains(.math) } == true)
}

@Test func mathMayContainMarkdownLikeTextButCannotStartInsideCode() {
    let source = #"""
        $x<y>z$ and \(a<b>c\) and `$x<y>z$`
        $$
        a<b>c
        $$
        \[x<y>z\]
        """#
    let blocks = DocumentParser.parse(source).blocks
    let runs = blocks.first?.runs ?? []
    #expect(runs.filter { $0.traits.contains(.math) }.map(\.text) == ["x<y>z", "a<b>c"])
    #expect(runs.contains { $0.traits.contains(.code) && $0.text == "$x<y>z$" })
    #expect(blocks.filter { $0.kind == .math }.map(\.text) == ["\na<b>c\n", "x<y>z"])
}

@Test func displayDelimitersRespectInlineAndLiteralContexts() {
    let source = #"""
        *Before $$inline$$ after* and \[brackets\]
        \[literal\] at the start
        `$$code$$` and `\[also code\]`
        $$block$$
        ```tex
        $$
        x
        $$
        \[y\]
        ```

            $$indented$$
        """#
    let parsed = DocumentParser.parse(source)
    #expect(parsed.blocks.map(\.kind) == [.paragraph, .math, .code, .code])
    let runs = parsed.blocks.first?.runs ?? []
    #expect(runs.filter { $0.traits.contains(.math) } == [InlineRun("inline", traits: [.math, .emphasis])])
    #expect(
        parsed.blocks.first?.text ==
            #"Before inline after and [brackets] [literal] at the start $$code$$ and \[also code\]"#)
    #expect(parsed.blocks.last?.text == "$$indented$$")
}

@Test func inlineMarkerScanningPreservesTextAndTraits() throws {
    let extensions = MarkdownExtensions(source: "$x+y$")
    let marker = try #require(extensions.math.keys.first)
    let traits: Set<InlineRun.Trait> = [.strong, .link]
    let destination = "https://example.com"
    for text in [
        "", "ordinary prose", String(repeating: "plain text ", count: 100), "中文 Café 🙂", "\u{E123} literal", "a = b"
    ] {
        let runs = extensions.textRuns(text, traits: traits, destination: destination)
        #expect(runs == (text.isEmpty ? [] : [InlineRun(text, traits: traits, destination: destination)]))
    }
    let runs = extensions.textRuns("before \(marker) ==marked== after", traits: traits, destination: destination)
    #expect(runs.map(\.text) == ["before ", "x+y", " ", "marked", " after"])
    #expect(runs[1].traits == traits.union([.math]))
    #expect(runs[3].traits == traits.union([.highlight]))
    #expect(runs.allSatisfy { $0.destination == destination && $0.traits.isSuperset(of: traits) })

    let literal = "\u{E000}kasumi.math.0\u{E001}"
    for source in [literal, "Math $x+y$.\n\n" + literal + "\n\nA [^a].\n\n[^a]: Note"] {
        let protected = MarkdownExtensions(source: source)
        #expect(!source.contains(protected.mathPrefix))
        let parsed = DocumentParser.parse(source)
        #expect(parsed.blocks.contains { $0.text == literal })
        #expect(source == literal || parsed.blocks.flatMap(\.runs).contains { $0.traits.contains(.math) })
    }
}

@Test func mathLineIndexPreservesSourceRangesAcrossManyExpressionsAndCode() throws {
    let source = (0..<60).map { index in
        "Paragraph \(index) $x_\(index)$\n\n```text\n$not_math$\n```\n\n$$\ny_\(index)\n$$"
    }.joined(separator: "\n\n")
    let extensions = MarkdownExtensions(source: source)
    #expect(extensions.math.count == 120)
    for index in 0..<60 {
        let inline = try #require(extensions.math.values.first { $0.text == "x_\(index)" })
        let display = try #require(
            extensions.math.values.first { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == "y_\(index)" })
        #expect(inline.sourceLines == (index * 10 + 1)...(index * 10 + 1))
        #expect(display.sourceLines == (index * 10 + 7)...(index * 10 + 9))
    }
    let literalDelimiters = MarkdownExtensions(
        source: "Text `$inline$` and <span title=\"$attribute$\">real $y$</span>.\n\n"
            + "<div>\n$block$\n</div>\n\n```text\n$fenced$\n```\n\n    $indented$\n")
    #expect(literalDelimiters.math.values.map(\.text) == ["y"])
    let parsed = DocumentParser.parse("Text $x$.\n\nA note [^a].\n\n[^a]: $y$\n    continued $z$\n")
    #expect(parsed.blocks.contains { $0.footnoteLabel == "a" && $0.runs.contains { $0.traits.contains(.math) } })
    #expect(parsed.blocks.flatMap(\.runs).contains { $0.footnoteDisplay == "1" })
}

@Test func pandocScriptsAndGFMStrikethrough() {
    let source = #"""
        H~2~O, x^2^, ~a b~, ~~x~~, ~/path, \~no\~, \^no\^.
        ~a\ b~ ^a\^b^ ~a\~b~ **x^3^** ==x^4^==.

        Code: `H~2~O and x^2^`.
        <span title="~attribute~">[x^1^](https://example.com/~name~/)</span>.

        <div>x^2^ and H~2~O.</div>

        Unclosed ^here
        next^.
        """#
    let parsed = DocumentParser.parse(source)
    let runs = parsed.blocks.flatMap(\.runs)
    #expect(runs.filter { $0.traits.contains(.subscript) }.map(\.text) == ["2", "a\u{00a0}b", "a~b"])
    #expect(runs.filter { $0.traits.contains(.superscript) }.map(\.text) == ["2", "a^b", "3", "4", "1"])
    #expect(runs.filter { $0.traits.contains(.strikethrough) }.map(\.text) == ["a b", "x"])
    #expect(runs.contains { $0.text == "3" && $0.traits.contains(.strong) })
    #expect(runs.contains { $0.text == "4" && $0.traits.contains(.highlight) })
    #expect(runs.contains { $0.text == "1" && $0.destination == "https://example.com/~name~/" })
    #expect(runs.contains { $0.text == "H~2~O and x^2^" && $0.traits == [.code] })
    #expect(parsed.blocks[0].text.contains("~/path, ~no~, ^no^."))
    #expect(parsed.blocks[2].text == "x^2^ and H~2~O.")
    #expect(parsed.blocks[3].text == "Unclosed ^here next^.")
    for literal in ["~/path", "~a b~", "~~x~~", "^^", "^a^^", "~a~~", #"\~a\~"#, #"\^a\^"#, "^a\nb^"] {
        #expect(MarkdownExtensions(source: literal).markdown == literal)
    }
}
