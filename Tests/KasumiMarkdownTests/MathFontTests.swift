import CoreText
import Foundation
import Testing

@testable import KasumiMarkdown

@Test func bundledMathFaceUsesReferenceFontMetrics() {
    let font = MathFont.font(size: 20)
    #expect(CTFontCopyPostScriptName(font) as String == "NewCMMath-Regular")
    #expect(CTFontGetUnitsPerEm(font) == 1000)
    #expect(FileManager.default.fileExists(atPath: MathFont.resourceURL.path))
    // Independent design-unit values read from the shipped font's MATH table
    // with fontTools. These catch wrong offsets, signedness, and em scaling.
    let m = MathFont.metrics(size: 20)
    #expect(m.scriptPercentScaleDown == 0.7)
    #expect(m.scriptScriptPercentScaleDown == 0.5)
    #expect(m.axisHeight == 5)
    #expect(m.fractionRuleThickness == 0.8)
    #expect(abs(m.fractionNumeratorDisplayStyleShiftUp - 13.54) < 0.000001)
    #expect(m.fractionDenominatorDisplayStyleShiftDown == 13.72)
    #expect(abs(m.radicalKernAfterDegree + 11.12) < 0.000001)
    #expect(m.radicalDegreeBottomRaisePercent == 0.6)
    #expect(MathFont.metrics(size: 40).fractionRuleThickness == m.fractionRuleThickness * 2)
}

@Test func mathVariantsChooseFontGlyphsBeforeStretching() throws {
    let face = MathFont.font(size: 20)
    var character: UniChar = 0x28
    var glyph: CGGlyph = 0
    #expect(CTFontGetGlyphsForCharacters(face, &character, &glyph, 1))
    let small = try #require(MathFont.verticalVariant(glyph: glyph, minimumHeight: 10, size: 20))
    let tall = try #require(MathFont.verticalVariant(glyph: glyph, minimumHeight: 35, size: 20))
    #expect(small.glyph == glyph)
    #expect(small.advance == 19.94)
    #expect(tall.glyph != glyph)
    #expect(tall.advance == 35.86)
    let largest = try #require(MathFont.verticalVariant(glyph: glyph, minimumHeight: 500, size: 20))
    #expect(largest.advance == 59.82)
    #expect(largest.advance < 500)  // Signals that a glyph assembly is required.
    #expect(MathFont.verticalVariant(glyph: glyph, minimumHeight: .infinity, size: 20) == nil)
}

@Test(arguments: MathFontChoice.allCases)
func tallMatrixDelimitersEncloseAllRowsWithContinuousJoins(face: MathFontChoice) throws {
    let size: CGFloat = 20
    let axis = MathFont.metrics(size: size, face: face).axisHeight
    let rows = #"1&2&3&4\\5&6&7&8\\9&8&7&6\\5&4&3&2"#
    let font = MathFont.font(size: size, face: face)
    let matrix = MathTypesetter.layout(
        "\\begin{matrix}\(rows)\\end{matrix}", size: size, display: true, options: .init(font: face))
    for (environment, left, right) in [("bmatrix", "⎡⎣", "⎤⎦"), ("pmatrix", "⎛⎝", "⎞⎠"), ("Bmatrix", "⎧⎩", "⎫⎭")] {
        let source = "\\begin{\(environment)}\(rows)\\end{\(environment)}"
        let result = MathTypesetter.layout(source, size: size, display: true, options: .init(font: face))
        #expect(result.diagnostics.isEmpty)
        let box = result.box
        let glyphs = box.drawings.compactMap { drawing -> (glyph: CGGlyph, x: CGFloat, ink: CGRect)? in
            guard case .glyph(let font, var glyph, let point) = drawing else { return nil }
            let bounds = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, nil, 1)
            return (glyph, point.x, bounds.offsetBy(dx: point.x, dy: point.y))
        }
        let rightX = try #require(glyphs.map(\.x).max())
        let cells = glyphs.filter { $0.x > 0 && $0.x < rightX }
        #expect(cells.count == 16)
        let body = cells.reduce(CGRect.null) { $0.union($1.ink) }
        for (x, caps) in [(0, left), (rightX, right)] {
            let column = glyphs.filter { $0.x == x }.sorted { $0.ink.minY < $1.ink.minY }
            var expected = [CGGlyph](repeating: 0, count: 2)
            #expect(CTFontGetGlyphsForCharacters(font, Array(caps.utf16), &expected, 2))
            #expect(column.last?.glyph == expected[0])
            #expect(column.first?.glyph == expected[1])
            let parts = column.map(\.ink)
            let ink = parts.reduce(CGRect.null) { $0.union($1) }
            #expect(abs(ink.height - matrix.box.height) < 0.0001)
            #expect(ink.maxY > body.maxY && ink.minY < body.minY)
            #expect(ink.minX >= 0 && ink.maxX <= box.width)
            #expect(abs(ink.midY - axis) < 0.0001)
            #expect(abs(ink.maxY - box.ascent) < 0.0001)
            #expect(abs(ink.minY + box.descent) < 0.0001)
            if environment == "Bmatrix" {
                let middle = try #require(parts.dropFirst(parts.count / 2).first)
                #expect(abs(middle.midY - axis) < 0.0001)
            }
            for (lower, upper) in zip(parts, parts.dropFirst()) {
                // The bundled faces specify 20 (NewCM) and 30 (Pagella)
                // design units of minimum overlap per 1000-unit em.
                let minimum = size * (face == .pagellaMath ? 0.03 : 0.02)
                #expect(lower.intersection(upper).height >= minimum - 0.0001)
            }
        }
    }
}

@Test func malformedMathTablesFailWithoutOutOfBoundsReads() throws {
    let face = MathFont.font(size: 20)
    let original = try #require(CTFontCopyTable(face, CTFontTableTag(0x4D41_5448), []) as Data?)
    for size in [0, 1, 4, 9, 64, 213] {
        #expect(OpenTypeMathTable(data: original.prefix(size)) == nil)
    }
    var badOffset = original
    badOffset[4] = 0xFF
    badOffset[5] = 0xFF
    #expect(OpenTypeMathTable(data: badOffset) == nil)
    // A correct required constants table with a truncated variants table
    // remains usable; its optional glyph query must return no result.
    let constants = Int(original[4]) << 8 | Int(original[5])
    let truncated = try #require(OpenTypeMathTable(data: original.prefix(constants + 214)))
    #expect(truncated.constantInt16(at: 12) == 250)
    #expect(truncated.variants(glyph: 9, vertical: true).isEmpty)
    #expect(truncated.verticalAssembly(glyph: 9, scale: 1) == nil)
    let parenthesis = try #require(MathFont.verticalAssembly(glyph: 9, size: 20))
    #expect(parenthesis.fit(height: .greatestFiniteMagnitude) == nil)
    #expect(parenthesis.fit(height: .infinity) == nil)
    #expect(truncated.glyphValue(glyph: 9, infoOffset: 0) == nil)
}

@Test func mathScriptsUseOpticalVariantsAtBothLevels() {
    let face = MathFont.font(size: 16)
    var character: UniChar = 0x32
    var glyph: CGGlyph = 0
    #expect(CTFontGetGlyphsForCharacters(face, &character, &glyph, 1))
    #expect(glyph == 19)
    #expect(MathFont.scriptVariant(glyph: glyph, level: 0) == glyph)
    #expect(MathFont.scriptVariant(glyph: glyph, level: 1) == 4902)
    #expect(MathFont.scriptVariant(glyph: glyph, level: 2) == 4495)
    #expect(MathFont.scriptVariant(glyph: glyph, level: 10) == 4495)
    #expect(OpenTypeScriptVariants(data: Data([0, 1])) == nil)
}
