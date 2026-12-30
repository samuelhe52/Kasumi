import Foundation

extension MermaidGantt {
    enum Tick {
        case fixed(TimeInterval, offset: TimeInterval = 0)
        case months(Int)

        init?(_ text: String) {
            let digits = text.prefix(while: \.isNumber)
            guard let count = Int(digits), (1...120_000).contains(count) else { return nil }
            let n = TimeInterval(count)
            switch text.dropFirst(digits.count) {
            case "millisecond": self = .fixed(n / 1000)
            case "second": self = .fixed(n)
            case "minute": self = .fixed(n * 60)
            case "hour": self = .fixed(n * 3600)
            case "day": self = .fixed(n * day)
            case "week": self = .fixed(n * 7 * day, offset: 3 * day)  // First Sunday after the epoch.
            case "month": self = .months(count)
            default: return nil
            }
        }

        static func automatic(span: TimeInterval) -> Tick {
            let target = span / 6
            let steps: [TimeInterval] = [
                0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30,
                60, 120, 300, 600, 900, 1800, 3600, 7200, 10_800, 21_600, 43_200, day, 2 * day, 7 * day, 14 * day
            ]
            if let step = steps.first(where: { $0 >= target }) { return .fixed(step) }
            let months = [1, 2, 3, 6, 12, 24, 60, 120, 300, 600, 1200, 3000, 6000, 12_000, 24_000]
            return .months(months.first(where: { Double($0) * 30 * day >= target }) ?? 24_000)
        }

        func dates(from start: Date, to end: Date) throws -> [Date] {
            var dates: [Date] = []
            switch self {
            case .fixed(let step, let offset):
                // Integer milliseconds keep an exact first tick for fractional Unix timestamps.
                let stride = Int64((step * 1000).rounded())
                let origin = Int64(offset * 1000)
                let first = Int64((start.timeIntervalSince1970 * 1000).rounded())
                let last = Int64((end.timeIntervalSince1970 * 1000).rounded())
                let delta = ((origin - first) % stride + stride) % stride
                for ms in Swift.stride(from: first + delta, through: last, by: Int(stride)) {
                    guard dates.count < 512 else { throw MermaidError.tooLarge }
                    dates.append(Date(timeIntervalSince1970: Double(ms) / 1000))
                }
            case .months(let count):
                let c = calendar.dateComponents([.year, .month], from: start)
                let month = c.year! * 12 + c.month! - 1
                let aligned = max(12, month - month % count)
                var tick = calendar.date(from: DateComponents(year: aligned / 12, month: aligned % 12 + 1))
                while let date = tick, date <= end {
                    guard dates.count < 512 else { throw MermaidError.tooLarge }
                    if date >= start { dates.append(date) }
                    tick = calendar.date(byAdding: .month, value: count, to: date)
                }
            }
            return dates.isEmpty ? [start] : dates
        }
    }

    struct AxisFormat {
        private enum Part {
            case literal(String)
            case field(Character, Character?)
        }
        private var parts: [Part] = []

        init(_ text: String, line: Int) throws {
            guard !text.isEmpty, text.utf8.count <= 100 else { throw MermaidError.unsupported(line: line) }
            var rest = text[...]
            while !rest.isEmpty {
                if rest.first != "%" {
                    let literal = rest.prefix(while: { $0 != "%" })
                    parts.append(.literal(String(literal)))
                    rest = rest.dropFirst(literal.count)
                    continue
                }
                rest.removeFirst()
                var padding: Character?
                if let c = rest.first, "_-0".contains(c) { padding = rest.removeFirst() }
                guard let code = rest.first, "aAbBdeHIjmMLpSUwWxyYXZsQ%".contains(code) else {
                    throw MermaidError.unsupported(line: line)
                }
                parts.append(.field(code, padding))
                rest.removeFirst()
            }
        }

        func label(_ date: Date) -> String {
            let ms = Int64((date.timeIntervalSince1970 * 1000).rounded())
            let whole = Date(timeIntervalSince1970: floor(Double(ms) / 1000))
            let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: whole)
            let weekday = c.weekday! - 1
            var result = ""
            for part in parts {
                guard case .field(let code, let pad) = part else {
                    if case .literal(let text) = part { result += text }
                    continue
                }
                func number(_ value: Int, _ width: Int = 2) -> String {
                    let digits = String(value)
                    if pad == "-" || digits.count >= width { return digits }
                    return String(
                        repeating: pad == "_" || (pad == nil && code == "e") ? " " : "0",
                        count: width - digits.count) + digits
                }
                switch code {
                case "Y": result += number(c.year!, 4)
                case "y": result += number(c.year! % 100)
                case "m": result += number(c.month!)
                case "b": result += calendar.shortMonthSymbols[c.month! - 1]
                case "B": result += calendar.monthSymbols[c.month! - 1]
                case "d", "e": result += number(c.day!)
                case "a": result += calendar.shortWeekdaySymbols[weekday]
                case "A": result += calendar.weekdaySymbols[weekday]
                case "w": result += String(weekday)
                case "j": result += number(calendar.ordinality(of: .day, in: .year, for: whole)!, 3)
                case "U", "W":
                    let day = calendar.ordinality(of: .day, in: .year, for: whole)! - 1
                    let offset = code == "U" ? weekday : (weekday + 6) % 7
                    result += number((day + 7 - offset) / 7)
                case "H": result += number(c.hour!)
                case "I": result += number((c.hour! + 11) % 12 + 1)
                case "p": result += c.hour! < 12 ? "AM" : "PM"
                case "M": result += number(c.minute!)
                case "S": result += number(c.second!)
                case "L": result += number(Int((ms % 1000 + 1000) % 1000), 3)
                case "s": result += String(Int64(whole.timeIntervalSince1970))
                case "Q": result += String(ms)
                case "x": result += "\(number(c.month!))/\(number(c.day!))/\(number(c.year!, 4))"
                case "X": result += "\(number(c.hour!)):\(number(c.minute!)):\(number(c.second!))"
                case "Z": result += "+0000"
                default: result += "%"
                }
            }
            return result
        }
    }
}
