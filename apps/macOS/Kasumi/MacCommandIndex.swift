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
                action != #selector(MacDocumentController.openHistoryItem(_:)),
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

@MainActor
enum MacCommandUsage {
    struct Entry {
        private static let halfLife: TimeInterval = 7 * 24 * 60 * 60

        let score: Double
        let lastUsed: Date

        func frecency(at date: Date) -> Double {
            let elapsed = max(0, date.timeIntervalSince(lastUsed))
            return score * exp2(-elapsed / Self.halfLife)
        }
    }

    private static let key = "mac.command-panel.usage"
    private static let legacyKey = "mac.command-panel.recents"
    private static let capacity = 200

    static func snapshot() -> [String: Entry] {
        (UserDefaults.standard.dictionary(forKey: key) ?? [:]).compactMapValues { value in
            guard let fields = value as? [String: Any],
                let score = fields["score"] as? Double, score.isFinite, score > 0,
                let lastUsed = fields["lastUsed"] as? Date
            else { return nil }
            return Entry(score: score, lastUsed: lastUsed)
        }
    }

    static func record(_ id: String) {
        let now = Date()
        var usage = snapshot()
        let previousScore = usage[id]?.frecency(at: now) ?? 0
        usage[id] = Entry(score: previousScore + 1, lastUsed: now)

        if usage.count > capacity {
            let ranked = usage.map { (id: $0.key, score: $0.value.frecency(at: now)) }.sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score < rhs.score }
                return lhs.id < rhs.id
            }
            for entry in ranked.prefix(usage.count - capacity) {
                usage.removeValue(forKey: entry.id)
            }
        }

        let defaults = UserDefaults.standard
        defaults.set(usage.mapValues { ["score": $0.score, "lastUsed": $0.lastUsed] as [String: Any] }, forKey: key)
        defaults.removeObject(forKey: legacyKey)
    }
}

enum MacCommandSearch {
    private static let wordStartBonus = 8
    private static let adjacencyBonus = 10
    private static let exactMatchBonus = 12
    private static let prefixBonus = 14

    // A fresh use adds 5 points, enough to outweigh small gap penalties. Repeated use
    // can compete with word starts, adjacency, and exactness, while the cap stays below a prefix.
    private static let usageBonusScale = 5.0
    private static let maximumUsageBonus = 12.0

    struct Match {
        let ranges: [Range<String.Index>]
        let matchesTitle: Bool
        let score: Double
    }

    static func match(
        _ query: [String], in label: String, titleStart: String.Index, usage: MacCommandUsage.Entry?, at date: Date
    ) -> Match? {
        let title = subsequence(query, in: label[titleStart...])
        guard let result = title ?? subsequence(query, in: label[...]) else { return nil }
        let frecency = usage?.frecency(at: date) ?? 0
        let usageBonus = min(maximumUsageBonus, usageBonusScale * log2(1 + frecency))
        return Match(ranges: result.ranges, matchesTitle: title != nil, score: Double(result.score) + usageBonus)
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
                let wordBonus = wordStarts[offset] ? wordStartBonus : 0
                if position == 0 {
                    let prefix = offset == 0 ? prefixBonus : 0
                    next[offset] = Alignment(offsets: [offset], score: prefix + wordBonus - offset)
                    continue
                }
                guard offset > 0 else { continue }
                var adjacent = previous[offset - 1]
                adjacent?.score += adjacencyBonus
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
        let exactBonus = query.count == letters.count ? exactMatchBonus : 0
        return (ranges, best.score + exactBonus)
    }
}
