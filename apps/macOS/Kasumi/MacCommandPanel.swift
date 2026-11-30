import AppKit
import SwiftUI

final class MacCommandPanel: NSPanel, NSTextFieldDelegate {
    private let model: CommandPanelModel
    private let searchField = NSTextField()
    private weak var returnResponder: NSResponder?

    init(entries: [MacCommandEntry]) {
        model = CommandPanelModel(entries: entries)
        super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isExcludedFromWindowsMenu = true
        tabbingMode = .disallowed
        isMovable = false
        setAccessibilityTitle("Command Panel")

        searchField.placeholderString = "Search Commands"
        searchField.setAccessibilityLabel("Search Commands")
        searchField.font = .systemFont(ofSize: 17)
        searchField.isBezeled = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.delegate = self

        let host = NSHostingView(rootView: CommandPanelView(model: model, searchField: searchField) { [weak self] row in
            self?.run(row.entry)
        })
        host.sizingOptions = []
        contentView = host
    }

    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if isKeyWindow, modifiers == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "p" {
            if !event.isARepeat { dismiss(restoringFocus: true) }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func present(over parent: NSWindow) {
        returnResponder = parent.firstResponder
        resize(over: parent)
        contentView?.layoutSubtreeIfNeeded()
        initialFirstResponder = searchField
        parent.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(searchField)
    }

    override func resignKey() {
        super.resignKey()
        dismiss(restoringFocus: false)
    }

    override func cancelOperation(_ sender: Any?) {
        dismiss(restoringFocus: true)
    }

    func controlTextDidChange(_ notification: Notification) {
        model.query = searchField.stringValue
        if let parent { resize(over: parent) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            model.moveSelection(by: -1)
        case #selector(NSResponder.moveDown(_:)):
            model.moveSelection(by: 1)
        case #selector(NSResponder.insertNewline(_:)):
            if let selected = model.selectedRow { run(selected.entry) }
        case #selector(NSResponder.cancelOperation(_:)):
            cancelOperation(nil)
        default:
            return false
        }
        return true
    }

    private func resize(over parent: NSWindow) {
        let top = parent.convertToScreen(parent.contentLayoutRect).maxY - 72
        let width = min(560, parent.frame.width - 24)
        let availableHeight = top - parent.frame.minY - 12
        let height = min(CommandPanelLayout.chromeHeight + model.listHeight, availableHeight)
        setFrame(NSRect(x: parent.frame.midX - width / 2, y: top - height, width: width, height: height), display: true)
        invalidateShadow()
    }

    private func dismiss(restoringFocus: Bool) {
        guard let parent else { return }
        parent.removeChildWindow(self)
        orderOut(nil)
        if restoringFocus {
            parent.makeKeyAndOrderFront(nil)
            if let returnResponder { parent.makeFirstResponder(returnResponder) }
        }
    }

    private func run(_ entry: MacCommandEntry) {
        guard entry.isEnabled, let item = entry.item, let menu = item.menu, let parent else { return }
        dismiss(restoringFocus: true)
        let index = menu.index(of: item)
        guard parent.isKeyWindow, index >= 0 else { return }
        MacCommandUsage.record(entry.id)
        menu.performActionForItem(at: index)
    }
}

private enum CommandPanelLayout {
    static let searchHeight: CGFloat = 50
    static let footerHeight: CGFloat = 34
    static let dividerHeight: CGFloat = 1
    static let chromeHeight = searchHeight + footerHeight + 2 * dividerHeight
    static let rowHeight: CGFloat = 32
    static let sectionHeight: CGFloat = 26
    static let listVerticalInset: CGFloat = 6
    static let listHorizontalInset: CGFloat = 8
    static let contentInset: CGFloat = 16
    static let rowContentInset = contentInset - listHorizontalInset
}

private struct CommandPanelRow: Identifiable {
    let id: Int
    let entry: MacCommandEntry
    let label: String
    let titleStart: String.Index
    let usage: MacCommandUsage.Entry?
    var match: MacCommandSearch.Match?

    init(id: Int, entry: MacCommandEntry, usage: [String: MacCommandUsage.Entry]) {
        self.id = id
        self.entry = entry
        let label = entry.id
        self.label = label
        titleStart = label.index(label.endIndex, offsetBy: -entry.title.count)
        self.usage = usage[label]
    }
}

private struct CommandPanelSection: Identifiable {
    enum Kind {
        case recent, commands

        var title: LocalizedStringKey {
            switch self {
            case .recent: "Recent"
            case .commands: "Commands"
            }
        }
    }

    let id: Kind
    let rows: [CommandPanelRow]
}

@MainActor
@Observable
private final class CommandPanelModel {
    private let commands: [CommandPanelRow]
    private let defaultSections: [CommandPanelSection]
    private(set) var sections: [CommandPanelSection]
    private var selectableRows: [CommandPanelRow] = []
    private var selection: Int?

    var query = "" {
        didSet { filter() }
    }

    var selectedRow: CommandPanelRow? {
        selection.map { selectableRows[$0] }
    }

    var listHeight: CGFloat {
        guard !sections.isEmpty else { return 72 }
        let rowCount = min(sections.reduce(0) { $0 + $1.rows.count }, 9)
        return CGFloat(rowCount) * CommandPanelLayout.rowHeight
            + CGFloat(sections.count) * CommandPanelLayout.sectionHeight
            + 2 * CommandPanelLayout.listVerticalInset
    }

    init(entries: [MacCommandEntry]) {
        let usage = MacCommandUsage.snapshot()
        let rows = entries.enumerated().map {
            CommandPanelRow(id: $0.offset, entry: $0.element, usage: usage)
        }
        let enabled = rows.filter(\.entry.isEnabled)
        let disabled = rows.filter { !$0.entry.isEnabled }
        commands = enabled + disabled

        let enabledByID = Dictionary(enabled.map { ($0.label, $0) }, uniquingKeysWith: { first, _ in first })
        let recent = usage.compactMap { id, entry in
            enabledByID[id].map { (row: $0, lastUsed: entry.lastUsed) }
        }.sorted { lhs, rhs in
            if lhs.lastUsed != rhs.lastUsed { return lhs.lastUsed > rhs.lastUsed }
            return lhs.row.id < rhs.row.id
        }.prefix(5).map(\.row)
        let recentIDs = Set(recent.map(\.id))
        let remaining = commands.filter { !recentIDs.contains($0.id) }
        defaultSections = [
            CommandPanelSection(id: .recent, rows: recent),
            CommandPanelSection(id: .commands, rows: remaining)
        ].filter { !$0.rows.isEmpty }
        sections = defaultSections
        resetSelection()
    }

    func moveSelection(by step: Int) {
        guard let selection else { return }
        self.selection = min(max(selection + step, 0), selectableRows.count - 1)
    }

    private func filter() {
        let letters = query.trimmingCharacters(in: .whitespacesAndNewlines).map { $0.lowercased() }
        if letters.isEmpty {
            sections = defaultSections
        } else {
            let now = Date()
            let matches = commands.compactMap { row -> CommandPanelRow? in
                guard let match = MacCommandSearch.match(
                    letters, in: row.label, titleStart: row.titleStart, usage: row.usage, at: now
                ) else { return nil }
                var result = row
                result.match = match
                return result
            }.sorted { lhs, rhs in
                if lhs.entry.isEnabled != rhs.entry.isEnabled { return lhs.entry.isEnabled }
                let lhsTitle = lhs.match?.matchesTitle == true
                let rhsTitle = rhs.match?.matchesTitle == true
                if lhsTitle != rhsTitle { return lhsTitle }
                let lhsScore = lhs.match?.score ?? 0
                let rhsScore = rhs.match?.score ?? 0
                if lhsScore != rhsScore { return lhsScore > rhsScore }
                return lhs.id < rhs.id
            }
            sections = matches.isEmpty ? [] : [CommandPanelSection(id: .commands, rows: matches)]
        }
        resetSelection()
    }

    private func resetSelection() {
        selectableRows = sections.flatMap(\.rows).filter(\.entry.isEnabled)
        selection = selectableRows.isEmpty ? nil : 0
    }
}

private struct CommandPanelView: View {
    private enum ScrollTarget { case top }

    let model: CommandPanelModel
    let searchField: NSTextField
    let run: (CommandPanelRow) -> Void

    var body: some View {
        let card = RoundedRectangle(cornerRadius: 16)
        VStack(spacing: 0) {
            search
            divider
            results
            divider
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor), in: card)
        .clipShape(card)
        .overlay { card.strokeBorder(.separator).allowsHitTesting(false) }
    }

    private var search: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            CommandPanelSearchField(field: searchField)
                .frame(height: 24)
        }
        .padding(.horizontal, CommandPanelLayout.contentInset)
        .frame(height: CommandPanelLayout.searchHeight)
    }

    private var divider: some View {
        Rectangle().fill(.separator).frame(height: CommandPanelLayout.dividerHeight)
    }

    @ViewBuilder
    private var results: some View {
        if model.sections.isEmpty {
            Text("No Matching Commands")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.sections) { section in
                            sectionHeader(section.id)
                            ForEach(section.rows) { row in
                                CommandPanelRowView(row: row, isSelected: model.selectedRow?.id == row.id) {
                                    run(row)
                                }
                                .id(row.id)
                            }
                        }
                    }
                    .padding(.horizontal, CommandPanelLayout.listHorizontalInset)
                    .padding(.vertical, CommandPanelLayout.listVerticalInset)
                    .id(ScrollTarget.top)
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: model.selectedRow?.id) {
                    if let id = model.selectedRow?.id { proxy.scrollTo(id) }
                }
                .onChange(of: model.query) {
                    proxy.scrollTo(ScrollTarget.top, anchor: .top)
                }
            }
        }
    }

    private func sectionHeader(_ section: CommandPanelSection.Kind) -> some View {
        Text(section.title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, CommandPanelLayout.rowContentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: CommandPanelLayout.sectionHeight)
            .accessibilityAddTraits(.isHeader)
    }

    private var footer: some View {
        HStack(spacing: 17) {
            hint("↵", "Run")
            hint("↑↓", "Select")
            hint("esc", "Close")
            Spacer()
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, CommandPanelLayout.contentInset)
        .frame(height: CommandPanelLayout.footerHeight)
    }

    private func hint(_ key: String, _ label: LocalizedStringKey) -> some View {
        HStack(spacing: 5) {
            keyCap(key, background: Color.primary.opacity(0.07))
            Text(label)
        }
    }
}

private struct CommandPanelSearchField: NSViewRepresentable {
    let field: NSTextField

    func makeNSView(context: Context) -> NSTextField { field }
    func updateNSView(_ nsView: NSTextField, context: Context) {}
}

private struct CommandPanelRowView: View {
    let row: CommandPanelRow
    let isSelected: Bool
    let run: () -> Void
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        Button(action: run) {
            HStack(spacing: 12) {
                Text(label)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !row.entry.shortcut.isEmpty {
                    keyCap(row.entry.shortcut, background: capBackground)
                        .foregroundStyle(secondaryColor)
                        .fixedSize()
                }
            }
            .padding(.horizontal, CommandPanelLayout.rowContentInset)
            .frame(height: CommandPanelLayout.rowHeight)
            .background(background, in: shape)
            .contentShape(shape)
        }
        .font(.system(size: 13))
        .buttonStyle(.plain)
        .disabled(!row.entry.isEnabled)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { isHovered = $0 }
    }

    private var secondaryColor: Color {
        row.entry.isEnabled ? .secondary : Color(nsColor: .tertiaryLabelColor)
    }

    private var background: Color {
        if isSelected { return .primary.opacity(0.16) }
        return isHovered && row.entry.isEnabled ? .primary.opacity(0.06) : .clear
    }

    private var capBackground: Color {
        .primary.opacity(row.entry.isEnabled ? 0.07 : 0.04)
    }

    private var label: AttributedString {
        var label = AttributedString(row.label)
        label.foregroundColor = secondaryColor
        if row.entry.isEnabled, let start = AttributedString.Index(row.titleStart, within: label) {
            label[start...].foregroundColor = .primary
        }
        for range in row.match?.ranges ?? [] {
            guard let start = AttributedString.Index(range.lowerBound, within: label),
                let end = AttributedString.Index(range.upperBound, within: label)
            else { continue }
            label[start..<end].font = .system(size: 13, weight: .bold)
        }
        return label
    }
}

private func keyCap(_ key: String, background: Color) -> some View {
    Text(key)
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(background, in: RoundedRectangle(cornerRadius: 4))
}
