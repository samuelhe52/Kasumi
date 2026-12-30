import Foundation

enum MermaidGantt {
    enum Tag: String { case active, done, crit, milestone }

    struct Task {
        let label: String
        let section: String?
        let tags: Set<Tag>
        let start: Date
        let end: Date
    }

    struct Diagram {
        var title: String?
        var dateFormat = "YYYY-MM-DD"
        var axisFormat: AxisFormat?
        var tickInterval: Tick?
        var tasks: [Task] = []
    }

    private struct Row {
        let label: String
        let section: String?
        let tags: Set<Tag>
        let line: Int
        let start: String?
        let end: String
    }

    static func parse(_ source: String) throws -> Diagram {
        var diagram = Diagram()
        var rows: [Row] = []
        var ids: [String: Int] = [:]
        var section: String?
        var formatLine = 1
        var exclusions = Exclusions()
        var excluded: [(String, Int)] = []
        var inclusive = false
        var anonymous: [Int] = []
        for (index, raw) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated().dropFirst() {
            let line = index + 1
            let text = raw.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            let fields = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            let argument = fields.count == 2 ? fields[1].trimmingCharacters(in: .whitespaces) : ""
            switch fields.first {
            case "title": diagram.title = argument
            case "section":
                guard !argument.isEmpty else { throw MermaidError.syntax(line: line) }
                section = argument
            case "dateFormat":
                diagram.dateFormat = argument
                formatLine = line
            case "axisFormat": diagram.axisFormat = try AxisFormat(argument, line: line)
            case "tickInterval":
                guard let tick = Tick(argument) else { throw MermaidError.unsupported(line: line) }
                diagram.tickInterval = tick
            case "excludes":
                guard !argument.isEmpty else { throw MermaidError.syntax(line: line) }
                excluded.append((argument, line))
            // Unlike free-text title and section directives, these take a weekday only.
            // A colon belongs to a task such as "weekend coverage :2026-01-03, 1d".
            case "weekend" where !text.contains(":"):
                guard argument == "friday" || argument == "saturday" else { throw MermaidError.syntax(line: line) }
                exclusions.weekend = argument == "friday" ? 6 : 7
            case "inclusiveEndDates": inclusive = true
            case "todayMarker" where argument == "off": break
            case "accTitle:", "accDescr:": break
            case "weekday" where !text.contains(":"): throw MermaidError.unsupported(line: line)
            case "click", "todayMarker", "includes": throw MermaidError.unsupported(line: line)
            default:
                guard let colon = text.firstIndex(of: ":") else { throw MermaidError.syntax(line: line) }
                let label = text[..<colon].trimmingCharacters(in: .whitespaces)
                var values = text[text.index(after: colon)...].split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }[...]
                var tags = Set<Tag>()
                while let first = values.first, let tag = Tag(rawValue: first) {
                    tags.insert(tag)
                    values.removeFirst()
                }
                if values.first == "vert" { throw MermaidError.unsupported(line: line) }
                guard !label.isEmpty, (1...3).contains(values.count), !values.contains("") else {
                    throw MermaidError.syntax(line: line)
                }
                guard rows.count < 256 else { throw MermaidError.tooLarge }
                if values.count == 3 {
                    let id = values.removeFirst()
                    guard !id.contains(where: \.isWhitespace), ids[id] == nil else {
                        throw MermaidError.syntax(line: line)
                    }
                    ids[id] = rows.count
                } else {
                    anonymous.append(rows.count)
                }
                rows.append(
                    Row(
                        label: label, section: section, tags: tags, line: line,
                        start: values.count == 2 ? values.first : nil, end: values.last!))
            }
        }
        guard !rows.isEmpty else { throw MermaidError.empty }
        // Explicit names take precedence even when declared after an anonymous task.
        var automaticID = 0
        for index in anonymous {
            repeat { automaticID += 1 } while ids["task\(automaticID)"] != nil
            ids["task\(automaticID)"] = index
        }
        let format = try InputFormat(diagram.dateFormat, line: formatLine)
        for (argument, line) in excluded { try exclusions.exclude(argument, format: format, line: line) }
        diagram.tasks = try schedule(rows, ids: ids, format: format, inclusive: inclusive, exclusions: &exclusions)
        return diagram
    }

    // Resolve endpoints, not whole tasks: `until b` needs only b's start, even if b's
    // own finish depends on a later task. Keep source order for drawing and selection.
    private enum Boundary {
        case date(Date)
        case after([Int])
        case until([Int])
        case duration(Duration)
    }

    private static func schedule(
        _ rows: [Row], ids: [String: Int], format: InputFormat, inclusive: Bool, exclusions: inout Exclusions
    ) throws -> [Task] {
        var boundaries: [Boundary] = []
        for (index, row) in rows.enumerated() {
            func references(_ value: String, keyword: String) throws -> [Int]? {
                guard value.hasPrefix(keyword) else { return nil }
                let words = value.split(whereSeparator: \.isWhitespace)
                guard let first = words.first, first == keyword else { return nil }
                guard words.count > 1 else { throw MermaidError.syntax(line: row.line) }
                return try words.dropFirst().map { word in
                    guard let task = ids[String(word)] else { throw MermaidError.syntax(line: row.line) }
                    return task
                }
            }
            if let start = row.start {
                if let tasks = try references(start, keyword: "after") {
                    boundaries.append(.after(tasks))
                } else {
                    boundaries.append(.date(try format.date(start, line: row.line)))
                }
            } else {
                guard index > 0 else { throw MermaidError.syntax(line: row.line) }
                boundaries.append(.after([index - 1]))
            }
            if let tasks = try references(row.end, keyword: "until") {
                boundaries.append(.until(tasks))
            } else if let duration = Duration(row.end) {
                boundaries.append(.duration(duration))
            } else {
                let date = try format.date(row.end, line: row.line)
                boundaries.append(.date(try checked(date.addingTimeInterval(inclusive ? day : 0), line: row.line)))
            }
        }

        // Even a long forward chain must not grow the reader's call stack. Endpoint 2i
        // is task i's start; 2i+1 is its finish.
        var dependents = [[Int]](repeating: [], count: boundaries.count)
        var waiting = [Int](repeating: 0, count: boundaries.count)
        var ready: [Int] = []
        for (endpoint, boundary) in boundaries.enumerated() {
            switch boundary {
            case .date: ready.append(endpoint)
            case .after(let tasks):
                waiting[endpoint] = tasks.count
                for task in tasks { dependents[2 * task + 1].append(endpoint) }
            case .until(let tasks):
                waiting[endpoint] = tasks.count
                for task in tasks { dependents[2 * task].append(endpoint) }
            case .duration:
                waiting[endpoint] = 1
                dependents[endpoint - 1].append(endpoint)
            }
        }
        var dates = [Date](repeating: epoch, count: boundaries.count)
        while let endpoint = ready.popLast() {
            let task = endpoint / 2
            let line = rows[task].line
            switch boundaries[endpoint] {
            case .date(let date):
                // Keep explicitly dated milestones and fixed ranges where the author put them.
                if endpoint.isMultiple(of: 2), case .duration(let duration) = boundaries[endpoint + 1], !duration.isZero {
                    dates[endpoint] = try exclusions.workStart(date, line: line)
                } else {
                    dates[endpoint] = date
                }
            case .after(let tasks):
                let finish = tasks.lazy.map { dates[2 * $0 + 1] }.max()!
                dates[endpoint] = try exclusions.workStart(finish, line: line)
            case .until(let tasks): dates[endpoint] = tasks.lazy.map { dates[2 * $0] }.min()!
            case .duration(let duration):
                let start = dates[endpoint - 1]
                let end = try duration.end(from: start, line: line)
                dates[endpoint] = try exclusions.extend(from: start, to: end, line: line)
            }
            for target in dependents[endpoint] {
                waiting[target] -= 1
                if waiting[target] == 0 { ready.append(target) }
            }
        }
        if let cycle = waiting.firstIndex(where: { $0 != 0 }) { throw MermaidError.syntax(line: rows[cycle / 2].line) }
        return try rows.enumerated().map { index, row in
            let start = dates[2 * index]
            let finish = dates[2 * index + 1]
            guard finish >= start else { throw MermaidError.syntax(line: row.line) }
            return Task(label: row.label, section: row.section, tags: row.tags, start: start, end: finish)
        }
    }
}
