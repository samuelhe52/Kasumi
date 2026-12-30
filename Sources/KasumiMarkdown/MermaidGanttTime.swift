import Foundation

extension MermaidGantt {
    // A diagram has no device time zone. UTC also keeps a day the same width across DST changes.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()
    static let day: TimeInterval = 86_400
    static let epoch = Date(timeIntervalSince1970: 0)

    static func checked(_ date: Date, line: Int) throws -> Date {
        // Limit arithmetic and tick formatting to four-digit calendar years.
        guard (-62_135_596_800..<253_402_300_800).contains(date.timeIntervalSince1970) else {
            throw MermaidError.syntax(line: line)
        }
        return date
    }

    struct InputFormat {
        private let pattern: String
        private let formatter: DateFormatter?

        init(_ pattern: String, line: Int) throws {
            self.pattern = pattern
            if pattern == "X" || pattern == "x" {
                formatter = nil
                return
            }
            // Translate only known dateFormat fields. Passing through unknown characters to ICU
            // can quietly change the meaning (in particular week-years and day-of-year).
            guard !pattern.isEmpty, pattern.utf8.count <= 80 else { throw MermaidError.unsupported(line: line) }
            let tokens = [
                "YYYY": "yyyy", "YY": "yy", "MMMM": "MMMM", "MMM": "MMM", "MM": "MM", "M": "M",
                "D": "d", "DD": "dd", "H": "H", "HH": "HH", "m": "m", "mm": "mm", "s": "s", "ss": "ss",
                "S": "S", "SS": "SS", "SSS": "SSS", "T": "'T'"
            ]
            var rest = pattern[...]
            var icu = ""
            while let c = rest.first {
                if "-./ :".contains(c) {
                    icu.append(rest.removeFirst())
                } else {
                    let token = rest.prefix(while: { $0 == c })
                    guard let field = tokens[String(token)] else { throw MermaidError.unsupported(line: line) }
                    icu += field
                    rest = rest.dropFirst(token.count)
                }
            }
            guard pattern.contains("Y") || pattern.contains("H") else { throw MermaidError.unsupported(line: line) }
            let f = DateFormatter()
            f.locale = calendar.locale
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.defaultDate = epoch
            f.dateFormat = icu
            formatter = f
        }

        func date(_ value: String, line: Int) throws -> Date {
            if let formatter {
                guard let date = formatter.date(from: value), formatter.string(from: date) == value else {
                    throw MermaidError.syntax(line: line)
                }
                return try checked(date, line: line)
            }
            guard let seconds = Double(value), value.allSatisfy({ "-0123456789.".contains($0) }) else {
                throw MermaidError.syntax(line: line)
            }
            let milliseconds = pattern == "X" ? seconds * 1000 : seconds
            return try checked(Date(timeIntervalSince1970: milliseconds.rounded() / 1000), line: line)
        }
    }

    enum Duration {
        case seconds(TimeInterval)
        case months(Int)

        init?(_ text: String) {
            let suffix = text.hasSuffix("ms") ? "ms" : String(text.suffix(1))
            let number = text.dropLast(suffix.count)
            guard let value = Double(number), value.isFinite, number.allSatisfy({ "0123456789.".contains($0) })
            else { return nil }
            switch suffix {
            case "ms": self = .seconds(value / 1000)
            case "s": self = .seconds(value)
            case "m": self = .seconds(value * 60)
            case "h": self = .seconds(value * 3600)
            case "d": self = .seconds(value * day)
            case "w": self = .seconds(value * 7 * day)
            case "M", "y":
                guard let count = Int(number), count <= 120_000 else { return nil }
                self = .months(count * (suffix == "y" ? 12 : 1))
            default: return nil
            }
        }

        func end(from start: Date, line: Int) throws -> Date {
            switch self {
            case .seconds(let seconds): return try checked(start.addingTimeInterval(seconds), line: line)
            case .months(let count):
                guard let date = calendar.date(byAdding: .month, value: count, to: start) else {
                    throw MermaidError.syntax(line: line)
                }
                return try checked(date, line: line)
            }
        }
    }

    struct Exclusions {
        var weekend = 7  // Saturday, in Calendar weekday numbering
        var weekends = false
        var weekdays = Set<Int>()
        var dates = Set<Date>()
        private var remainingDays = 65_536

        mutating func exclude(_ token: String, format: InputFormat, line: Int) throws {
            if token == "weekends" {
                weekends = true
            } else if let index = calendar.weekdaySymbols.firstIndex(where: { $0.lowercased() == token }) {
                weekdays.insert(index + 1)
            } else {
                dates.insert(calendar.startOfDay(for: try format.date(token, line: line)))
            }
        }

        // A weekend inside a task stretches its bar. A trailing weekend instead leaves a gap
        // before the next dependent task. Explicit end dates never move.
        mutating func extend(from start: Date, to end: Date, line: Int) throws -> (finish: Date, barEnd: Date) {
            guard weekends || !weekdays.isEmpty || !dates.isEmpty else { return (end, end) }
            var finish = end
            var barEnd = end
            var cursor = start.addingTimeInterval(day)
            while cursor <= finish {
                guard remainingDays > 0 else { throw MermaidError.tooLarge }
                remainingDays -= 1
                let weekday = calendar.component(.weekday, from: cursor)
                if (weekends && (weekday == weekend || weekday == weekend % 7 + 1)) || weekdays.contains(weekday)
                    || (!dates.isEmpty && dates.contains(calendar.startOfDay(for: cursor)))
                {
                    finish = try checked(finish.addingTimeInterval(day), line: line)
                } else if cursor < finish {
                    barEnd = finish
                }
                cursor.addTimeInterval(day)
            }
            return (finish, barEnd)
        }
    }
}
