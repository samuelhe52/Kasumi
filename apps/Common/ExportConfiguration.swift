import Foundation
import KasumiMarkdown

struct ExportConfiguration: Equatable, Codable, Sendable {
    var format: ReaderExportFormat
    var themeID: String?
    var appearance: DocumentTheme.Appearance?
    var typographyID: String?
    var fontSize: Double?
    var spacing: TypographySpacing?
    var codeBackground = true
    var codeCaptions = true
    var compactCode = false

    var paper = PaperPreset.a4
    var margin = 72.0
    var columns = 1
    var gap = 14.0
    var pageNumbers = true

    var width = 600.0
    var scale = 2.0
    static let scales: [Double] = [1, 2, 3]

    var outputWidth: Double {
        get { ceil(width * scale) }
        set {
            let ratio = newValue / width
            // Rendering rounds up, including floating-point overshoot.
            scale = ratio * width > newValue ? ratio.nextDown : ratio
        }
    }
    var quality = 90.0
    enum Measure: String, Codable { case reader, full, custom }
    var measure = Measure.reader
    var limit = 600.0
    enum Padding: String, Codable { case reader, uniform, individual }
    var padding = Padding.reader
    var top = 24.0
    var bottom = 24.0
    var left = 24.0
    var right = 24.0

    func typography(_ reader: RenderStyle) -> TypographyPreset {
        TypographyPreset.builtin.first { $0.id == typographyID } ?? reader.preset
    }

    func resolvedStyle(_ reader: RenderStyle) -> RenderStyle {
        var style = reader
        let pair =
            DocumentThemePair.builtin.first { $0.id == themeID }
            ?? DocumentThemePair.builtin.first { $0.light.id == reader.theme.id || $0.dark.id == reader.theme.id }
        if let pair {
            style.theme = (appearance ?? reader.theme.appearance) == .dark ? pair.dark : pair.light
        }
        let preset = typography(reader)
        style.preset = spacing.map(preset.applyingSpacing) ?? preset
        let size: CGFloat =
            fontSize.map { CGFloat($0) }
            ?? (format == .pdf ? preset.printFontSize : reader.fontSize ?? preset.defaultFontSize)
        style.fontSize = size
        var code = ReaderCodeBlockStyle.exporting(fontSize: size)
        if !codeCaptions {
            code.caption = nil
            code.padding.top = code.padding.bottom
        }
        if compactCode { code.padding = .init(top: codeCaptions ? 0 : 4, left: 6, bottom: 4, right: 6) }
        code.drawsBackground = codeBackground
        style.codeBlockStyle = code
        if format != .pdf {
            switch padding {
            case .reader: break
            case .uniform: style.insets = .init(top: top, left: top, bottom: top, right: top)
            case .individual: style.insets = .init(top: top, left: left, bottom: bottom, right: right)
            }
            switch measure {
            case .reader: break
            case .full: style.widthLimit = nil
            case .custom: style.widthLimit = limit
            }
        }
        return style
    }

    func pdfOptions(title: String) -> PDFExportOptions {
        var options = PDFExportOptions()
        options.title = title
        options.paperSize = paper.size
        options.margins = .init(top: margin, left: margin, bottom: margin, right: margin)
        options.fontSize = fontSize.map { CGFloat($0) }
        options.pageNumbers = pageNumbers
        options.columnCount = columns
        options.columnGap = gap
        return options
    }

    var imageOptions: ImageExportOptions {
        var options = ImageExportOptions()
        options.format = format == .jpg ? .jpeg : .png
        options.scale = scale
        options.jpegQuality = quality / 100
        return options
    }

    mutating func resetAppearance() {
        themeID = nil
        appearance = nil
        typographyID = nil
        spacing = nil
        fontSize = nil
        codeBackground = true
        codeCaptions = true
        compactCode = false
    }
}

struct ExportPreset: Codable, Equatable, Identifiable {
    let id: String
    var name: String
    var configuration: ExportConfiguration

    static func builtins(for format: ReaderExportFormat) -> [Self] {
        let reader = ExportConfiguration(format: format)
        var result = [Self(id: "reader", name: "Reader", configuration: reader)]
        if format == .pdf {
            func printPreset(
                _ id: String, _ name: String, size: Double, margin: Double, lineSpacing: Double,
                twoColumns: Bool = false
            ) -> Self {
                var pdf = reader
                pdf.themeID = "mono"
                pdf.appearance = .light
                pdf.typographyID = "serif"
                pdf.fontSize = size
                pdf.margin = margin
                var spacing = TypographyPreset.default.spacing
                spacing.lineSpacing = lineSpacing
                if twoColumns {
                    pdf.columns = 2
                    pdf.pageNumbers = false
                    pdf.codeCaptions = false
                    pdf.compactCode = true
                    spacing.paragraphStyle = .indented
                    spacing.headingSpaceBefore = 0.4
                    spacing.headingSpaceAfter = 0.2
                }
                pdf.spacing = spacing
                return Self(id: id, name: name, configuration: pdf)
            }
            result += [
                printPreset("print", "Print", size: 11, margin: 54, lineSpacing: 1.5),
                printPreset("compact", "Compact", size: 10, margin: 28, lineSpacing: 1.35),
                printPreset("hyper", "Hyper Compact", size: 9, margin: 18, lineSpacing: 1.25, twoColumns: true)
            ]
        } else {
            var image = reader
            image.padding = .uniform
            if format == .jpg {
                image.width = 540
                image.fontSize = 17
                result.append(Self(id: "share", name: "Share", configuration: image))
            } else {
                image.width = 800
                image.scale = 3
                image.top = 40
                result.append(Self(id: "high", name: "High Resolution", configuration: image))
            }
        }
        return result
    }
}

struct ExportDraft: Codable, Equatable {
    var presetID = "reader"
    var configuration: ExportConfiguration
}

struct ExportLibrary: Codable {
    static let key = "export.library.v1"
    var saved: [ExportPreset] = []
    var recent: [String: ExportDraft] = [:]
    var format = ReaderExportFormat.pdf

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key) else { return Self() }
        let decoder = JSONDecoder()
        if let value = try? decoder.decode(Self.self, from: data) { return value }

        // Preserve the original before any later save and salvage independent records.
        let backup = key + ".unreadable"
        if defaults.data(forKey: backup) == nil { defaults.set(data, forKey: backup) }
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return Self() }
        func recover<T: Decodable>(_ record: Any) -> T? {
            guard let data = try? JSONSerialization.data(withJSONObject: record, options: .fragmentsAllowed) else {
                return nil
            }
            return try? decoder.decode(T.self, from: data)
        }
        var recovered = Self()
        recovered.saved = (raw["saved"] as? [Any] ?? []).compactMap { recover($0) }
        recovered.recent = (raw["recent"] as? [String: Any] ?? [:]).compactMapValues { recover($0) }
        recovered.format = (raw["format"] as? String).flatMap(ReaderExportFormat.init(rawValue:)) ?? .pdf
        return recovered
    }

    func store(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}
