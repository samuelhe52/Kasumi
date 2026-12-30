import CoreText
import CryptoKit
import Foundation
import Testing

@testable import KasumiMarkdown

#if canImport(AppKit)
    import AppKit
#else
    import UIKit
#endif

fileprivate struct MathSnapshot: Decodable {
    var font_sha256: String
    var items: [Item]
    struct Item: Decodable {
        var tex: String
        var display: Bool
        var size: Double
        var result: Result
    }
    struct Result: Decodable {
        var width: Double
        var ascent: Double
        var descent: Double
        var status: Int
        var glyphs: [Glyph]
        var rules: [Rule]
    }
    struct Glyph: Decodable {
        var glyph: UInt16
        var size: Double
        var x: Double
        var y: Double
        var color: UInt32
    }
    struct Rule: Decodable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
        var color: UInt32
    }
}

@Test func nativeMathGeometry() throws {
    let root = testRepositoryURL
    let snapshot = try JSONDecoder().decode(
        MathSnapshot.self, from: Data(contentsOf: root.appendingPathComponent("fixtures/reference/Math.core.json")))
    let font = try Data(contentsOf: MathFont.resourceURL)
    #expect(SHA256.hash(data: font).map { String(format: "%02x", $0) }.joined() == snapshot.font_sha256)
    for item in snapshot.items {
        let actual = MathTypesetter.layout(item.tex, size: item.size, display: item.display)
        let label = "\(item.tex), display=\(item.display)"
        #expect(abs(actual.box.width - item.result.width) < 0.0001, "\(label) width")
        #expect(abs(actual.box.ascent - item.result.ascent) < 0.0001, "\(label) ascent")
        #expect(abs(actual.box.descent - item.result.descent) < 0.0001, "\(label) descent")
        #expect(actual.diagnostics.isEmpty == (item.result.status == 0), "\(label) parsing status")
        var glyphs: [MathSnapshot.Glyph] = []
        var rules: [MathSnapshot.Rule] = []
        func collect(_ drawings: [MathDrawing], color: UInt32 = 0) {
            for drawing in drawings {
                switch drawing {
                case .glyph(let font, let g, let p):
                    glyphs.append(
                        .init(glyph: g, size: CTFontGetSize(font), x: p.x, y: actual.box.ascent - p.y, color: color))
                case .rule(let r):
                    rules.append(
                        .init(x: r.minX, y: actual.box.ascent - r.maxY, width: r.width, height: r.height, color: color))
                case .colored(let rgba, let children): collect(children, color: rgba)
                case .text: Issue.record("Unexpected text paint in native glyph comparison")
                }
            }
        }
        collect(actual.box.drawings)
        #expect(glyphs.count == item.result.glyphs.count, "\(label) glyph count")
        for expected in item.result.glyphs {
            let found = glyphs.firstIndex {
                $0.glyph == expected.glyph && abs($0.size - expected.size) < 0.0001 && abs($0.x - expected.x) < 0.0001
                    && abs($0.y - expected.y) < 0.0001 && $0.color == expected.color
            }
            #expect(found != nil, "\(label) glyph \(expected.glyph) at (\(expected.x), \(expected.y))")
            if let found { glyphs.remove(at: found) }
        }
        #expect(rules.count == item.result.rules.count, "\(label) rule count")
        for expected in item.result.rules {
            let found = rules.firstIndex {
                abs($0.x - expected.x) < 0.0001 && abs($0.y - expected.y) < 0.0001
                    && abs($0.width - expected.width) < 0.0001 && abs($0.height - expected.height) < 0.0001
                    && $0.color == expected.color
            }
            #expect(found != nil, "\(label) rule at (\(expected.x), \(expected.y))")
            if let found { rules.remove(at: found) }
        }
    }
}

@Test func mathObjectsPreserveCopySearchAndAccessibilityText() {
    let source = "Before $x_i^2 + \\alpha$ after.\n\n$$\n\\frac{1}{3}\n$$\n"
    let document = DocumentParser.parse(source)
    let page = DocumentTypesetter.layout(document, width: 400, style: Typography())
    #expect(page.text.string.contains("\u{FFFC}"))
    #expect(!page.textMap.string.contains("\u{FFFC}"))
    #expect(page.textMap.string == "Before x_i^2 + \\alpha after.\n\n\\frac{1}{3}\n\n")
    #expect(page.textMap.substring(in: NSRange(location: 0, length: page.text.length)) == page.textMap.string)
    let matches = page.textMap.matches("alpha")
    #expect(matches.count == 1)
    #expect(matches.first.map { page.textMap.substring(in: $0) } == "x_i^2 + \\alpha")
    #expect(page.textMap.matches("before").first == NSRange(location: 0, length: 6))
    #expect(page.textMap.matches("alpha after").first?.length == 7)
    let mathLine = page.paragraphs.last?.paragraph.lines.first
    #expect((mathLine?.ascent ?? 0) > 20)
    #expect((mathLine?.descent ?? 0) > 10)
    #expect(page.backgrounds.isEmpty)
}

@Test func mathOperatorScriptPlacement() {
    let side = [
        "sin", "cos", "tan", "cot", "sec", "csc", "sinh", "cosh", "tanh", "arcsin", "arccos", "arctan",
        "log", "ln", "exp", "dim", "ker", "arg", "deg", "hom", "lg", "coth", "sech", "csch",
        "arccot", "arcsec", "arccsc", "lcm", "sgn", "rank", "tr", "erf", "erfc",
        "int", "iint", "iiint", "iiiint", "oint", "oiint", "oiiint"
    ].map { "\\" + $0 } + [#"\operatorname{foo}"#]
    let limits = [
        "lim", "limsup", "liminf", "max", "min", "sup", "inf", "det", "gcd", "Pr", "argmin", "argmax",
        "injlim", "projlim", "sum", "prod", "coprod", "bigcup", "bigcap", "bigvee", "bigwedge",
        "bigoplus", "bigotimes", "bigodot", "biguplus", "bigsqcup"
    ].map { "\\" + $0 } + [#"\operatorname*{foo}"#]

    func positions(_ source: String, display: Bool) -> [CGPoint] {
        let result = MathTypesetter.layout(source, size: 20, display: display)
        #expect(result.diagnostics.isEmpty, "\(source): \(result.diagnostics)")
        return result.box.drawings.compactMap {
            if case .glyph(_, _, let position) = $0 { return position }
            return nil
        }
    }
    for op in side + limits {
        for display in [false, true] {
            let normal = positions(op + "_i^j", display: display)
            let forcedSide = positions(op + #"\nolimits_i^j"#, display: display)
            let forcedLimits = positions(op + #"\limits_i^j"#, display: display)
            #expect(normal == (display && limits.contains(op) ? forcedLimits : forcedSide), "\(op), display=\(display)")
            #expect(forcedSide != forcedLimits, "\(op), display=\(display)")
            #expect(positions(op + #"_i^j\limits"#, display: display) == forcedLimits)
            #expect(positions(op + #"_i^j\nolimits"#, display: display) == forcedSide)
        }
    }
    for display in [false, true] {
        #expect(positions(#"x\operatorname{lim}y"#, display: display)
            == positions(#"x\operatorname*{lim}y"#, display: display))
        #expect(positions(#"x\lim y"#, display: display)
            == positions(#"x\operatorname*{lim}y"#, display: display))
    }
}

@Test func mathParsingKeepsGroupsMatricesAndMalformedInputBounded() {
    var parser = MathParser(#"\sqrt[3]{x_i^2}+\frac{a}{b}+\left(\begin{matrix}a&b\\c&d\end{matrix}\right)"#)
    #expect(parser.parse().diagnostics.isEmpty)
    var bad = MathParser(String(repeating: "\\sqrt", count: 1000) + "x")
    #expect(!bad.parse().diagnostics.isEmpty)
    var unknown = MathParser(#"\unknown{x}"#)
    #expect(unknown.parse().diagnostics.contains { $0.contains("Unsupported") })
    var monospace = MathParser(#"\texttt{main.c}\to\texttt{main.o}"#)
    #expect(monospace.parse().diagnostics.isEmpty)
}

@Test func boxedMathEnclosesDisplayFractionsAndRetainsTheSource() throws {
    let source = #"\boxed{\frac{a}{b}}"#
    let attachment = MathAttachment(source: source, size: 20, display: false)
    let box = attachment.result.box
    let fraction = MathTypesetter.layout(#"\frac{a}{b}"#, size: 20, display: true).box
    let rules = box.drawings.compactMap { drawing -> CGRect? in
        if case .rule(let rect) = drawing { return rect }
        return nil
    }
    let bar = try #require(rules.first)
    #expect(rules.count == 5)
    guard case .rule(let unboxedBar) = fraction.drawings.last else {
        Issue.record("Missing fraction bar")
        return
    }
    #expect(bar.width == unboxedBar.width)
    #expect(bar.minX > 0 && bar.maxX < box.width)
    #expect(rules.contains { $0.minX == 0 && $0.width == box.width && $0.minY == -box.descent })
    #expect(rules.contains { $0.minX == 0 && $0.height == box.height })
    #expect(rules.contains { $0.maxX == box.width && $0.height == box.height })
    #expect(box.ascent > fraction.ascent && box.descent > fraction.descent)
    #expect(DocumentTextMap(attachment.attributed(color: .black)).string == source)
}

@Test func mathCommandsKeepTheirGlyphsAndGroupScope() throws {
    func glyphs(_ source: String) -> [CGGlyph] {
        let result = MathTypesetter.layout(source, size: 18, display: true)
        #expect(result.diagnostics.isEmpty, "\(source): \(result.diagnostics)")
        return result.box.drawings.compactMap {
            if case .glyph(_, let glyph, _) = $0 { return glyph }
            return nil
        }
    }
    #expect(glyphs(#"C_{\rm FB}x"#) == glyphs(#"C_{\mathrm{FB}}x"#))
    #expect(glyphs(#"{\rm ab}c"#) != glyphs(#"\mathrm{abc}"#))
    #expect(glyphs(#"\bm{\alpha}"#) != glyphs(#"\alpha"#))
    #expect(glyphs(#"\longrightarrow\Longleftrightarrow\longmapsto\hookrightarrow"#) == glyphs("⟶⟺⟼↪"))
    #expect(glyphs(#"\not\in\not=\nsubseteq\therefore\leqslant"#) == glyphs("∉≠⊈∴⩽"))
    #expect(glyphs(#"\left\Vert x\right\Vert"#) == glyphs(#"\left\|x\right\|"#))
    #expect(glyphs(#"\hphantom{a}b\vphantom{x}"#) == glyphs("b"))
    #expect(glyphs(#"\sum_{\substack{i=1\\j=2}}^n i"#).count == 9)
}

@Test func mathArrayHonorsColumnAlignmentAndRejectsUnsupportedSpecifications() throws {
    func origins(_ source: String) -> [CGPoint] {
        MathTypesetter.layout(source, size: 16, display: true).box.drawings.compactMap {
            if case .glyph(_, _, let point) = $0 { return point }
            return nil
        }
    }
    let points = origins(#"\begin{array}{lr}xx&x\\x&xx\\\end{array}"#)
    try #require(points.count == 6)
    #expect(points[0].x == points[3].x)
    #expect(abs(points[2].x - points[5].x) < 0.001)
    #expect(points[3].y < points[0].y)
    for source in [#"\begin{array}{l}x&y\end{array}"#, #"\begin{array}{c|r}x&y\end{array}"#, #"\not\unknown"#] {
        let attachment = MathAttachment(source: source, size: 16, display: true)
        #expect(attachment.attributed(color: .black).string == source)
    }
}

@Test func mathLabelsUseTextShapingWithoutDiscardingSurroundingMath() throws {
    let style = Typography()
    let source = #"M_{斜}=\text{向上次数}-\text{向下次数}"#
    let document = DocumentParser.parse("$\(source)$\n\n$$\(source)$$")
    let layout = DocumentTypesetter.layout(document, width: 500, style: style)
    var labels: [CTLine] = []
    layout.text.enumerateAttribute(.kasumiMath, in: NSRange(location: 0, length: layout.text.length)) { value, _, _ in
        guard let attachment = value as? MathAttachment else { return }
        for drawing in attachment.result.box.drawings {
            if case .text(let line, _) = drawing { labels.append(line) }
        }
    }
    #expect(labels.map { CTLineGetStringRange($0).length } == [1, 4, 4, 1, 4, 4])
    #expect(layout.textMap.matches(source).count == 2)
    for line in labels {
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            #expect(CTFontCopyPostScriptName(font) as String != "LastResort")
        }
    }
}

@Test func mathLabelDoesNotShiftFollowingSymbols() throws {
    let box = MathTypesetter.layout(#"\text{向上次数}\longrightarrow"#, size: 24, display: true, textStyle: Typography()).box
    guard case .glyph(_, _, let arrow) = box.drawings.last else {
        Issue.record("Expected an arrow after the label")
        return
    }
    func pixels(_ box: MathBox) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 96, height: 48, bitsPerComponent: 8, bytesPerRow: 96,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.translateBy(x: -arrow.x, y: 16)
        box.draw(in: context, color: CGColor(gray: 1, alpha: 1))
        return Data(bytes: try #require(context.data), count: 96 * 48)
    }
    var arrowOnly = box
    arrowOnly.drawings.removeFirst()
    let expected = try pixels(arrowOnly)
    let actual = try pixels(box)
    #expect(expected.contains { $0 > 128 })
    #expect(actual == expected)
}

@Test func adjacentEqualObjectsKeepSeparateSemanticCopiesAndOffsets() {
    let object = MathAttachment(source: "x_i", size: 16, display: false).attributed(color: .black)
    let string = NSMutableAttributedString(attributedString: object)
    string.append(object)
    string.append(NSAttributedString(string: " end"))
    let map = DocumentTextMap(string)
    #expect(map.string == "x_ix_i end")
    #expect(map.substring(in: NSRange(location: 0, length: 1)) == "x_i")
    #expect(map.substring(in: NSRange(location: 0, length: 2)) == "x_ix_i")
    #expect(map.matches("x_i") == [NSRange(location: 0, length: 1), NSRange(location: 1, length: 1)])
    #expect(map.semanticOffset(forRenderedOffset: 1) == 3)
    #expect(map.semanticOffset(forRenderedOffset: 3) == 7)
}
