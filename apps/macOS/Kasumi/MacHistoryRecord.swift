import Foundation

/// The files the person opened, and when. Visits refer to files by ID, so a rename reaches all of them.
struct MacHistoryRecord: Codable, Equatable, Sendable {
    struct File: Codable, Equatable, Sendable {
        var path: String
        var bookmark: Data?
    }

    struct Visit: Codable, Equatable, Sendable {
        let id: UUID
        var file: UUID
        let date: Date
    }

    struct Entry: Identifiable, Equatable {
        let id: UUID
        let url: URL
        let date: Date

        var folderName: String { url.deletingLastPathComponent().lastPathComponent }
    }

    struct Day: Identifiable, Equatable {
        let id: Date
        var entries: [Entry]

        func title(at now: Date, calendar: Calendar = .current) -> String {
            if calendar.isDate(id, inSameDayAs: now) { return "Today" }
            if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                calendar.isDate(id, inSameDayAs: yesterday)
            {
                return "Yesterday"
            }
            let format = Date.FormatStyle(calendar: calendar).weekday(.wide).month(.wide).day()
            let sameYear = calendar.isDate(id, equalTo: now, toGranularity: .year)
            return id.formatted(sameYear ? format : format.year())
        }
    }

    private(set) var files: [UUID: File] = [:]
    /// Newest first, with each file at most once a day.
    private(set) var visits: [Visit] = []

    var isEmpty: Bool { visits.isEmpty }

    func file(at path: String) -> File? {
        fileID(at: path).flatMap { files[$0] }
    }

    mutating func record(
        _ path: String, bookmark: Data?, at date: Date, calendar: Calendar = .current, capacity: Int = 5_000
    ) {
        let id = fileID(at: path) ?? UUID()
        files[id] = File(path: path, bookmark: bookmark ?? files[id]?.bookmark)
        visits.removeAll { $0.file == id && calendar.isDate($0.date, inSameDayAs: date) }
        let index = visits.firstIndex { $0.date <= date } ?? visits.endIndex
        visits.insert(Visit(id: UUID(), file: id, date: date), at: index)

        if let cutoff = calendar.date(byAdding: .year, value: -1, to: date) {
            visits.removeAll { $0.date < cutoff }
        }
        visits.removeLast(max(0, visits.count - capacity))
        dropUnvisitedFiles()
    }

    mutating func setBookmark(_ bookmark: Data, for path: String) {
        guard let id = fileID(at: path) else { return }
        files[id]?.bookmark = bookmark
    }

    mutating func move(from oldPath: String, to newPath: String, calendar: Calendar = .current) {
        guard oldPath != newPath, let id = fileID(at: oldPath) else { return }
        if let replaced = fileID(at: newPath) {
            // The moved file took the place of another one in the history.
            files[replaced] = nil
            for index in visits.indices where visits[index].file == replaced { visits[index].file = id }
            var days: Set<Date> = []
            visits.removeAll { $0.file == id && !days.insert(calendar.startOfDay(for: $0.date)).inserted }
        }
        files[id]?.path = newPath
    }

    mutating func removeVisit(_ id: UUID) {
        visits.removeAll { $0.id == id }
        dropUnvisitedFiles()
    }

    mutating func removeFile(at path: String) {
        guard let id = fileID(at: path) else { return }
        visits.removeAll { $0.file == id }
        files[id] = nil
    }

    /// Groups visits by day. Every word of the query must appear in the file name or its folder's name.
    func days(matching query: String = "", limit: Int = .max, calendar: Calendar = .current) -> [Day] {
        let words = query.split(whereSeparator: \.isWhitespace)
        var days: [Day] = []
        for visit in visits {
            guard let file = files[visit.file] else { continue }
            let entry = Entry(id: visit.id, url: URL(fileURLWithPath: file.path, isDirectory: false), date: visit.date)
            guard
                words.allSatisfy({
                    entry.url.lastPathComponent.localizedStandardContains($0)
                        || entry.folderName.localizedStandardContains($0)
                })
            else { continue }

            let day = calendar.startOfDay(for: visit.date)
            if days.last?.id == day {
                days[days.count - 1].entries.append(entry)
            } else {
                guard days.count < limit else { break }
                days.append(Day(id: day, entries: [entry]))
            }
        }
        return days
    }

    private func fileID(at path: String) -> UUID? {
        files.first { $0.value.path == path }?.key
    }

    private mutating func dropUnvisitedFiles() {
        let visited = Set(visits.map(\.file))
        files = files.filter { visited.contains($0.key) }
    }
}
