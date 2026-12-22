import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing

@_spi(KasumiApp) @testable import KasumiMarkdown

#if canImport(AppKit)
    import AppKit
#else
    import UIKit
#endif

fileprivate struct PaginationSnapshot: Decodable {
    var atom_format: Format
    var items: [Item]
    struct Format: Decodable {
        var height: Double
        var range_semantics: String
    }
    struct Item: Decodable {
        var height: Double
        var count: Int
        var result: Result
    }
    struct Result: Decodable {
        var page_atom_counts: [Int]
        var boundary_weld_flags: [Int]
    }
}

@Test func nativePaginationPackingMatchesFrozenAtoms() throws {
    let root = testRepositoryURL
    let snapshot = try JSONDecoder().decode(
        PaginationSnapshot.self,
        from: Data(contentsOf: root.appendingPathComponent("fixtures/reference/Pagination.core.json")))
    #expect(snapshot.atom_format.range_semantics == "unverified")
    for item in snapshot.items {
        let h = snapshot.atom_format.height
        let bands = (0..<item.count).map {
            PaginationBand(
                range: Double($0) * h..<Double($0 + 1) * h, keepWithNext: item.result.boundary_weld_flags[$0] != 0)
        }
        let pages = try DocumentPaginator.pages(
            bands: bands, height: Double(item.count) * h, contentHeight: item.height)
        #expect(pages.map { Int(($0.range.upperBound - $0.range.lowerBound) / h) } == item.result.page_atom_counts)
    }
}

@Test func paginationNeverCutsAnOccupiedLineOrWeldedHeading() throws {
    let bands = (0..<10).map { PaginationBand(range: CGFloat($0 * 20)..<CGFloat(($0 + 1) * 20)) }
    let pages = try DocumentPaginator.pages(bands: bands, height: 200, contentHeight: 50)
    #expect(pages.map(\.range) == [0..<40, 40..<80, 80..<120, 120..<160, 160..<200])
    var headed = bands
    headed[1].keepWithNext = true
    let welded = try DocumentPaginator.pages(bands: headed, height: 200, contentHeight: 50)
    #expect(welded[0].range == 0..<20)
    #expect(welded[1].range == 20..<60)
    let giant = try DocumentPaginator.pages(bands: [PaginationBand(range: 0..<200)], height: 200, contentHeight: 100)
    #expect(giant.count == 1 && giant[0].scale == 0.5)
}

@Test func paginationSplitsQuotedListsWithoutScalingTheText() throws {
    let source = (1...12).map { "> - Item \($0)" }.joined(separator: "\n")
    let layout = DocumentTypesetter.layout(DocumentParser.parse(source), width: 300, style: Typography(), insets: .zero)
    let pages = try DocumentPaginator.pages(for: layout, contentHeight: 100)
    #expect(pages.count > 1)
    #expect(pages.allSatisfy { $0.scale == 1 })
    for paragraph in layout.paragraphs {
        let line = try #require(paragraph.paragraph.lines.first)
        let baseline = paragraph.origin.y + line.origin.y
        #expect(pages.contains { $0.range.lowerBound <= baseline - line.ascent && baseline + line.descent <= $0.range.upperBound })
    }
}

@Test func paginationKeepsAtLeastTwoProseLinesAcrossBreaks() throws {
    func ranges(prefix: CGFloat, lineHeights: [CGFloat], pageHeight: CGFloat) throws -> [Range<CGFloat>] {
        var bands: [PaginationBand] = prefix > 0 ? [.init(range: 0..<prefix)] : []
        var top = prefix
        for (index, height) in lineHeights.enumerated() {
            let line = PaginationBand.ProseLine(paragraph: 0, index: index, count: lineHeights.count)
            bands.append(.init(range: top..<(top + height), proseLine: line))
            top += height
        }
        return try DocumentPaginator.pages(bands: bands, height: top, contentHeight: pageHeight).map(\.range)
    }

    #expect(try ranges(prefix: 60, lineHeights: [20, 20, 20, 20], pageHeight: 80) == [0..<60, 60..<140])
    #expect(try ranges(prefix: 20, lineHeights: [20, 20, 20, 20], pageHeight: 80) == [0..<60, 60..<100])
    #expect(try ranges(prefix: 20, lineHeights: [20, 20, 20], pageHeight: 60) == [0..<20, 20..<80])
    #expect(
        try ranges(prefix: 0, lineHeights: Array(repeating: 20, count: 7), pageHeight: 60) == [
            0..<60, 60..<100, 100..<140
        ])
    #expect(try ranges(prefix: 0, lineHeights: [20, 20, 20], pageHeight: 40) == [0..<40, 40..<60])
    let tallLinePages = try ranges(prefix: 60, lineHeights: [15, 15, 75], pageHeight: 100)
    #expect(tallLinePages == [0..<90, 90..<165])
}

@Test func pdfPagesRetainEveryParagraphAndFooter() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let paragraphs = (0..<30).map { "Paragraph_\($0) has text that must survive pagination without missing words." }
    let source = "# Export Verification\n\n" + paragraphs.joined(separator: "\n\n")
    var options = PDFExportOptions()
    options.paperSize = CGSize(width: 360, height: 280)
    options.margins = DocumentInsets(top: 24, left: 24, bottom: 24, right: 24)
    options.footerTemplate = "{file} · {page} of {pages}"
    options.title = "Authored Export"
    let output = directory.appendingPathComponent("pages.pdf")
    try DocumentExport.writePDF(MarkdownDocument(markdown: source), style: RenderStyle(), options: options, to: output)
    let pdf = try #require(PDFDocument(url: output))
    #expect(pdf.pageCount > 2)
    let allText = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: " ")
    for index in 0..<30 {
        #expect(allText.components(separatedBy: "Paragraph_\(index) ").count == 2, "Paragraph \(index) once")
    }
    for word in ["survive", "pagination", "missing", "words"] {
        #expect(allText.components(separatedBy: word).count == 31, "Each paragraph's \(word) appears once")
    }
    for index in 0..<pdf.pageCount {
        let page = try #require(pdf.page(at: index))
        #expect(page.bounds(for: .mediaBox).size == options.paperSize)
        #expect(page.string?.contains("\(index + 1) of \(pdf.pageCount)") == true)
    }
}

@Test func pdfFontSizeOverrideChangesOutputAndRejectsInvalidSizes() throws {
    let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
    defer { try? FileManager.default.removeItem(at: output) }
    let document = MarkdownDocument(markdown: "Size comparison text")
    var options = PDFExportOptions()
    options.pageNumbers = false
    func textHeight(_ size: CGFloat) throws -> CGFloat {
        options.fontSize = size
        try DocumentExport.writePDF(document, style: RenderStyle(), options: options, to: output)
        let pdf = try #require(PDFDocument(url: output))
        let page = try #require(pdf.page(at: 0))
        let selection = try #require(pdf.findString("Size comparison text", withOptions: []).first)
        return selection.bounds(for: page).height
    }
    let small = try textHeight(10)
    let large = try textHeight(20)
    #expect(large > small * 1.5)
    options.fontSize = .nan
    #expect(throws: DocumentExportError.self) {
        try DocumentExport.writePDF(document, style: RenderStyle(), options: options, to: output)
    }
}

@Test func imageViewportExportKeepsRequestedGeometryAndScale() throws {
    let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: output) }
    let style = Typography()
    let layout = DocumentTypesetter.layout(
        DocumentParser.parse("# First\n\nSecond paragraph"), width: 400, style: style)
    // A short document still exports a full viewport, including blank paper.
    try DocumentExporter.writeImage(
        layout, style: style, scale: 2, region: CGRect(x: 0, y: 20, width: 400, height: 300), to: output)
    let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == 800 && image.height == 600)
    #expect(throws: DocumentExportError.self) {
        try DocumentExporter.writeImage(layout, style: style, scale: 1e20, to: output)
    }
    var options = PDFExportOptions()
    options.margins = DocumentInsets(top: 1000, left: 0, bottom: 0, right: 0)
    #expect(throws: DocumentExportError.self) {
        try DocumentExporter.writePDF(DocumentParser.parse("Text"), style: style, options: options, to: output)
    }
}

@Test func pdfHangingCommaPaintsIntoRightMargin() throws {
    // The first line fits 24 Han characters and a compressed half-em comma.
    // Justification hangs the comma beyond the measure; the second line is short.
    let document = DocumentParser.parse(String(repeating: "文", count: 24) + "，下文")
    var options = PDFExportOptions()
    options.fontSize = 20
    options.margins = DocumentInsets(top: 24, left: 24, bottom: 24, right: 24)
    options.paperSize = CGSize(width: 24 + 24.5 * 20 + 24, height: 160)
    options.pageNumbers = false
    let data = try DocumentExporter.pdfData(document, style: Typography(), options: options)
    let provider = try #require(CGDataProvider(data: data as CFData))
    let pdf = try #require(CGPDFDocument(provider))
    let page = try #require(pdf.page(at: 1))

    // Rasterize only the right margin. PDF text extraction sees clipped glyphs too.
    let width = Int(options.margins.right) * 2
    let height = Int(options.paperSize.height) * 2
    var pixels = [UInt8](repeating: 255, count: width * height)
    try pixels.withUnsafeMutableBytes { buffer in
        let context = try #require(
            CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.scaleBy(x: 2, y: 2)
        context.translateBy(x: options.margins.right - options.paperSize.width, y: 0)
        context.drawPDFPage(page)
    }
    #expect(pixels.contains { $0 < 128 })
}

@Test func nextPageTableBackgroundDoesNotLeakIntoPriorPage() throws {
    let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
    defer { try? FileManager.default.removeItem(at: output) }
    var options = PDFExportOptions()
    options.paperSize = CGSize(width: 360, height: 168)
    options.margins = DocumentInsets(top: 24, left: 24, bottom: 24, right: 24)
    options.pageNumbers = false
    let document = DocumentParser.parse(
        "Short text.\n\n# Heading\n\n| Feature | Status |\n|---|---|\n| Markdown | Ready |")
    try DocumentExporter.writePDF(document, style: Typography(), options: options, to: output)
    let pdf = try #require(CGPDFDocument(output as CFURL))
    #expect(pdf.numberOfPages >= 2)
    let first = try #require(pdf.page(at: 1))
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = try #require(
        CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    // In the old full-height clip, the next page's gray table header appeared
    // here despite its text and heading having moved to page two.
    context.translateBy(x: -180, y: -(168 - 130))
    context.drawPDFPage(first)
    #expect(pixel[0] >= 247 && pixel[1] >= 247 && pixel[2] >= 247)
}

@Suite struct ExportFileTests {
    @Test(arguments: [DocumentImageFormat.png, .jpeg])
    func fileImagesHaveCorrectEncodingGeometryAndPaper(format: DocumentImageFormat) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("image")
        let document = MarkdownDocument(
            markdown: "# Export\n\nTop text\n\n" + String(repeating: "Another paragraph.\n\n", count: 30) + "Last line")
        let style = RenderStyle(
            theme: DocumentTheme(
                id: "export-paper", name: "Export Paper", appearance: .light,
                document: ["paper": DocumentColor(red: 1, green: 0, blue: 0, alpha: 0.5)]))
        var options = ImageExportOptions()
        options.format = format
        options.scale = 1.5
        // Also exercise replacing a destination: the format does not depend on its extension.
        try Data("previous".utf8).write(to: output)
        try DocumentExport.writeImage(document, style: style, width: 320, options: options, to: output)
        let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == (format == .png ? "public.png" : "public.jpeg"))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let rendered = RenderedDocument(document, width: 320, style: style)
        #expect(image.width == 480)
        #expect(image.height == Int(ceil(rendered.size.height * options.scale)))
        #expect(image.height > image.width)
        // A paper corner must be filled, not JPEG's otherwise undefined alpha backdrop.
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(
            CGContext(
                data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // Rounded-up fractional-height edge rows must have full paper coverage too.
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        if format == .jpeg {
            #expect(
                pixel[0] >= 250 && abs(Int(pixel[1]) - 128) <= 4 && abs(Int(pixel[2]) - 128) <= 4,
                "Paper pixel: \(pixel)")
            #expect(pixel[3] == 255)
        } else {
            #expect(abs(Int(pixel[0]) - 128) <= 1 && pixel[1] == 0 && pixel[2] == 0, "Paper pixel: \(pixel)")
            #expect(abs(Int(pixel[3]) - 128) <= 1)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["image"])
    }

    @Test func imageBudgetAndInvalidQualityPreserveDestination() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("keep.png")
        let original = Data("keep this file".utf8)
        try original.write(to: output)
        let document = MarkdownDocument(markdown: "# Too large")
        var options = ImageExportOptions()
        options.maximumBitmapBytes = 4
        do {
            try DocumentExport.writeImage(document, style: RenderStyle(), width: 320, options: options, to: output)
            Issue.record("Expected the raw bitmap budget to reject this export")
        } catch DocumentExportError.imageTooLarge(let width, let height) {
            #expect(width == 640 && height > 0)
        }
        options.maximumBitmapBytes = 128 * 1024 * 1024
        options.jpegQuality = .nan
        #expect(throws: DocumentExportError.self) {
            try DocumentExport.writeImage(document, style: RenderStyle(), width: 320, options: options, to: output)
        }
        options.jpegQuality = 0.9
        #expect(throws: CocoaError.self) {
            try DocumentExport.writeImage(document, style: RenderStyle(), width: 320, options: options, to: folder)
        }
        #expect(try Data(contentsOf: output) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["keep.png"])
    }

    @Test func cancellingPreviewPDFSavePreservesDestination() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("keep.pdf")
        let original = Data("original".utf8)
        try original.write(to: output)
        let preview = try DocumentExport.pdf(MarkdownDocument(markdown: "Replacement"), style: RenderStyle())
        let task = Task.detached {
            try DocumentExport.writePDF(preview, to: output) { progress in
                if progress == .encoding { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try Data(contentsOf: output) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["keep.pdf"])
        try DocumentExport.writePDF(preview, to: output)
        #expect(try Data(contentsOf: output) == preview)
    }

    @Test(arguments: [true, false])
    func cancellationDuringDrawingPreservesDestination(pdf: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("keep")
        let original = Data("keep this file".utf8)
        try original.write(to: output)
        let document = MarkdownDocument(markdown: String(repeating: "Paragraph for cancellation.\n\n", count: 100))
        let task = Task.detached {
            let cancelOnProgress: DocumentExportProgressHandler = { progress in
                if case .rendering = progress { withUnsafeCurrentTask { $0?.cancel() } }
            }
            if pdf {
                var options = PDFExportOptions()
                options.paperSize = CGSize(width: 320, height: 200)
                options.margins = DocumentInsets(top: 20, left: 20, bottom: 20, right: 20)
                try DocumentExport.writePDF(
                    document, style: RenderStyle(), options: options, to: output, progress: cancelOnProgress)
            } else {
                try DocumentExport.writeImage(
                    document, style: RenderStyle(), width: 320, to: output, progress: cancelOnProgress)
            }
        }
        do {
            try await task.value
            Issue.record("Expected cancellation during drawing")
        } catch is CancellationError {}
        #expect(try Data(contentsOf: output) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["keep"])
    }
}

@Test func pdfLinkAnnotationsFollowWrappedTextAndResolveDestinations() throws {
    let externalLabel = String(repeating: "Click here ", count: 46).trimmingCharacters(in: .whitespaces)
    let document = MarkdownDocument(
        markdown: """
            [\(externalLabel)](guide.html)

            [Local heading](#caf%C3%A9) and [missing heading](#missing).

            A footnote link.[^sample]

            # Café

            Destination

            [العربية](https://example.com/rtl) adjacent

            [^sample]: Footnote body
            """, baseURL: URL(string: "https://example.com/docs/"))
    var options = PDFExportOptions()
    options.paperSize = CGSize(width: 260, height: 147)
    options.margins = .init(top: 14, left: 28, bottom: 17, right: 23)
    options.headerTemplate = "Header"
    options.pageNumbers = false
    let pdf = try #require(
        PDFDocument(
            data: DocumentExporter.pdfData(
                document.parsed, style: RenderStyle().typography, options: options)))
    let pages = (0..<pdf.pageCount).compactMap { pdf.page(at: $0) }
    var wrappedPages = 0
    var localLinks = 0
    var foundRTL = false
    for page in pages {
        let links = page.annotations.filter { $0.type == "Link" }
        let wrapped = links.filter { $0.url?.absoluteString == "https://example.com/docs/guide.html" }
        if !wrapped.isEmpty {
            wrappedPages += 1
            for annotation in wrapped {
                let sample = try #require(page.selection(for: annotation.bounds))
                #expect(sample.string?.contains("Click") == true || sample.string?.contains("here") == true)
            }
        }
        let internalLinks = links.filter { $0.url == nil }
        localLinks += internalLinks.count
        for annotation in internalLinks {
            let selection = try #require(page.selection(for: annotation.bounds)?.string)
            let target = try #require(annotation.destination ?? (annotation.action as? PDFActionGoTo)?.destination)
            let destinationPage = try #require(target.page)
            let targetText = selection.contains("Local heading") ? "Café" : "Footnote body"
            #expect(destinationPage.string?.contains(targetText) == true)
            #expect(target.point.y > options.margins.bottom)
        }
        for annotation in links {
            #expect(annotation.bounds.minX >= options.margins.left - 0.01)
            #expect(annotation.bounds.maxX <= options.paperSize.width - options.margins.right + 0.01)
            #expect(annotation.bounds.minY >= options.margins.bottom - 0.01)
            #expect(annotation.bounds.maxY <= options.paperSize.height - options.margins.top - 24 + 0.01)
        }
        if let rtl = links.first(where: { $0.url?.path == "/rtl" }) {
            foundRTL = true
            let selection = try #require(page.selection(for: rtl.bounds)?.string)
            #expect(!selection.isEmpty && !selection.contains("adjacent"), "PDFKit selection: \(selection)")
        }
    }
    #expect(wrappedPages > 1)
    #expect(localLinks == 2)
    #expect(foundRTL)
}

@Test(arguments: ["$", "$$"])
func twoColumnPDFFitsTheLastTermOfWideMath(delimiter: String) throws {
    // Only the final term paints. PDF text extraction also sees clipped glyphs.
    let source = delimiter + #"\hphantom{MMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMM}X"# + delimiter
    let document = DocumentParser.parse(source)
    var options = PDFExportOptions()
    options.fontSize = 9
    options.columnCount = 2
    options.margins = .init(top: 18, left: 18, bottom: 18, right: 18)
    options.pageNumbers = false
    let data = try DocumentExporter.pdfData(document, style: Typography(), options: options)
    let provider = try #require(CGDataProvider(data: data as CFData))
    let pdf = try #require(CGPDFDocument(provider))
    let page = try #require(pdf.page(at: 1))
    let right = (options.paperSize.width - options.columnGap) / 2
    var pixels = [UInt8](repeating: 255, count: 64 * 128)
    try pixels.withUnsafeMutableBytes { buffer in
        let context = try #require(
            CGContext(
                data: buffer.baseAddress, width: 64, height: 128, bitsPerComponent: 8, bytesPerRow: 64,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.scaleBy(x: 2, y: 2)
        context.translateBy(x: 32 - right, y: 64 - options.paperSize.height)
        context.drawPDFPage(page)
    }
    #expect(pixels.contains { $0 < 128 })
}

@Test func wideInlineMathStaysInsideIndentedParagraphsAndTableCells() throws {
    let formula = "$" + String(repeating: "x+", count: 30) + "y$"
    let document = DocumentParser.parse("Intro\n\n\(formula)\n\n| A | B |\n|---|---|\n| \(formula) | Text |")
    let style = Typography().applying(ProfileValues([.paraSeparation: .string("indent")]))
    let layout = DocumentTypesetter.layout(document, width: 220, style: style, insets: .zero)
    let equations = layout.paragraphs.filter { $0.paragraph.attributed.string == "\u{FFFC}" }
    try #require(equations.count == 2)
    #expect(equations[0].bounds.maxX <= 220.01)
    let neighbor = try #require(layout.paragraphs.first { $0.paragraph.attributed.string == "Text" })
    #expect(equations[1].bounds.maxX < neighbor.origin.x)
}

@Test func twoColumnPDFPairsSlicesAndPositionsLinks() throws {
    let document = MarkdownDocument(
        markdown: (0..<41).map { "[Row\($0)](https://example.com/\($0))" }.joined(separator: "\n\n"))
    var options = PDFExportOptions()
    options.paperSize = CGSize(width: 200, height: 180)
    options.margins = .init(top: 20, left: 20, bottom: 20, right: 20)
    options.footerTemplate = "{page} of {pages}"
    func render() throws -> PDFDocument {
        let data = try DocumentExporter.pdfData(document.parsed, style: RenderStyle().typography, options: options)
        return try #require(PDFDocument(data: data))
    }
    let single = try render()
    options.columnCount = 2
    options.columnGap = 20
    options.paperSize.width = 380
    let pdf = try render()
    #expect(pdf.pageCount == (single.pageCount + 1) / 2)
    for index in 0..<pdf.pageCount {
        let page = try #require(pdf.page(at: index))
        #expect(page.string?.contains("\(index + 1) of \(pdf.pageCount)") == true)
        for column in 0..<2 {
            let slice = index * 2 + column
            let expected = slice < single.pageCount ? single.page(at: slice)!.annotations : []
            let actual = page.annotations.filter { ($0.bounds.midX < 190) == (column == 0) }
            #expect(!expected.isEmpty || slice >= single.pageCount)
            #expect(actual.map(\.url) == expected.map(\.url))
            for (link, original) in zip(actual, expected) {
                #expect(abs(link.bounds.minX - original.bounds.minX - CGFloat(column * 180)) < 0.01)
                #expect(abs(link.bounds.minY - original.bounds.minY) < 0.01)
            }
        }
    }
    options.columnGap = 340
    #expect(throws: DocumentExportError.self) { try render() }
    options.columnCount = 0
    #expect(throws: DocumentExportError.self) { try render() }
}

@Test func twoColumnPDFKeepsRightColumnDestinationsAndCodeCaptions() throws {
    let headings = (0..<8).map { "# Title\($0)\n\n[Jump](#title\($0))" }
    let lines = (0..<40).map { String(format: "item_%03d", $0) }
    let source = headings.joined(separator: "\n\n") + "\n\n```swift\n" + lines.joined(separator: "\n") + "\n```"
    var options = PDFExportOptions()
    options.columnCount = 2
    options.paperSize = CGSize(width: 460, height: 180)
    options.margins = .init(top: 16, left: 16, bottom: 16, right: 16)
    options.pageNumbers = false
    let style = RenderStyle(codeBlockStyle: ReaderCodeBlockStyle.exporting)
    let data = try DocumentExporter.pdfData(
        MarkdownDocument(markdown: source).parsed, style: style.typography, options: options)
    let pdf = try #require(PDFDocument(data: data))
    let pages = (0..<pdf.pageCount).compactMap { pdf.page(at: $0) }
    let destinations = pages.flatMap(\.annotations).compactMap {
        $0.destination ?? ($0.action as? PDFActionGoTo)?.destination
    }
    #expect(destinations.count == headings.count)
    #expect(destinations.contains { $0.point.x > options.paperSize.width / 2 })
    let text = pages.compactMap(\.string).joined(separator: "\n")
    for line in lines { #expect(text.components(separatedBy: line).count == 2) }
    #expect(pages.contains { ($0.string ?? "").components(separatedBy: "Swift").count == 3 })
}

@Suite struct CompactExportTests {
    private let columnWidth: CGFloat = 272

    private func layout(
        _ source: String, paragraphs: TypographySpacing.ParagraphStyle = .indented
    ) throws -> DocumentLayout {
        var configuration = try #require(ExportPreset.builtins(for: .pdf).first { $0.id == "hyper" }).configuration
        configuration.spacing?.paragraphStyle = paragraphs
        var style = configuration.resolvedStyle(RenderStyle()).typography
        style.limitWidth = false
        return DocumentTypesetter.layout(DocumentParser.parse(source), width: columnWidth, style: style, insets: .zero)
    }

    private func baselines(_ layout: DocumentLayout) -> [CGFloat] {
        layout.paragraphs.filter { !$0.isMarker }.flatMap { item in
            item.paragraph.lines.map { item.origin.y + $0.origin.y }
        }
    }

    @Test func listItemsAndHanLinesFollowTheRequestedLineSpacing() throws {
        let text = String(repeating: "计算机硬件由存储器和运算器组成", count: 4)
        let layout = try layout("- \(text)\n- 第二代\n  - 晶体管\n- 第三代\n- 第四代")
        let positions = baselines(layout)
        #expect(positions.count > 6)
        for (above, below) in zip(positions, positions.dropFirst()) { #expect(abs(below - above - 9 * 1.25) < 0.01) }

        // Declared Han heights overlap here; the lines must still paginate apart.
        let pages = try DocumentPaginator.pages(for: layout, contentHeight: 36)
        #expect(pages.count > 2 && pages.allSatisfy { $0.scale == 1 })
    }

    /// Extra space before each line after the first, in ems, with each paragraph style.
    @Test(arguments: [
        ("text\n\n- a\n- b\n  - c\n- d\n\ntext", [0.75, 0, 0, 0, 0.75], [0.75, 0, 0, 0, 0.75]),
        ("1. a\r\n2. b\r\n\r\n3. c", [0.75, 0.75], [0, 0]),
        ("- a\n  - b\n  - c\n\n- d\n\n  e", [0, 0, 0.75, 0.75], [0, 0, 0, 0.75]),
        ("> - a\n> - b", [0], [0]), ("> - a\n>\n> - b", [0.75], [0])
    ])
    func listsStandApartAndOnlyLooseItemsAreSpacedLikeParagraphs(
        source: String, spaced: [Double], indented: [Double]
    ) throws {
        for (style, gaps) in [(TypographySpacing.ParagraphStyle.spaced, spaced), (.indented, indented)] {
            let positions = baselines(try layout(source, paragraphs: style))
            let extra = zip(positions, positions.dropFirst()).map { Double($1 - $0) / 9 - 1.25 }
            #expect(extra.count == gaps.count)
            for (gap, expected) in zip(extra, gaps) { #expect(abs(gap - expected) < 0.01) }
        }
    }

    @Test(arguments: [
        "- 最大正非规格化数：$(0.111 \\cdots 1)_2 \\times 2^{-126} = (1-2^{-23}) \\times 2^{-126} = 2^{-126}-2^{-149}$",
        "- 总线使用方式： ![](data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHdpZHRoPSI2MDAiIGhlaWdodD0iNjAiPjxyZWN0IHdpZHRoPSI2MDAiIGhlaWdodD0iNjAiLz48L3N2Zz4=)"
    ])
    func wideAttachmentsDoNotStackTheTextBeforeThem(source: String) throws {
        let item = try #require(try layout(source).paragraphs.last)
        #expect(item.paragraph.lines.count == 2)
        #expect(item.paragraph.lines.allSatisfy { $0.width <= columnWidth })
        #expect(!item.paragraph.attributed.string.contains("unavailable"))
    }

    @Test func markersFollowTextBesideATallImage() throws {
        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="60" height="90"/>"#.utf8).base64EncodedString()
        let layout = try layout("1. text ![](data:image/svg+xml;base64,\(svg))")
        let lines = layout.paragraphs.map { $0.origin.y + $0.paragraph.lines[0].origin.y }
        #expect(lines.count == 2 && lines[1] > 80)
        #expect(abs(lines[0] - lines[1]) < 0.01)
    }

    @Test func wideTablesShrinkInsteadOfBreakingWordsAndShareBaselines() throws {
        let headers = ["指令", "RegDst", "ALUSrc", "ALUctr", "MemWr", "ExtOp", "RegWr", "MemtoReg", "Branch", "Jump"]
        let row = ["addiu", "0", "1", "ADDU", "0", "1", "1", "0", "0", "0"]
        let source = [headers, headers.map { _ in "---" }, row].map { "| " + $0.joined(separator: " | ") + " |" }
        let layout = try layout(source.joined(separator: "\n"))
        #expect(layout.paragraphs.allSatisfy { $0.paragraph.lines.count == 1 })
        let cells = layout.paragraphs.prefix(headers.count)
        for (left, right) in zip(cells, cells.dropFirst()) { #expect(left.bounds.maxX < right.origin.x) }
        #expect(Set(cells.map { (($0.origin.y + $0.paragraph.lines[0].origin.y) * 100).rounded() }).count == 1)
    }

    @Test func leadInsStayWithTablesAndContinuedTablesRepeatTheirHeader() throws {
        let rows = (1...12).map { "| \($0) | 行 |" }.joined(separator: "\n")
        let layout = try layout("第一段。\n\n第二段。\n\n控制信号：\n\n| 序号 | 含义 |\n| --- | --- |\n\(rows)")
        let leadIn = layout.paragraphs[2]
        // Room for the lead-in and the header, but not for the first row.
        let pages = try DocumentPaginator.pages(for: layout, contentHeight: leadIn.origin.y + 45)
        #expect(abs(pages[0].range.upperBound - leadIn.origin.y) < 1)
        #expect(pages[1].continuationHeader == nil)
        #expect(pages.count > 2 && pages.dropFirst(2).allSatisfy { $0.continuationHeader != nil })
        #expect(pages.allSatisfy { $0.scale == 1 })
    }
}
