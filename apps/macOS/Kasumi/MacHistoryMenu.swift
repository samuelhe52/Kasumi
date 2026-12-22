import AppKit

/// Rebuilds the files between its fixed first and last commands when the history or the day changes.
final class MacHistoryMenu: NSMenu, NSMenuDelegate {
    private static let todayLimit = 10
    private static let earlierDayLimit = 6

    private var fileItems: [NSMenuItem] = []
    private var shown: (revision: Int, day: Date)?

    func menuNeedsUpdate(_ menu: NSMenu) {
        let history = MacHistory.shared
        let now = Date()
        let today = Calendar.current.startOfDay(for: now)
        guard shown?.revision != history.revision || shown?.day != today else { return }
        shown = (history.revision, today)

        fileItems.forEach(removeItem)
        fileItems = []
        var days = history.record.days(limit: Self.earlierDayLimit + 1)
        if let first = days.first, first.id == today {
            days.removeFirst()
            fileItems.append(.sectionHeader(title: first.title(at: now)))
            fileItems += items(for: Array(first.entries.prefix(Self.todayLimit)))
            fileItems.append(.separator())
        }
        let earlier = days.prefix(Self.earlierDayLimit)
        for day in earlier {
            let item = NSMenuItem(title: day.title(at: now), action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: item.title)
            submenu.items = items(for: day.entries)
            item.submenu = submenu
            fileItems.append(item)
        }
        if !earlier.isEmpty { fileItems.append(.separator()) }

        // Reopen Last Closed File and its separator stay first.
        for (offset, item) in fileItems.enumerated() { insertItem(item, at: 2 + offset) }
    }

    private func items(for entries: [MacHistoryRecord.Entry]) -> [NSMenuItem] {
        let names = Dictionary(grouping: entries, by: \.url.lastPathComponent)
        return entries.map { entry in
            let name = entry.url.lastPathComponent
            let title = names[name, default: []].count > 1 ? "\(name) — \(entry.folderName)" : name
            let item = NSMenuItem(
                title: title, action: #selector(MacDocumentController.openHistoryItem(_:)), keyEquivalent: "")
            item.representedObject = entry.url
            item.toolTip = entry.url.path
            return item
        }
    }
}
