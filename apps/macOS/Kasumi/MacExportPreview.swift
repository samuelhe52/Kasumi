import KasumiMarkdown
import PDFKit
import SwiftUI

struct MacExportRequest: Equatable, Sendable {
    let revision: UUID
    let title: String
    let style: RenderStyle
    let configuration: MacExportConfiguration

    func render(_ document: MarkdownDocument) async throws -> ExportContent {
        try Task.checkCancellation()
        let config = configuration
        if config.format != .pdf, config.width - style.insets.left - style.insets.right < 20 {
            throw DocumentExportError.invalidGeometry
        }
        await DocumentExport.preloadImages(document)
        try Task.checkCancellation()
        if config.format == .pdf {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
            defer { try? FileManager.default.removeItem(at: url) }
            try DocumentExport.writePDF(document, style: style, options: config.pdfOptions(title: title), to: url)
            return .pdf(try Data(contentsOf: url, options: .mappedIfSafe))
        }
        let layout = RenderedDocument(document, width: config.width, style: style)
        let width = Int(ceil(layout.size.width * config.scale))
        let height = Int(ceil(layout.size.height * config.scale))
        guard width > 0, height > 0 else { throw DocumentExportError.invalidGeometry }
        guard width <= 32768, height <= 32768, width * height * 4 <= config.imageOptions.maximumBitmapBytes else {
            throw DocumentExportError.imageTooLarge(width: width, height: height)
        }
        return .image(layout, width: width, height: height)
    }
}

enum ExportContent: Sendable {
    case pdf(Data)
    case image(RenderedDocument, width: Int, height: Int)
}

@MainActor
struct MacExportPreview: Identifiable {
    let id = UUID()
    let request: MacExportRequest
    let content: ExportContent
    let pdf: PDFDocument?

    init(request: MacExportRequest, content: ExportContent) throws {
        self.request = request
        self.content = content
        if case .pdf(let data) = content {
            guard let document = PDFDocument(data: data) else { throw DocumentExportError.cannotCreatePDF }
            pdf = document
        } else {
            pdf = nil
        }
    }

    var summary: String {
        switch content {
        case .pdf:
            let config = request.configuration
            let count = pdf?.pageCount ?? 0
            return
                "\(count) \(count == 1 ? "page" : "pages") · \(config.paper.label) · \(config.columns == 1 ? "1 column" : "2 columns")"
        case .image(_, let width, let height):
            let bytes = ByteCountFormatter.string(fromByteCount: Int64(width * height * 4), countStyle: .memory)
            return "\(width) × \(height) px · \(bytes) bitmap"
        }
    }
}

struct MacExportCanvas: View {
    let preview: MacExportPreview
    let delegate: PDFViewDelegate
    @State private var pdfView = PDFView()
    @State private var page = 1
    @State private var zoom: CGFloat?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(spacing: 0) {
            if let pdf = preview.pdf {
                PDFCanvas(view: pdfView, pdf: pdf, delegate: delegate)
                    .onReceive(NotificationCenter.default.publisher(for: .PDFViewPageChanged, object: pdfView)) { _ in
                        if let current = pdfView.currentPage, current.document === pdf {
                            page = pdf.index(for: current) + 1
                        }
                    }
            } else if case .image(let layout, let width, let height) = preview.content {
                GeometryReader { proxy in
                    let factor = zoom ?? max(1, proxy.size.width - 32) / CGFloat(width)
                    ScrollView([.horizontal, .vertical]) {
                        // Encode only visible strips, at most at the requested pixel density.
                        let stride = max(1, min(1024, 2_000_000 / width))
                        LazyVStack(spacing: 0) {
                            ForEach(0..<((height + stride - 1) / stride), id: \.self) { i in
                                let row = i * stride
                                let count = min(stride, height - row)
                                ImageStrip(
                                    layout: layout, options: preview.request.configuration.imageOptions,
                                    row: row, count: count, density: min(1, factor * displayScale)
                                )
                                .frame(width: CGFloat(width) * factor, height: CGFloat(count) * factor)
                            }
                        }
                        .id(preview.id)
                        .padding(16)
                        .frame(minWidth: proxy.size.width, minHeight: proxy.size.height)
                    }
                }
            }
            Divider()
            HStack(spacing: 12) {
                if let pdf = preview.pdf {
                    Button("Previous Page", systemImage: "chevron.left") { pdfView.goToPreviousPage(nil) }
                        .disabled(page <= 1)
                    Text("\(page) / \(pdf.pageCount)").monospacedDigit()
                    Button("Next Page", systemImage: "chevron.right") { pdfView.goToNextPage(nil) }
                        .disabled(page >= pdf.pageCount)
                    Spacer()
                    Button("Zoom Out", systemImage: "minus.magnifyingglass") { pdfView.zoomOut(nil) }
                    Button("Fit Page", systemImage: "arrow.down.left.and.arrow.up.right") { pdfView.autoScales = true }
                    Button("Fit Width", systemImage: "arrow.left.and.right") {
                        guard let width = pdfView.currentPage?.bounds(for: .mediaBox).width else { return }
                        pdfView.autoScales = false
                        pdfView.scaleFactor = max(1, pdfView.bounds.width - 24) / width
                    }
                    Button("Zoom In", systemImage: "plus.magnifyingglass") { pdfView.zoomIn(nil) }
                } else if case .image(_, let width, _) = preview.content {
                    GeometryReader { proxy in
                        let fit = (proxy.size.width - 8) / CGFloat(width)
                        HStack {
                            Button("Zoom Out", systemImage: "minus.magnifyingglass") {
                                zoom = max(0.01, (zoom ?? fit) / 1.25)
                            }
                            Button("Fit Width") { zoom = nil }.labelStyle(.titleOnly)
                            Button("Actual Pixels") { zoom = 1 / displayScale }.labelStyle(.titleOnly)
                            Button("Zoom In", systemImage: "plus.magnifyingglass") {
                                zoom = min(8, (zoom ?? fit) * 1.25)
                            }
                        }.frame(maxWidth: .infinity)
                    }.frame(height: 22)
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding(12)
            .background(.bar)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}

private struct PDFCanvas: NSViewRepresentable {
    let view: PDFView
    let pdf: PDFDocument
    let delegate: PDFViewDelegate
    func makeNSView(context: Context) -> PDFView {
        view.delegate = delegate
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        guard view.document !== pdf else { return }
        let old = view.currentPage.flatMap { view.document?.index(for: $0) } ?? 0
        let scale = view.scaleFactor
        let fit = view.autoScales
        view.document = pdf
        if !fit { view.scaleFactor = scale }
        if let page = pdf.page(at: min(old, pdf.pageCount - 1)) { view.go(to: page) }
    }
}

private struct ImageStrip: View {
    let layout: RenderedDocument
    let options: ImageExportOptions
    let row: Int
    let count: Int
    let density: CGFloat
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable()
            } else if failed {
                Text("Preview unavailable")
            } else {
                Color.clear
            }
        }
        .task(id: density) {
            let task = Task.detached(priority: .userInitiated) { [layout, options, row, count, density] in
                let scale = options.scale * density
                let region = CGRect(
                    x: 0, y: CGFloat(row) / options.scale, width: layout.size.width,
                    height: CGFloat(count) / options.scale)
                switch options.format {
                case .png: return try DocumentExport.png(layout, scale: scale, region: region)
                case .jpeg:
                    return try DocumentExport.jpeg(layout, scale: scale, quality: options.jpegQuality, region: region)
                }
            }
            let data = await withTaskCancellationHandler {
                try? await task.value
            } onCancel: {
                task.cancel()
            }
            guard !Task.isCancelled else { return }
            image = data.flatMap { NSImage(data: $0) }
            failed = image == nil
        }
        .onDisappear { image = nil }
    }
}
