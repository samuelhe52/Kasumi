import CoreGraphics
import Foundation

extension MermaidGantt {
    static func layout(
        source: String, textStyle: MermaidTextStyle, palette: MermaidPalette, fallbackTitle: String?
    ) throws -> MermaidScene {
        let diagram = try parse(source)
        let tasks = diagram.tasks
        let start = tasks.lazy.map(\.start).min()!
        let end = tasks.lazy.map(\.end).max()!
        let span = end.timeIntervalSince(start)
        let interval = diagram.tickInterval ?? .automatic(span: span)
        let format = try diagram.axisFormat ?? AxisFormat(defaultFormat(span: span, input: diagram.dateFormat), line: 1)
        let ticks = try interval.dates(from: start, to: end)

        // A separate label column keeps short and overlapping tasks readable, including
        // repeated names across sections. All sections share one scale.
        let labels = tasks.map { textStyle.measure($0.label, role: 0) }
        let rowHeight = max(25, labels.lazy.map(\.height).max()! + 8)
        let left = labels.lazy.map(\.width).max()! + 22
        let plotWidth: CGFloat = 320
        let right = left + plotWidth
        let midX = right / 2
        func x(_ date: Date) -> CGFloat {
            guard span > 0 else { return left + plotWidth / 2 }
            return left + plotWidth * date.timeIntervalSince(start) / span
        }

        var bounds = CGRect(x: 0, y: 0, width: right + 10, height: 0)
        var commands: [MermaidCommand] = []
        func label(_ text: String, at point: CGPoint, size: CGSize, role: Int) {
            let rect = CGRect(origin: point, size: size)
            bounds = bounds.union(rect)
            commands.append(.text(text, rect, role: role))
        }
        var y: CGFloat = 0
        if let title = diagram.title ?? fallbackTitle, !title.isEmpty {
            let size = textStyle.measure(title, role: 10)
            label(title, at: CGPoint(x: midX - size.width / 2, y: y), size: size, role: 10)
            y += size.height + 12
        }

        // Thin the labels, not the requested grid. A tick may be wider than its interval.
        var axis: [(text: String, x: CGFloat, size: CGSize)] = []
        var lastRight = -CGFloat.infinity
        for date in ticks {
            let text = format.label(date)
            if axis.last?.text == text { continue }
            let size = textStyle.measure(text, role: 11)
            let origin = x(date) - size.width / 2
            guard origin >= lastRight + 8 else { continue }
            axis.append((text, origin, size))
            lastRight = origin + size.width
        }
        let grid = CGMutablePath()
        let gridColor = palette.nodeStroke.copy(alpha: 0.35)
        var first = 0
        var group = 0
        while first < tasks.count {
            let section = tasks[first].section
            var next = first + 1
            while next < tasks.count && tasks[next].section == section { next += 1 }
            let fill = palette.color(tint: 28 + group % 8)
            let edge = palette.color(tint: 36 + group % 8)
            if let section {
                let size = textStyle.measure(section, role: 8)
                let band = CGRect(x: 0, y: y, width: max(right + 10, size.width + 20), height: size.height + 8)
                bounds = bounds.union(band)
                commands.append(.roundRect(band, radius: 4, fill: fill.copy(alpha: 0.14), stroke: nil, width: 0))
                label(section, at: CGPoint(x: 9, y: y + 4), size: size, role: 8)
                y = band.maxY + 3
            }
            let bottom = y + CGFloat(next - first) * rowHeight
            for date in ticks {
                let position = x(date)
                grid.move(to: CGPoint(x: position, y: y))
                grid.addLine(to: CGPoint(x: position, y: bottom))
            }
            for index in first..<next {
                let task = tasks[index]
                let size = labels[index]
                let midY = y + rowHeight / 2
                label(task.label, at: CGPoint(x: 8, y: midY - size.height / 2), size: size, role: 0)
                let a = x(task.start)
                let b = x(task.end)
                let critical = task.tags.contains(.crit)
                let done = task.tags.contains(.done)
                let active = task.tags.contains(.active)
                let stroke = critical ? palette.color(tint: 3) : (done ? palette.nodeStroke : edge)
                let color = done ? palette.nodeFill : (active ? edge : fill)
                let width: CGFloat = critical ? 2.5 : 1
                let dash: [CGFloat] = done ? [4, 2] : []
                if task.tags.contains(.milestone) {
                    let center = (a + b) / 2
                    let path = CGMutablePath()
                    path.move(to: CGPoint(x: center, y: midY - 8))
                    path.addLine(to: CGPoint(x: center + 8, y: midY))
                    path.addLine(to: CGPoint(x: center, y: midY + 8))
                    path.addLine(to: CGPoint(x: center - 8, y: midY))
                    path.closeSubpath()
                    commands.append(.path(path, fill: color, stroke: stroke, width: width, dash: dash))
                } else {
                    let bar = CGRect(x: a, y: midY - 7, width: max(1, b - a), height: 14)
                    commands.append(
                        .roundRect(
                            bar, radius: min(3, bar.width / 2), fill: color,
                            stroke: stroke, width: width, dash: dash))
                }
                y += rowHeight
            }
            y += 6
            group += 1
            first = next
        }
        commands.insert(.path(grid, fill: nil, stroke: gridColor, width: 0.8, dash: []), at: 0)
        for tick in axis {
            label(tick.text, at: CGPoint(x: tick.x, y: y), size: tick.size, role: 11)
        }
        return MermaidScene(bounds: bounds.insetBy(dx: -2, dy: -2), commands: commands)
    }

    private static func defaultFormat(span: TimeInterval, input: String) -> String {
        if span == 0 {
            if input == "x" || input == "X" { return "%Y-%m-%d %H:%M:%S.%L" }
            guard input.contains("H") else { return "%Y-%m-%d" }
            let date = input.contains("Y") ? "%Y-%m-%d " : ""
            let seconds = input.contains("S") ? ":%S.%L" : (input.contains("s") ? ":%S" : "")
            return date + "%H:%M" + seconds
        }
        if span >= day { return "%Y-%m-%d" }
        if span < 1 { return "%S.%L" }
        return span < 3600 ? "%H:%M:%S" : "%H:%M"
    }
}
