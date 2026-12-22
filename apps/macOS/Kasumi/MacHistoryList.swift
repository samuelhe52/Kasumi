import AppKit
import SwiftUI

struct MacHistoryList: View {
    let currentURL: URL?
    let open: (URL) -> Void
    @State private var query = ""
    @State private var now = Date()

    var body: some View {
        let history = MacHistory.shared
        let days = history.record.days(matching: query)
        let currentPath = currentURL.map(MacHistory.path)
        // An open file can appear on several days. Mark only its latest entry.
        let currentID = days.lazy.flatMap(\.entries).first { $0.url.path == currentPath }?.id

        VStack(spacing: 8) {
            TextField("Search History", text: $query)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .padding(.horizontal, 8)
                .onExitCommand { query = "" }
                .accessibilityIdentifier("mac-history-search")

            List {
                if days.isEmpty {
                    MacNavigatorMessage(history.record.isEmpty ? "No history" : "No matching files")
                }
                ForEach(days) { day in
                    MacNavigatorHeader(day.title(at: now))
                    ForEach(day.entries) { entry in
                        row(entry, isCurrent: entry.id == currentID)
                    }
                }
            }
            .modifier(MacNavigatorListStyle())
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            now = Date()
        }
    }

    private func row(_ entry: MacHistoryRecord.Entry, isCurrent: Bool) -> some View {
        MacNavigatorRow(url: entry.url, isCurrent: isCurrent) {
            open(entry.url)
        } detail: {
            Text(entry.folderName)
            Text("·").accessibilityHidden(true)
            Text(entry.date, format: .dateTime.hour().minute()).layoutPriority(1)
        }
        .contextMenu {
            Button("Open") { open(entry.url) }
            Button("Show in Finder") {
                guard let url = MacHistory.shared.locate(entry.url) else { return NSSound.beep() }
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            Divider()
            Button("Remove from History") { MacHistory.shared.remove(entry) }
        }
    }
}
