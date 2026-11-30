import AppKit

struct MacCommandEntry {
    weak var item: NSMenuItem?
    let path: [String]
    let title: String
    let shortcut: String
    let isEnabled: Bool

    var id: String { (path + [title]).joined(separator: " › ") }
}

@MainActor
enum MacCommandIndex {
    static func collect(_ menu: NSMenu?, path: [String] = []) -> [MacCommandEntry] {
        guard let menu, menu !== NSApp.servicesMenu else { return [] }
        // The document window is still key, so validation sees its responder chain.
        menu.update()
        return menu.items.flatMap { item -> [MacCommandEntry] in
            guard !item.isHidden, !item.isSeparatorItem else { return [] }
            if let submenu = item.submenu {
                return collect(submenu, path: path + [item.title])
            }
            guard let action = item.action,
                action != #selector(MacDocumentWindowController.showCommandPanel(_:)),
                !(menu === NSApp.windowsMenu && action == #selector(NSWindow.makeKeyAndOrderFront(_:)))
            else { return [] }
            return [MacCommandEntry(
                item: item, path: path, title: item.title, shortcut: shortcut(for: item), isEnabled: item.isEnabled
            )]
        }
    }

    private static func shortcut(for item: NSMenuItem) -> String {
        let equivalent = item.keyEquivalent
        guard !equivalent.isEmpty else { return "" }
        let mask = item.keyEquivalentModifierMask
        let modifiers: [(NSEvent.ModifierFlags, String)] = [
            (.function, "fn "), (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")
        ]
        return modifiers.compactMap { mask.contains($0.0) ? $0.1 : nil }.joined() + keyLabel(equivalent)
    }

    private static func keyLabel(_ key: String) -> String {
        guard key.unicodeScalars.count == 1, let scalar = key.unicodeScalars.first else {
            return key.uppercased()
        }
        switch Int(scalar.value) {
        case NSUpArrowFunctionKey: return "↑"
        case NSDownArrowFunctionKey: return "↓"
        case NSLeftArrowFunctionKey: return "←"
        case NSRightArrowFunctionKey: return "→"
        case NSHomeFunctionKey: return "↖"
        case NSEndFunctionKey: return "↘"
        case NSPageUpFunctionKey: return "⇞"
        case NSPageDownFunctionKey: return "⇟"
        case NSDeleteFunctionKey: return "⌦"
        case NSF1FunctionKey...NSF35FunctionKey: return "F\(Int(scalar.value) - NSF1FunctionKey + 1)"
        case 0x03: return "⌤"
        case 0x08, 0x7F: return "⌫"
        case 0x09, 0x19: return "⇥"
        case 0x0A, 0x0D: return "↩"
        case 0x1B: return "⎋"
        case 0x20: return "Space"
        default: return key.uppercased()
        }
    }
}

enum MacCommandRecents {
    private static let key = "mac.command-panel.recents"

    static var ids: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    static func record(_ entry: MacCommandEntry) {
        let updated = [entry.id] + ids.filter { $0 != entry.id }
        UserDefaults.standard.set(Array(updated.prefix(5)), forKey: key)
    }
}

enum MacCommandSearch {
    struct Match {
        let ranges: [Range<String.Index>]
        let matchesTitle: Bool
        let score: Int
    }

    static func match(_ query: [String], in label: String, titleStart: String.Index) -> Match? {
        if let title = subsequence(query, in: label[titleStart...]) {
            return Match(ranges: title.ranges, matchesTitle: true, score: title.score)
        }
        return subsequence(query, in: label[...]).map {
            Match(ranges: $0.ranges, matchesTitle: false, score: $0.score)
        }
    }

    private struct Alignment {
        var offsets: [Int]
        var score: Int
    }

    private static func subsequence(
        _ query: [String], in text: Substring
    ) -> (ranges: [Range<String.Index>], score: Int)? {
        let indices = Array(text.indices)
        guard !query.isEmpty, query.count <= indices.count else { return nil }
        let letters = text.map { $0.lowercased() }
        let wordStarts = indices.indices.map { offset in
            offset == 0 || !(text[indices[offset - 1]].isLetter || text[indices[offset - 1]].isNumber)
        }
        var previous = [Alignment?](repeating: nil, count: letters.count)
        for (position, letter) in query.enumerated() {
            var next = [Alignment?](repeating: nil, count: letters.count)
            var separated: Alignment?
            for offset in letters.indices {
                // Track the best nonadjacent match. Adding its offset here lets
                // the transition subtract the number of skipped characters below.
                if offset >= 2, var earlier = previous[offset - 2] {
                    earlier.score += offset - 2
                    if earlier.score > (separated?.score ?? .min) { separated = earlier }
                }
                guard letters[offset] == letter else { continue }
                let wordBonus = wordStarts[offset] ? 8 : 0
                if position == 0 {
                    let prefixBonus = offset == 0 ? 14 : 0
                    next[offset] = Alignment(offsets: [offset], score: prefixBonus + wordBonus - offset)
                    continue
                }
                guard offset > 0 else { continue }
                var adjacent = previous[offset - 1]
                adjacent?.score += 10
                var gap = separated
                gap?.score -= offset - 1
                var best = (adjacent?.score ?? .min) >= (gap?.score ?? .min) ? adjacent : gap
                best?.offsets.append(offset)
                best?.score += wordBonus
                next[offset] = best
            }
            previous = next
        }

        guard let best = previous.compactMap({ $0 }).max(by: { $0.score < $1.score }) else { return nil }
        let ranges = best.offsets.map { offset in
            let start = indices[offset]
            return start..<text.index(after: start)
        }
        let exactBonus = query.count == letters.count ? 12 : 0
        return (ranges, best.score + exactBonus)
    }
}
