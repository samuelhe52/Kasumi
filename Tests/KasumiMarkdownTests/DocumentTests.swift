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

@Test func displayMathKeepsIndentedParagraphContinuations() {
    let source = "- before\n      $$x$$\n      after\n\n$$y$$\n    prose\n\n    $$code$$"
    let blocks = DocumentParser.parse(source).blocks
    #expect(blocks.map(\.kind) == [.paragraph, .math, .paragraph, .math, .paragraph, .code])
    #expect(blocks.map(\.text) == ["before", "x", "after", "y", "prose", "$$code$$"])
    #expect(blocks.prefix(3).allSatisfy { $0.containerID == blocks.first?.containerID })
}

@Test func displayMathRejectsCrossContainerClosers() {
    for source in [
        "> \\[\n> quoted\n\nOutside prose\n\\]",
        "- $$\n  first\n- second\n  $$",
        "- > $$\n  > quoted\n\n  outside\n  $$",
        "Costs $$5\n# Heading\n$$6",
        "$$\n~~~\n$$\n~~~",
        "$$\nx\n- y\n\n- z\n$$",
        "$$\nx\n\n- y\n$$",
        "$$\nbefore\n\n> $$",
        "$$\nbefore\n\n> quoted\n> x$$",
        "\\[\nbefore\n\n> quoted\n> \\]"
    ] {
        #expect(MarkdownExtensions(source: source).math.isEmpty, "\(source)")
    }
    let recovered = DocumentParser.parse("> $$\n> unfinished\n\n$$valid$$")
    #expect(recovered.blocks.map(\.text) == ["$$ unfinished", "valid"])
    #expect(recovered.blocks.last?.kind == .math)
}

@Test func displayMathProtectsMarkdownLookingTeX() {
    let source = "$$\na\n> b\n$$\nafter\n\n> \\[\n> x<y>z\n> =\n> - b\n> \\]\n> next"
    let blocks = DocumentParser.parse(source).blocks
    #expect(blocks.map(\.kind) == [.math, .paragraph, .math, .quote])
    #expect(blocks.map(\.text) == ["\na\n> b\n", "after", "\nx<y>z\n=\n- b\n", "next"])
    #expect(blocks.map(\.sourceLines) == [1...4, 5...5, 7...11, 12...12])
    for (lead, indent) in [("", ""), ("> ", "> "), ("1. ", "   ")] {
        let formula = "$$\nx\n- y\n- z\n= 0\n$$".replacingOccurrences(of: "\n", with: "\n" + indent)
        let display = DocumentParser.parse(lead + formula).blocks
        #expect(display.map(\.kind) == [.math])
        #expect(display.first?.text == "\nx\n- y\n- z\n= 0\n")
        #expect(display.first?.sourceLines == 1...6)
    }
    for source in [
        "$$\nx\n+ y\n+ z\n $$", "\\[\nx\n- y\n- z\n  \\]", "$$\nx\n- y\n  = 0$$",
        "> $$\n> x\n> - y\n> - z\n  > $$", "$$\nx\n-\ty\n   $$"
    ] {
        #expect(DocumentParser.parse(source).blocks.map(\.kind) == [.math], "\(source)")
    }
}

@Test func displayMathRespectsTablesAndSetextBoundaries() {
    let source = "before\n$$x$$\n---\n\n$$y$$\nTitle\n===\n\ntext\n$$z$$\na|b\n-|-\nc|d\n$$w$$\nafter"
    let parsed = DocumentParser.parse(source)
    #expect(
        parsed.blocks.map(\.kind) == [
            .paragraph, .math, .rule, .math, .heading, .paragraph, .math, .table, .math, .paragraph
        ])
    // cmark includes the following blank line in the rule and heading.
    let content = parsed.blocks.filter { $0.kind != .rule && $0.kind != .heading }
    #expect(content.map(\.sourceLines) == [1...1, 2...2, 5...5, 9...9, 10...10, 11...13, 14...14, 15...15])
    #expect(parsed.headings.map(\.text) == ["Title"])
    #expect(parsed.blocks.first { $0.kind == .table }?.rows.count == 2)
}

@Test func displayMathKeepsSetextTitleContinuations() {
    let blocks = DocumentParser.parse("$$x$$\n    text $y$\n---\nnext").blocks
    #expect(blocks.map(\.kind) == [.math, .heading, .paragraph])
    #expect(blocks.map(\.text) == ["x", "text y", "next"])
    #expect(blocks.first { $0.kind == .heading }?.runs.last?.traits == [.math])
    let numbered = DocumentParser.parse("$$x$$\n2. before\nTitle\n===\nnext")
    #expect(numbered.headings.map(\.text) == ["2. before Title"])
    #expect(numbered.containers.isEmpty)
}

@Test func displayMathPreservesQuotedBoundariesAndLiteralAsterisks() {
    let source = "> - 5*3\n>   $$x$$\n>   2*4\n>   $$y$$\n>   ---\n>   next"
    let blocks = DocumentParser.parse(source).blocks
    #expect(blocks.map(\.text) == ["5*3", "x", "2*4", "y", "", "next"])
    #expect(blocks.map(\.kind) == [.quote, .math, .quote, .math, .rule, .quote])
    #expect(Set(blocks.map(\.containerID)).count == 1)
    #expect(blocks.map(\.prefix) == ["•", "", "", "", "", ""])
}

@Test func displayMathSeparatesOnlyAtActualMarkdownBoundaries() {
    let list = DocumentParser.parse("1. 5*3\n   $$x*y$$\n  2*4\n1. next").blocks
    #expect(list.map(\.text) == ["5*3", "x*y", "2*4", "next"])
    #expect(list.map(\.prefix) == ["1.", "", "", "2."])
    #expect(list.map(\.level) == [1, 1, 1, 1])
    let quote = DocumentParser.parse("> 5*3\n> $$x$$\n2*4").blocks
    #expect(quote.map(\.kind) == [.quote, .math, .quote])
    #expect(quote.map(\.text) == ["5*3", "x", "2*4"])

    let indented = DocumentParser.parse("- $$x$$\n      $$y$$\n  ---").blocks
    #expect(indented.map(\.kind) == [.math, .math, .rule])
    #expect(indented.map(\.text) == ["x", "y", ""])
    let cr = DocumentParser.parse("$$x$$\r---\rabc").blocks
    #expect(cr.map(\.kind) == [.math, .rule, .paragraph])
    #expect(cr.map(\.sourceLines) == [1...1, 2...2, 3...3])

    let linked = DocumentParser.parse("$$x$$\n[ref]: /url\n\n[ref]").blocks
    #expect(linked.map(\.text) == ["x", "ref"])
    #expect(linked.last?.runs.first?.destination == "/url")
}

@Test func displayMathSeparatesConsecutiveTables() {
    let protected = DocumentParser.parse("a|$|x|$\n-|-\n1|2\n$$x$$\nafter").blocks
    #expect(protected.map(\.kind) == [.table, .math, .paragraph])
    #expect(protected.map(\.sourceLines) == [1...3, 4...4, 5...5])
    let one = DocumentParser.parse("$$x$$\n| --- |\nafter").blocks
    #expect(one.map(\.kind) == [.math, .paragraph])
    #expect(one.map(\.text) == ["x", "| — | after"])
    let blocks = DocumentParser.parse("a|b\n-|-\nx|y\n$$a$$\nc|d\n-|-\n1|2\n$$b$$\nend").blocks
    #expect(blocks.map(\.kind) == [.table, .math, .table, .math, .paragraph])
    #expect(blocks.map(\.sourceLines) == [1...3, 4...4, 5...7, 8...8, 9...9])
    #expect(blocks.map(\.text) == ["", "a", "", "b", "end"])
}

@Test func displayMathDoesNotReinterpretContinuationSyntax() {
    let source = "5*3\n$$x$$\n2. 2*4\n\n5*3\n$$y$$\n    > 2*4\n\n5*3\n$$z$$\n    <div>2*4\n$$w$$\nafter"
    let blocks = DocumentParser.parse(source).blocks
    #expect(blocks.allSatisfy { $0.containerID == nil })
    #expect(blocks.filter { $0.kind == .math }.map(\.text) == ["x", "y", "z", "w"])
    #expect(blocks.filter { $0.kind == .paragraph }.map(\.text) == [
        "5*3", "2. 2*4", "5*3", "> 2*4", "5*3", "2*4", "after"
    ])
}

@Test func displayMathKeepsUnrelatedInlineSubtrees() {
    let source = "**some\nwords** [a] 5*3\n$$x$$\n2*4\n\n[a]: /url\n\n> _one\n> $$y$$\n> two_"
    let blocks = DocumentParser.parse(source).blocks
    #expect(blocks.map(\.text) == ["some words a 5*3", "x", "2*4", "_one", "y", "two_"])
    #expect(blocks.first?.runs.first?.traits == [.strong])
    #expect(blocks.first?.runs.first { $0.text == "a" }?.destination == "/url")
}

@Test func displayMathKeepsCrossingMarkupLiteral() {
    let image = DocumentParser.parse("![cat\n$$x$$\ndog](a.png)")
    #expect(image.blocks.map(\.text) == ["![cat", "x", "dog](a.png)"])
    #expect(image.blocks.map(\.kind) == [.paragraph, .math, .paragraph])
    let title = DocumentParser.parse("[link](url \"\n$$x$$\n\")")
    #expect(title.blocks.map(\.text) == ["[link](url “", "x", "“)"])
    #expect(title.blocks.map(\.sourceLines) == [1...1, 2...2, 3...3])
    let nested = DocumentParser.parse("> - [link](url \"\n>       $$x$$\n>   \")").blocks
    #expect(nested.map(\.kind) == [.quote, .math, .quote])
    #expect(nested.allSatisfy { $0.containerID == nested.first?.containerID })
    let offset = DocumentParser.parse("[foo]: /url\n[abc\n$$x$$\ndef](url)\n\n[foo\n$$y$$\n](url) test")
    #expect(offset.blocks.map(\.text) == ["[abc", "x", "def](url)", "[foo", "y", "](url) test"])
    let emphasis = DocumentParser.parse("[foo]: /url\n_abc\n$$x$$\ndef_")
    #expect(emphasis.blocks.map(\.text) == ["_abc", "x", "def_"])
    let source = "~~a\n$$x$$\nb~~\n\n~c\n$$y$$\nd~\n\n[a\n$$z$$\nb](\nhttps://a\n) after"
    for keep in [true, false] {
        let blocks = DocumentParser.parse(source, keepLineBreaks: keep).blocks
        let last = keep ? "b](\nhttps://a\n) after" : "b]( https://a ) after"
        #expect(blocks.map(\.text) == ["~~a", "x", "b~~", "~c", "y", "d~", "[a", "z", last])
        #expect(blocks.filter { $0.kind == .math }.count == 3)
    }
}

@Test func displayMathAllowsFormattedReferenceDefinitions() {
    let crossing = DocumentParser.parse("[a\n$$x$$\nb]: /url\n\n[a b]")
    #expect(crossing.blocks.map(\.text) == ["[a", "x", "b]: /url", "[a b]"])
    #expect(crossing.blocks.map(\.kind) == [.paragraph, .math, .paragraph, .paragraph])
    let lazy = DocumentParser.parse("- [a\n$$x$$\nb]: /url").blocks
    #expect(lazy.map(\.text) == ["[a", "x", "b]: /url"])
    #expect(lazy.allSatisfy { $0.containerID == lazy.first?.containerID })
    let ordered = DocumentParser.parse("1. $$x$$\n      [ref]: /url\n\n[ref]")
    #expect(ordered.blocks.last?.runs.first?.destination == "/url")
    for (lead, indent) in [("- ", "      "), ("- [x] ", "      "), (">   ", ">     "), ("- before\n\n    ", "      ")] {
        let literal = DocumentParser.parse(lead + "$$x$$\n\(indent)[Note]: literal\n\(indent)$$y$$")
        #expect(literal.blocks.suffix(3).map(\.text) == ["x", "[Note]: literal", "y"])
    }
    for source in [
        "$$x$$\n[*foo*]: /url\n\n[*foo*]", "$$x$$\n[ref]: /url\n$$y$$\n---\n\n[ref]",
        "$$x$$\n[foo\nbar]: /url\n\n[foo bar]", "$$x$$\n[foo\\]]: /url\n\n[foo\\]]"
    ] {
        let blocks = DocumentParser.parse(source).blocks
        #expect(blocks.last?.runs.first?.destination == "/url")
        #expect(blocks.filter { $0.kind == .paragraph }.count == 1)
        if source.contains("$$y$$") {
            #expect(blocks.map(\.kind) == [.math, .math, .rule, .paragraph])
            #expect(blocks.map(\.sourceLines).prefix(2).elementsEqual([1...1, 3...3]))
        }
    }
}

@Test func displayMathPreservesParagraphRangesBeforeTable() {
    let blocks = DocumentParser.parse("5*3\n$$x$$\n2*4\na|b\n-|-\nc|d").blocks
    #expect(blocks.map(\.text) == ["5*3", "x", "2*4", ""])
    #expect(blocks.map(\.sourceLines) == [1...1, 2...2, 3...3, 4...6])
}

@Test func imagesOnTheirOwnLineLeaveTheSurroundingText() {
    let item = DocumentParser.parse("- text:\n  ![one](a.png)\n  after\n- next").blocks
    #expect(item.map(\.kind) == [.paragraph, .image, .paragraph, .paragraph])
    #expect(item.map(\.prefix) == ["•", "", "", "•"])
    #expect(item.map(\.sourceLines) == [1...1, 2...2, 3...3, 4...4])
    #expect(item[1].destination == "a.png")

    #expect(DocumentParser.parse("- ![one](a.png)\n  text").blocks.map(\.kind) == [.image, .paragraph])

    // Images within a line and rows of badges stay inline.
    let badge = "[![one](a.png)](https://example.com)"
    for source in ["**text** ![one](a.png)", "\(badge)\n\(badge)", "see \(badge) here"] {
        #expect(DocumentParser.parse(source).blocks.map(\.kind) == [.paragraph])
    }
    let badges = DocumentParser.parse("text\n\(badge)\n\(badge)").blocks
    #expect(badges.map(\.text) == ["text", "one one"])
}

@Test func displayMathRecoversInsideLaterListItems() {
    let ordered = DocumentParser.parse("$$\nunfinished\n1. First\n2. Second\n   $$\n   x\n   $$").blocks
    #expect(ordered.map(\.text) == ["$$ unfinished", "First", "Second", "\nx\n"])
    #expect(ordered.last?.sourceLines == 5...7)
    let unindented = DocumentParser.parse("$$\nunfinished\n1. First\n2. Second\n$$\nx\n$$").blocks
    #expect(unindented.map(\.text) == ["$$ unfinished", "First", "Second", "\nx\n"])
    for (start, indent) in [
        ("$$\nunfinished\n- item", "  "),
        ("$$\nunfinished\n- [x] item", "  "),
        ("$$\nunfinished\n1. item", "   "),
        ("$$\nunfinished\n-\titem", "\t"),
        ("> $$\n> unfinished\n   > - item", ">   "),
        ("- text\n    $$\n    unfinished\n  - sub", "    "),
        ("$$\nunfinished\n- item\n  - sub", "  ")
    ] {
        let first = start.split(separator: "\n").count + 1
        let blocks = DocumentParser.parse(start + "\n\(indent)$$\n\(indent)x\n\(indent)$$").blocks
        #expect(blocks.filter { $0.kind == .math }.map(\.sourceLines) == [first...(first + 2)], "\(start)")
        #expect(blocks.contains { $0.text.contains("$$ unfinished") })
        #expect(blocks.last?.containerID != nil)
    }
    for prefix in ["", "> "] {
        let source = "$$\nunfinished\n\n- one\n- two\n  $$\n  x\n  $$\n- three"
        let blocks = DocumentParser.parse(prefix + source.replacingOccurrences(of: "\n", with: "\n" + prefix)).blocks
        #expect(blocks.map(\.text) == ["$$ unfinished", "one", "two", "\nx\n", "three"])
        #expect(blocks.filter { $0.kind == .math }.map(\.sourceLines) == [6...8])
    }
}

@Test func displayMathClassifiesEachParagraphSegment() {
    let source =
        "![one](a.png)\n$$x$$\n![two](b.png)\n\\[y\\]\n[Note]:\n$$z$$\nSee[^a]\n\n[^a]: note\n    $$f$$\n    end"
    for keep in [false, true] {
        let blocks = DocumentParser.parse(source, keepLineBreaks: keep).blocks
        #expect(
            blocks.map(\.kind) == [
                .image, .math, .image, .math, .paragraph, .math, .paragraph, .paragraph, .math, .paragraph
            ])
        #expect(blocks.compactMap(\.destination) == ["a.png", "b.png"])
        #expect(blocks.map(\.text) == ["one", "x", "two", "y", "[Note]:", "z", "Seea", "note", "f", "end"])
        #expect(blocks.suffix(3).map(\.footnoteLabel) == ["a", "a", "a"])
    }
}

@Test func displayMathKeepsLazyOrderedListContinuations() {
    let source = #"""
        1. First
          \[
          x
          - b
          - c
          \]

        1. Second
          $$y$$
        1. Third
        """#
    let blocks = DocumentParser.parse(source).blocks
    #expect(blocks.map(\.prefix) == ["1.", "", "2.", "", "3."])
    #expect(blocks.filter { $0.kind == .math }.map(\.level) == [1, 1])
    #expect(blocks.filter { $0.kind == .math }.first?.text.contains("- b") == true)
}

@Test func displayMathPreservesLazyContainerBoundaries() {
    let source = "> first\n$$x$$\n> second\n\n- $$x$$\ncontinued\n\n- > first\n  > \\[y\\]\nlast"
    let document = DocumentParser.parse(source)
    let blocks = document.blocks
    #expect(blocks.map(\.text) == ["first", "x", "second", "x", "continued", "first", "y", "last"])
    for group in [blocks.prefix(3), blocks.dropFirst(3).prefix(2), blocks.suffix(3)] {
        #expect(group.first?.containerID != nil)
        #expect(Set(group.map(\.containerID)).count == 1)
    }
    let quoted = blocks.filter { $0.kind == .math }.map { block in
        if let id = block.containerID, case .quote = document.containers[id].kind { return true }
        return false
    }
    #expect(quoted == [true, false, true])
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

@Test func dollarPrefixedNamesAreNotMath() {
    func math(_ source: String) -> [String] {
        DocumentParser.parse(source).blocks.flatMap(\.runs).filter { $0.traits.contains(.math) }.map(\.text)
    }
    #expect(math("$31（$ra）放返回地址，lw $t1,20($s2)").isEmpty)
    #expect(math("the $n$th term, $f(x)$（$y$）") == ["n", "f(x)", "y"])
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
