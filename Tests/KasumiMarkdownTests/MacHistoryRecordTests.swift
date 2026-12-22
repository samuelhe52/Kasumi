import Foundation
import Testing

@Suite struct MacHistoryRecordTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: 12, day: day, hour: hour))!
    }

    private func names(_ record: MacHistoryRecord, matching query: String = "") -> [[String]] {
        record.days(matching: query, calendar: calendar).map { $0.entries.map(\.url.lastPathComponent) }
    }

    private func sample() -> MacHistoryRecord {
        var record = MacHistoryRecord()
        for (path, day, hour) in [
            ("/notes/a.md", 21, 9), ("/notes/b.md", 21, 10), ("/docs/b.md", 22, 8), ("/notes/a.md", 22, 9),
            ("/docs/b.md", 22, 10)
        ] {
            record.record(path, bookmark: nil, at: date(day, hour), calendar: calendar)
        }
        return record
    }

    @Test func listsEachFileOncePerDayNewestFirst() {
        let record = sample()
        #expect(names(record) == [["b.md", "a.md"], ["b.md", "a.md"]])
        #expect(record.days(limit: 1, calendar: calendar).count == 1)
        #expect(names(record, matching: "NOTES b") == [["b.md"]])
        #expect(names(record, matching: "missing").isEmpty)
    }

    @Test func moveFollowsEveryVisitAndMergesAReplacedFile() {
        var record = sample()
        record.move(from: "/notes/a.md", to: "/docs/b.md", calendar: calendar)
        // One entry left on the 22nd, where both files had been opened.
        #expect(names(record) == [["b.md"], ["b.md", "b.md"]])
        #expect(record.file(at: "/notes/a.md") == nil)
        #expect(record.files.count == 2)
    }

    @Test func removalDropsFilesWithoutVisits() throws {
        var record = sample()
        let entry = try #require(record.days(calendar: calendar).first?.entries.first)
        record.removeVisit(entry.id)
        #expect(record.file(at: "/docs/b.md") == nil)
        record.removeFile(at: "/notes/a.md")
        #expect(names(record) == [["b.md"]])
    }

    @Test func forgetsVisitsPastAYearAndTheCapacity() {
        var record = MacHistoryRecord()
        record.record("/old.md", bookmark: nil, at: date(1, 0, year: 2025), calendar: calendar)
        for index in 0..<4 {
            record.record("/\(index).md", bookmark: nil, at: date(2, index), calendar: calendar, capacity: 3)
        }
        #expect(record.visits.count == 3)
        #expect(record.file(at: "/old.md") == nil)
        #expect(record.file(at: "/0.md") == nil)
    }

    @Test func survivesStorage() throws {
        let record = sample()
        let data = try PropertyListEncoder().encode(record)
        #expect(try PropertyListDecoder().decode(MacHistoryRecord.self, from: data) == record)
    }
}
