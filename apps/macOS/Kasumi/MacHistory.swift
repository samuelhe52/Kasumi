import Foundation
import Observation
import os

/// Owns the file history, separately from AppKit's Open Recent list.
@MainActor @Observable
final class MacHistory {
    static let shared = MacHistory()

    private static let logger = Logger(subsystem: "com.samuelhe.Kasumi", category: "History")
    private static let closedCapacity = 50

    private(set) var record: MacHistoryRecord
    /// Lets the menu skip a rebuild when nothing changed.
    @ObservationIgnored private(set) var revision = 0
    /// Files closed since launch, most recent last.
    @ObservationIgnored private var closedPaths: [String] = []
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let writes = DispatchQueue(label: "com.samuelhe.Kasumi.history", qos: .utility)

    private init() {
        let folder = URL.applicationSupportDirectory.appending(path: "Kasumi", directoryHint: .isDirectory)
        fileURL = folder.appending(path: "History.plist", directoryHint: .notDirectory)
        do {
            record = try PropertyListDecoder().decode(MacHistoryRecord.self, from: Data(contentsOf: fileURL))
        } catch CocoaError.fileReadNoSuchFile {
            record = MacHistoryRecord()
        } catch {
            Self.logger.error("Setting aside unreadable history: \(error)")
            record = MacHistoryRecord()
            try? FileManager.default.removeItem(at: damagedURL)
            try? FileManager.default.moveItem(at: fileURL, to: damagedURL)
        }
    }

    private var damagedURL: URL {
        fileURL.deletingLastPathComponent().appending(path: "History-damaged.plist", directoryHint: .notDirectory)
    }

    static func path(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    // MARK: - Recording

    func opened(_ url: URL) {
        let path = Self.path(for: url)
        closedPaths.removeAll { $0 == path }
        guard !Self.isInTrash(url) else { return }
        update { $0.record(path, bookmark: Self.bookmark(for: url), at: .now) }
    }

    func closed(_ url: URL) {
        guard !Self.isInTrash(url) else { return }
        let path = Self.path(for: url)
        closedPaths.removeAll { $0 == path }
        closedPaths.append(path)
        closedPaths.removeFirst(max(0, closedPaths.count - Self.closedCapacity))
        refreshBookmark(for: url)
    }

    /// A safe save replaces the file on disk, after which an older bookmark can't follow a move.
    func refreshBookmark(for url: URL) {
        let path = Self.path(for: url)
        guard let file = record.file(at: path), let bookmark = Self.bookmark(for: url), bookmark != file.bookmark
        else { return }
        update { $0.setBookmark(bookmark, for: path) }
    }

    func moved(from old: URL, to new: URL) {
        guard !Self.isInTrash(new) else { return }
        let oldPath = Self.path(for: old)
        let newPath = Self.path(for: new)
        closedPaths = closedPaths.map { $0 == oldPath ? newPath : $0 }
        guard record.file(at: oldPath) != nil else { return }
        update { $0.move(from: oldPath, to: newPath) }
        refreshBookmark(for: new)
    }

    // MARK: - Opening

    /// The file's current location, or nil if it is gone or in the Trash.
    func locate(_ url: URL) -> URL? {
        if FileManager.default.fileExists(atPath: url.path) { return url }
        guard let bookmark = record.file(at: Self.path(for: url))?.bookmark else { return nil }
        var isStale = false
        guard
            let found = try? URL(
                resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                bookmarkDataIsStale: &isStale),
            FileManager.default.fileExists(atPath: found.path), !Self.isInTrash(found)
        else { return nil }
        moved(from: url, to: found)
        return found
    }

    var canReopen: Bool { !closedPaths.isEmpty }

    func takeLastClosed() -> URL? {
        closedPaths.popLast().map { URL(fileURLWithPath: $0, isDirectory: false) }
    }

    // MARK: - Removing

    func remove(_ entry: MacHistoryRecord.Entry) {
        update { $0.removeVisit(entry.id) }
    }

    func removeFile(_ url: URL) {
        update { $0.removeFile(at: Self.path(for: url)) }
    }

    func clear() {
        closedPaths = []
        update { $0 = MacHistoryRecord() }
        try? FileManager.default.removeItem(at: damagedURL)
    }

    // MARK: - Storage

    /// Waits for pending writes, so quitting doesn't lose the last change.
    func flush() {
        writes.sync {}
    }

    private func update(_ change: (inout MacHistoryRecord) -> Void) {
        change(&record)
        revision += 1
        writes.async { [record, fileURL, logger = Self.logger] in
            do {
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                try FileManager.default.createDirectory(
                    at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try encoder.encode(record).write(to: fileURL, options: .atomic)
            } catch {
                logger.error("Couldn't save history: \(error)")
            }
        }
    }

    private static func bookmark(for url: URL) -> Data? {
        try? url.bookmarkData()
    }

    private static func isInTrash(_ url: URL) -> Bool {
        var relationship = FileManager.URLRelationship.other
        try? FileManager.default.getRelationship(&relationship, of: .trashDirectory, in: [], toItemAt: url)
        return relationship == .contains
    }
}
