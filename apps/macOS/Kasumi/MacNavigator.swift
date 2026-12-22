import AppKit
import SwiftUI

struct MacNavigator: View {
    enum Tab: String {
        static let key = "mac.navigator-tab"

        case history
        case folder
    }

    private struct FileItem: Identifiable {
        let url: URL
        let modified: Date?
        var id: URL { url }

        init(url: URL) {
            self.url = url
            modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
    }

    let documentURL: URL?
    let open: (URL) -> Void
    let openHistory: (URL) -> Void
    @AppStorage(Tab.key) private var tab: Tab = .history
    @State private var files: [FileItem] = []

    var body: some View {
        let currentURL = documentURL?.standardizedFileURL
        let folder = currentURL?.deletingLastPathComponent()

        VStack(spacing: 8) {
            Picker("Navigator", selection: $tab) {
                Text("History").tag(Tab.history)
                Text("Workspace").tag(Tab.folder)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)
            .padding(.horizontal, 8)
            .padding(.top, 6)

            switch tab {
            case .history:
                MacHistoryList(currentURL: currentURL, open: openHistory)
            case .folder:
                List {
                    if let folder {
                        MacNavigatorHeader(folder.lastPathComponent.isEmpty ? folder.path : folder.lastPathComponent)
                            .help(folder.path)
                        if files.isEmpty { MacNavigatorMessage("No Markdown or text files") }
                        ForEach(files) { row($0, currentURL: currentURL) }
                    } else {
                        MacNavigatorMessage("Save this document to browse its folder.")
                    }
                }
                .modifier(MacNavigatorListStyle())
            }
        }
        .accessibilityIdentifier("mac-navigator")
        .task(id: folder) {
            files = []
            guard let folder else { return }
            let changes = MacFileEvents.changes(at: folder)
            await scan(folder)
            for await _ in changes {
                guard !Task.isCancelled else { break }
                await scan(folder)
            }
        }
    }

    private func scan(_ folder: URL) async {
        let files = await Task.detached(priority: .userInitiated) {
            MacFolderListing.files(in: folder).map(FileItem.init(url:))
        }.value
        if !Task.isCancelled { self.files = files }
    }

    private func row(_ item: FileItem, currentURL: URL?) -> some View {
        MacNavigatorRow(url: item.url, isCurrent: currentURL == item.url.standardizedFileURL) {
            open(item.url)
        } detail: {
            if let modified = item.modified {
                Text(.currentDate, format: .reference(to: modified, maxFieldCount: 1))
            }
        }
    }
}

struct MacNavigatorRow<Detail: View>: View {
    let url: URL
    let isCurrent: Bool
    let action: () -> Void
    @ViewBuilder let detail: Detail

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .font(.system(size: 14))
                    .frame(width: 16)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(url.lastPathComponent)
                        .font(.system(size: 13))
                        .truncationMode(.middle)
                    HStack(spacing: 3) { detail }
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
        .listRowSeparator(.hidden)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 6)
                .fill(isCurrent ? Color.accentColor.opacity(0.20) : .clear)
                .padding(.horizontal, 7)
        )
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .help(url.path)
    }
}

struct MacNavigatorHeader: View {
    private let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
            .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
            .listRowSeparator(.hidden)
    }
}

struct MacNavigatorMessage: View {
    private let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
            .listRowSeparator(.hidden)
    }
}

struct MacNavigatorListStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 24)
    }
}
