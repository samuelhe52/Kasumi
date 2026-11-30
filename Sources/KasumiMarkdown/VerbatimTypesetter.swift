import CoreText
import Foundation

#if canImport(AppKit)
    import AppKit
#else
    import UIKit
#endif

enum VerbatimTypesetter {
    static func settingTabStops(_ source: NSAttributedString, fontSize: CGFloat) -> NSAttributedString {
        let tab = (source.string as NSString).range(of: "\t")
        guard tab.location != NSNotFound else { return source }
        let font =
            source.attribute(.font, at: tab.location, effectiveRange: nil) as? PlatformFont
            ?? .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let space = CTLineCreateWithAttributedString(NSAttributedString(string: " ", attributes: [.font: font]))
        let step = 4 * CTLineGetTypographicBounds(space, nil, nil, nil)
        guard step.isFinite, step > 0 else { return source }

        let result = NSMutableAttributedString(attributedString: source)
        source.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: source.length)) { value, range, _ in
            let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                ?? NSMutableParagraphStyle()
            style.tabStops = []
            style.defaultTabInterval = step
            result.addAttribute(.paragraphStyle, value: style.copy(), range: range)
        }
        return result
    }

    static func lines(
        _ typesetter: CTTypesetter, string: NSString, width: CGFloat
    ) -> [(range: NSRange, line: CTLine)] {
        var rows: [(range: NSRange, line: CTLine)] = []
        var start = 0
        while start < string.length {
            let logicalLine = string.lineRange(for: NSRange(location: start, length: 0))
            var end = NSMaxRange(logicalLine)
            while end > start && (string.character(at: end - 1) == 10 || string.character(at: end - 1) == 13) {
                end -= 1
            }
            if start == end {
                rows.append(
                    (NSRange(location: start, length: 0), CTLineCreateWithAttributedString(NSAttributedString(string: ""))))
            }
            let hasTab = string.range(of: "\t", options: [], range: logicalLine).location != NSNotFound
            var cursor = start
            var offset = 0.0
            while cursor < end {
                let suggested = CTTypesetterSuggestLineBreakWithOffset(typesetter, cursor, width, offset)
                let count = min(
                    end - cursor, suggested > 0 ? suggested : string.rangeOfComposedCharacterSequence(at: cursor).length)
                let line = CTTypesetterCreateLineWithOffset(typesetter, CFRange(location: cursor, length: count), offset)
                rows.append((NSRange(location: cursor, length: count), line))
                cursor += count
                // Soft wraps keep the tab grid of the source line.
                if hasTab && cursor < end { offset += CTLineGetTypographicBounds(line, nil, nil, nil) }
            }
            start = NSMaxRange(logicalLine)
        }
        return rows
    }
}
