import Foundation

struct DocumentPageSlice {
    let range: Range<CGFloat>
    /// Oversized indivisible content is uniformly reduced to fit one page.
    let scale: CGFloat
    /// Code caption or table header to repeat above a continued block.
    var continuationHeader: Range<CGFloat>? = nil
}

struct ContinuedBlock {
    let range: Range<CGFloat>
    let header: Range<CGFloat>
}

struct PaginationBand {
    struct ProseLine {
        let paragraph: Int
        let index: Int
        let count: Int
    }

    var range: Range<CGFloat>
    var keepWithNext = false
    /// Like `keepWithNext`, but not when both would have to shrink to fit a page.
    var introducesNext = false
    var proseLine: ProseLine? = nil
}

enum DocumentPaginator {
    private struct IndivisibleBand {
        var range: Range<CGFloat>
        var firstProseLine: PaginationBand.ProseLine?
        var lastProseLine: PaginationBand.ProseLine?
    }

    static func pages(for layout: DocumentLayout, contentHeight: CGFloat) throws -> [DocumentPageSlice] {
        var bands: [PaginationBand] = []
        // A marker shares its item's first line.
        for (paragraph, item) in layout.paragraphs.enumerated() where !item.isMarker {
            let heading = layout.headingPositions.values.contains { abs($0 - item.origin.y) < 0.01 }
            let lines = item.paragraph.lines
            let count = lines.count
            for (index, line) in lines.enumerated() {
                let top = item.origin.y + line.origin.y - line.ascent
                // Declared font heights can overlap under tight line spacing.
                let limit =
                    index + 1 < count ? lines[index + 1].origin.y - lines[index + 1].ascent : item.paragraph.height
                let bottom = item.origin.y + min(line.origin.y + line.descent, limit)
                let introducesImage = index + 1 < count && item.paragraph.attributed.isImage(lines[index + 1].range)
                let proseLine =
                    item.isBodyParagraph && count > 1
                    ? PaginationBand.ProseLine(paragraph: paragraph, index: index, count: count) : nil
                bands.append(
                    PaginationBand(
                        range: top..<max(top, bottom), keepWithNext: heading,
                        introducesNext: introducesImage
                            || index == count - 1 && layout.introductions.contains(paragraph),
                        proseLine: proseLine))
            }
        }
        for rect in layout.imageBounds { bands.append(PaginationBand(range: rect.minY..<rect.maxY)) }
        for range in layout.paginationGroups { bands.append(PaginationBand(range: range)) }
        for range in layout.introductoryGroups { bands.append(PaginationBand(range: range, introducesNext: true)) }
        // Quote bars span independent lines and list items. The PDF page clip
        // splits the stroke; treating it as content would shrink the whole quote.
        // Table rows already form groups; their shared rules would join them all.
        for rule in layout.rules where !rule.isQuoteBar && rule.tableIndex == nil {
            let top = min(rule.start.y, rule.end.y) - rule.width / 2
            let bottom = max(rule.start.y, rule.end.y) + rule.width / 2
            bands.append(PaginationBand(range: top..<bottom))
        }
        let code = layout.codeBlocks.map(\.block).filter { $0.captionFrame != nil }.map {
            ContinuedBlock(
                range: $0.frame.minY..<$0.frame.maxY, header: $0.frame.minY..<$0.contentFrame.minY)
        }
        // A header that fills much of the page would crowd out the rows.
        let tables = layout.continuedTables.filter {
            $0.header.upperBound - $0.header.lowerBound <= contentHeight / 3
        }
        return try pages(
            bands: bands, height: layout.height, contentHeight: contentHeight,
            continued: (code + tables).sorted { $0.range.lowerBound < $1.range.lowerBound })
    }

    static func pages(
        bands: [PaginationBand], height: CGFloat, contentHeight: CGFloat, continued: [ContinuedBlock] = []
    ) throws -> [DocumentPageSlice] {
        guard height.isFinite, height >= 0, contentHeight.isFinite, contentHeight > 0,
            bands.allSatisfy({
                $0.range.lowerBound.isFinite && $0.range.upperBound.isFinite && $0.range.lowerBound >= 0
            })
        else { throw DocumentExportError.invalidGeometry }
        let sorted = bands.sorted { $0.range.lowerBound < $1.range.lowerBound }
        var indivisible: [IndivisibleBand] = []
        var pendingKeep = false
        var pendingIntroduction = false
        for band in sorted where !band.range.isEmpty {
            let overlaps = indivisible.last.map { band.range.lowerBound < $0.range.upperBound } ?? false
            let introduced =
                pendingIntroduction
                && indivisible.last.map { band.range.upperBound - $0.range.lowerBound <= contentHeight } ?? false
            if let last = indivisible.indices.last, pendingKeep || introduced || overlaps {
                let prior = indivisible[last].range
                indivisible[last].range = prior.lowerBound..<max(prior.upperBound, band.range.upperBound)
                if let line = band.proseLine {
                    if indivisible[last].firstProseLine == nil { indivisible[last].firstProseLine = line }
                    indivisible[last].lastProseLine = line
                }
            } else {
                indivisible.append(
                    IndivisibleBand(range: band.range, firstProseLine: band.proseLine, lastProseLine: band.proseLine))
            }
            pendingKeep = (overlaps && pendingKeep) || band.keepWithNext
            pendingIntroduction = (overlaps && pendingIntroduction) || band.introducesNext
        }
        // Ignore trailing paragraph separation so it cannot create a blank page.
        let end = indivisible.last?.range.upperBound ?? 0
        guard end > 0 else { return [] }
        var start: CGFloat = 0
        var pages: [DocumentPageSlice] = []
        var bandIndex = 0
        var blockIndex = 0
        func continuationHeader(at start: CGFloat, blockIndex: inout Int) -> Range<CGFloat>? {
            while blockIndex < continued.count, continued[blockIndex].range.upperBound <= start { blockIndex += 1 }
            guard blockIndex < continued.count, continued[blockIndex].range.lowerBound < start else { return nil }
            return continued[blockIndex].header
        }
        while start < end {
            let header = continuationHeader(at: start, blockIndex: &blockIndex)
            let headerHeight = header.map { $0.upperBound - $0.lowerBound } ?? 0
            var cut = min(end, start + max(0, contentHeight - headerHeight))
            while bandIndex < indivisible.count, indivisible[bandIndex].range.upperBound <= start { bandIndex += 1 }
            let firstBand = bandIndex
            while bandIndex < indivisible.count, indivisible[bandIndex].range.upperBound <= cut { bandIndex += 1 }
            if bandIndex < indivisible.count {
                let band = indivisible[bandIndex].range
                if band.lowerBound < cut && band.upperBound > cut {
                    cut = band.lowerBound > start + 0.01 ? band.lowerBound : band.upperBound
                }
                // An oversized repeated header must travel with actual content,
                // even when both need scaling to fit a very short page.
                if headerHeight > 0, bandIndex == firstBand, cut <= band.lowerBound {
                    cut = band.upperBound
                }
                if bandIndex > firstBand, let next = indivisible[bandIndex].firstProseLine, next.index > 0 {
                    let first = indivisible[firstBand].firstProseLine
                    let firstLine = if let first, first.paragraph == next.paragraph { first.index } else { 0 }
                    var boundary = bandIndex
                    while boundary > firstBand, let line = indivisible[boundary].firstProseLine,
                        line.paragraph == next.paragraph, line.index > firstLine,
                        line.index - firstLine < 2 || line.count - line.index < 2
                    {
                        boundary -= 1
                    }
                    if boundary > firstBand, boundary < bandIndex {
                        let nextStart = indivisible[boundary].range.lowerBound
                        var nextBlockIndex = blockIndex
                        let nextHeader = continuationHeader(at: nextStart, blockIndex: &nextBlockIndex)
                        let nextHeaderHeight = nextHeader.map { $0.upperBound - $0.lowerBound } ?? 0
                        let nextLimit = nextStart + max(0, contentHeight - nextHeaderHeight)
                        if canPlaceProse(indivisible[boundary...], paragraph: next.paragraph, through: nextLimit) {
                            bandIndex = boundary
                            cut = nextStart
                        }
                    }
                }
            }
            guard cut > start else { throw DocumentExportError.invalidGeometry }
            pages.append(
                DocumentPageSlice(
                    range: start..<cut, scale: min(1, contentHeight / (headerHeight + cut - start)),
                    continuationHeader: header))
            start = cut
        }
        return pages
    }

    private static func canPlaceProse(
        _ bands: ArraySlice<IndivisibleBand>, paragraph: Int, through limit: CGFloat
    ) -> Bool {
        guard let first = bands.first?.firstProseLine, first.paragraph == paragraph else { return false }
        for band in bands {
            guard band.range.upperBound <= limit else { return false }
            guard let last = band.lastProseLine else { continue }
            if last.paragraph != paragraph || last.index == last.count - 1 { return true }
            if last.index - first.index + 1 >= 2 && last.count - last.index - 1 >= 2 { return true }
        }
        return false
    }
}
