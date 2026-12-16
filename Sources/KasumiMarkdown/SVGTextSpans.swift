import Foundation

/// SwiftDraw flattens ordinary <text>, but its <textPath> renderer shapes nested
/// runs with Core Text and emits glyph outlines in paint order. Give each SVG
/// text chunk a straight baseline so SwiftDraw also owns font lookup, the CSS
/// cascade, anchoring, transforms and clipping. Never overlay text on the raster.
final class SVGTextSpans: NSObject, XMLParserDelegate {
    static func prepare(_ data: Data) -> Data {
        guard data.range(of: Data("<tspan".utf8)) != nil else { return data }
        let writer = SVGTextSpans()
        writer.output.reserveCapacity(data.count)
        let parser = XMLParser(data: data)
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = writer
        guard parser.parse(), writer.changed else { return data }
        return Data(writer.output.utf8)
    }

    private var output = ""
    private var changed = false
    private var viewports: [CGSize] = []
    private var label: Label?

    // Only buffer the current <text>. An absolute position inside it starts a
    // new, independently anchored chunk, retaining any enclosing span styles.
    private final class Label {
        var opening: String
        var identified: [String: String]?
        var grouped = false
        var position: CGPoint
        var anchor: String?
        var content = ""
        var spans: [(tag: String, anchor: String?)] = []
        var hasSpan = false
        var hasCharacters = false
        var passthrough = false

        init(opening: String, position: CGPoint) {
            self.opening = opening
            self.position = position
        }

        func emit(into output: inout String, viewport: CGSize) {
            output += opening
            if hasSpan && !passthrough {
                // A glyph off either end of a textPath is discarded. Leave room
                // on both sides of the anchor, including for scaled content.
                let reach = max(8192, viewport.width, abs(position.x))
                output += "<textPath path=\"M \(position.x - reach) \(position.y) h \(2 * reach)\" startOffset=\"50%\""
                if let anchor { output += " text-anchor=\"\(anchor)\"" }
                output += ">"
                output += content
                for _ in spans { output += "</tspan>" }
                output += "</textPath>"
            } else {
                output += content
            }
            output += "</text>"
        }
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String]
    ) {
        // Reopening enclosing styles for positioned spans can expand the input.
        guard output.utf8.count + (label?.content.utf8.count ?? 0) <= DocumentImageStore.maximumBytes else {
            parser.abortParsing()
            return
        }
        let viewport = viewports.last ?? .zero
        switch name {
        case "svg":
            let box = attributes["viewBox"]?.split(whereSeparator: { $0.isWhitespace || $0 == "," })
            if let box, box.count == 4, let w = Double(box[2]), let h = Double(box[3]), w.isFinite, h.isFinite {
                viewports.append(CGSize(width: w, height: h))
            } else {
                viewports.append(CGSize(
                    width: length(attributes["width"], viewport.width) ?? viewport.width,
                    height: length(attributes["height"], viewport.height) ?? viewport.height))
            }
        case "text":
            guard label == nil else { parser.abortParsing(); return }
            guard let x = length(attributes["x"] ?? "0", viewport.width),
                let y = length(attributes["y"] ?? "0", viewport.height)
            else { return append(opening(name, attributes)) }
            let position = CGPoint(x: x, y: y)
            label = Label(opening: opening(name, attributes), position: position)
            if attributes["id"] != nil { label?.identified = attributes }
            return
        case "textPath":
            label?.passthrough = true
        case "tspan":
            guard let label, !label.passthrough else { break }
            guard label.spans.count < 64 else { parser.abortParsing(); return }
            label.hasSpan = true
            let x = length(attributes["x"], viewport.width)
            let y = length(attributes["y"], viewport.height)
            // SwiftDraw can resolve font-relative lengths on ordinary spans
            // using inherited CSS. Don't replace them with a path at the origin.
            if (attributes["x"] != nil && x == nil) || (attributes["y"] != nil && y == nil) {
                label.passthrough = true
                break
            }
            if x != nil || y != nil {
                if label.hasCharacters {
                    // A <use> must reference the whole label, not just the last
                    // chunk encountered with this id.
                    if var text = label.identified, let id = text.removeValue(forKey: "id") {
                        output += opening("g", ["id": id])
                        label.opening = opening("text", text)
                        label.identified = nil
                        label.grouped = true
                    }
                    label.emit(into: &output, viewport: viewport)
                    changed = true
                    label.content.removeAll(keepingCapacity: true)
                    for span in label.spans { label.content += span.tag }
                    label.hasCharacters = false
                }
                label.position = CGPoint(x: x ?? label.position.x, y: y ?? label.position.y)
            }
            let anchor = property("text-anchor", attributes).flatMap {
                ["start", "middle", "end"].contains($0) ? $0 : nil
            } ?? label.spans.last?.anchor
            if !label.hasCharacters { label.anchor = anchor }
            var span = attributes
            if property("baseline-shift", attributes) == "sub" {
                // SwiftDraw's central baseline lowers the run by half its own
                // cap height. Keep the authored size rather than shrinking twice.
                span["dominant-baseline"] = "central"
            }
            let tag = opening(name, span)
            label.spans.append((tag, anchor))
            label.content += tag
            return
        default: break
        }
        append(opening(name, attributes))
    }

    func parser(
        _ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?
    ) {
        if name == "text", let label {
            label.emit(into: &output, viewport: viewports.last ?? .zero)
            if label.grouped { output += "</g>" }
            if label.hasSpan && !label.passthrough { changed = true }
            self.label = nil
            return
        }
        if name == "svg" { viewports.removeLast() }
        if name == "tspan", let label, !label.passthrough { label.spans.removeLast() }
        append("</\(name)>")
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if let label, !label.hasCharacters, string.contains(where: { !$0.isWhitespace }) {
            label.hasCharacters = true
        }
        append(escaped(string))
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        self.parser(parser, foundCharacters: String(decoding: data, as: UTF8.self))
    }

    private func append(_ xml: String) {
        if let label { label.content += xml } else { output += xml }
    }

    private func opening(_ name: String, _ attributes: [String: String]) -> String {
        var tag = "<\(name)"
        for (key, value) in attributes {
            tag += " \(key)=\"\(escaped(value))\""
        }
        return tag + ">"
    }

    private func escaped(_ string: String) -> String {
        guard string.utf8.contains(where: { $0 == 38 || $0 == 60 || $0 == 62 || $0 == 34 }) else { return string }
        return string.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private func property(_ name: String, _ attributes: [String: String]) -> String? {
        if let style = attributes["style"] {
            for declaration in style.split(separator: ";").reversed() {
                let pair = declaration.split(separator: ":", maxSplits: 1)
                if pair.count == 2, pair[0].trimmingCharacters(in: .whitespacesAndNewlines) == name {
                    return pair[1].trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        return attributes[name]
    }

    private func length(_ value: String?, _ reference: CGFloat) -> CGFloat? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        // SwiftDraw resolves absolute SVG lengths at 96 CSS pixels per inch.
        if let number = Double(value) { return number.isFinite ? number : nil }
        let scale: CGFloat
        switch value.suffix(2) {
        case "px": scale = 1
        case "in": scale = 96
        case "cm": scale = 96 / 2.54
        case "mm": scale = 96 / 25.4
        case "pt": scale = 96 / 72
        case "pc": scale = 16
        default:
            guard value.hasSuffix("%") else { return nil }
            scale = reference / 100
        }
        guard let n = Double(value.dropLast(value.hasSuffix("%") ? 1 : 2)) else { return nil }
        let pixels = CGFloat(n) * scale
        return pixels.isFinite ? pixels : nil
    }
}
