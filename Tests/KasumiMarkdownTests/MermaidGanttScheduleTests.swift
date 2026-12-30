import Foundation
import Testing

@testable import KasumiMarkdown

@Test func ganttResolvesForwardDependenciesAndCalendarDurations() throws {
    let chart = try MermaidGantt.parse(
        """
        gantt
        dateFormat DD/MM/YYYY
        Window :31/01/2024, until release review
        Design :done, design, 31/01/2024, 1M
        Build :active, build, 28/02/2024, 2d
        Review :crit, review, after build design, 1.5d
        Polish :12h
        Launch :milestone, release, 04/03/2024, 0d
        """)
    let tasks = chart.tasks
    let start = tasks[0].start
    let day: TimeInterval = 86_400
    #expect(tasks[1].end.timeIntervalSince(start) == 29 * day)
    #expect(tasks[3].start == tasks[2].end)
    #expect(tasks[0].end == tasks[3].start)
    #expect(tasks[4].start == tasks[3].end)
    #expect(tasks[4].end.timeIntervalSince(start) == 32 * day)
}

@Test func ganttExcludedDaysStretchWorkButLeaveGapsBetweenTasks() throws {
    let tasks = try MermaidGantt.parse(
        """
        gantt
        excludes weekends, 2026-01-06
        Friday :f, 2026-01-02, 1d
        Monday :after f, 2d
        Fixed :2026-01-02, 2026-01-05
        """
    ).tasks
    #expect(tasks[0].end.timeIntervalSince(tasks[0].start) == 86_400)
    #expect(tasks[1].start == tasks[2].end)
    #expect(tasks[1].end.timeIntervalSince(tasks[1].start) == 3 * 86_400)
}

@Test func ganttExplicitIDsTakePriorityOverAutomaticNames() throws {
    let tasks = try MermaidGantt.parse(
        """
        gantt
        First :2026-01-01, 1d
        Second :task1, 2026-01-02, 2d
        Third :1d
        Follow :after task1, 1h
        """
    ).tasks
    #expect(tasks[2].start == tasks[1].end)
    #expect(tasks[3].start == tasks[1].end)
}

@Test func ganttSkipsClosedStartsBeforeResolvingDependencies() throws {
    let tasks = try MermaidGantt.parse(
        """
        gantt
        excludes weekends
        Fixed :2026-01-02, 2026-01-03
        Resume :1d
        Work :work, 2026-01-03, 1d
        Window :2026-01-02, until work
        """
    ).tasks
    let monday = try #require(ISO8601DateFormatter().date(from: "2026-01-05T00:00:00Z"))
    #expect(tasks[0].end == monday.addingTimeInterval(-2 * 86_400))
    #expect(tasks[1].start == monday)
    #expect(tasks[2].start == monday)
    #expect(tasks[2].end == monday.addingTimeInterval(86_400))
    #expect(tasks[3].end == monday)
}

@Test func ganttOvernightWorkCrossesExcludedMidnights() throws {
    let tasks = try MermaidGantt.parse(
        """
        gantt
        dateFormat YYYY-MM-DD HH:mm
        excludes weekends
        Overnight :2026-01-02 18:00, 12h
        Resume :1h
        """
    ).tasks
    #expect(tasks[0].end.timeIntervalSince(tasks[0].start) == 60 * 3600)
    #expect(tasks[1].start == tasks[0].end)
}

@Test func ganttExclusionsAcceptClockValuesAndWholeDaysTogether() throws {
    let tasks = try MermaidGantt.parse(
        """
        gantt
        dateFormat YYYY-MM-DD HH:mm
        excludes 2026-01-06 00:00, 2026-01-07
        Work :2026-01-05 12:00, 2d
        """
    ).tasks
    #expect(tasks[0].end.timeIntervalSince(tasks[0].start) == 4 * 86_400)
}

@Test func ganttCalendarWordsCanStartTaskLabels() throws {
    let chart = try MermaidGantt.parse(
        """
        gantt
        title Support: 2026-01-03, 2d
        section Rotation: East
        weekend saturday
        weekend coverage :2026-01-03, 2d
        weekday review :1d
        """)
    #expect(chart.title == "Support: 2026-01-03, 2d")
    #expect(chart.tasks.first?.section == "Rotation: East")
    #expect(chart.tasks.map(\.label) == ["weekend coverage", "weekday review"])
}

@Test func ganttRejectsUnresolvableOrInvalidSchedules() {
    for source in [
        "A :a, after b, 2d\nB :b, after a, 1d", "A :after missing, 1d", "A :2026-02-29, 1d",
        "A :2026-03-01, 2026-02-28", "A :2026-01-01, 1dX"
    ] {
        #expect(throws: MermaidError.syntax(line: 2)) { try MermaidGantt.parse("gantt\n" + source) }
    }
}
