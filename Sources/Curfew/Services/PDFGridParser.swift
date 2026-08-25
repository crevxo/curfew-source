import Foundation
import PDFKit
import CoreGraphics

/// Reads a wall-calendar PDF — the kind laid out as month grids where what a day
/// *means* is carried by the colour of its cell and decoded by a legend.
///
/// Reading such a page as text is hopeless. PDFKit returns the day numbers of every
/// month interleaved into one scrambled run, and on many files the per-character
/// positions it reports are simply wrong — on the calendar this was built against,
/// the word "First" from a caption at the foot of the page is reported as sitting
/// inside the September grid. Worse, none of the text says what any day means. The
/// meaning is only in the paint.
///
/// So this reads the page the way a person does, working from shapes rather than
/// from the text stream:
///
///   1. render the page and find every solid patch of colour on it;
///   2. the patches with nothing printed on them are the legend chips — read the
///      caption printed beside each one to learn what that colour means;
///   3. the patches with only numbers on them are coloured day cells — read the
///      numbers, and take the meaning from the patch's colour.
///
/// Text is always pulled by asking PDFKit what sits inside a given rectangle, which
/// is reliable, rather than by trusting where it claims each character is.
///
/// Nothing here is tied to one school or one layout. Returns an empty array when the
/// page does not look like a colour-coded grid, so the caller can fall back to
/// reading it as a list of dated lines.
enum PDFGridParser {

    // MARK: - Types

    struct RGB: Hashable {
        var r: Int, g: Int, b: Int

        var isNearWhite: Bool { r > 232 && g > 232 && b > 232 }
        var isNearBlack: Bool { r < 60 && g < 60 && b < 60 }

        /// Light neutral greys are the ruled lines and shadows of a table, never a
        /// colour that means something. Saturated and dark tones are kept.
        var isPaleGrey: Bool {
            let spread = max(r, max(g, b)) - min(r, min(g, b))
            return spread < 20 && (r + g + b) / 3 > 110
        }

        /// Squared distance. Used only for near-neutral tones, where hue is noise.
        func distance(to other: RGB) -> Int {
            let dr = r - other.r, dg = g - other.g, db = b - other.b
            return dr * dr + dg * dg + db * db
        }

        /// Hue in degrees, plus how colourful and how bright the tone is.
        private var hsv: (hue: Double, saturation: Double, value: Double) {
            let rf = Double(r) / 255, gf = Double(g) / 255, bf = Double(b) / 255
            let high = max(rf, max(gf, bf)), low = min(rf, min(gf, bf))
            let delta = high - low
            var hue = 0.0
            if delta > 0.0001 {
                if high == rf { hue = 60 * ((gf - bf) / delta).truncatingRemainder(dividingBy: 6) }
                else if high == gf { hue = 60 * ((bf - rf) / delta + 2) }
                else { hue = 60 * ((rf - gf) / delta + 4) }
            }
            if hue < 0 { hue += 360 }
            return (hue, high > 0 ? delta / high : 0, high)
        }

        /// Everything `match` needs, worked out once. It compares every cell
        /// against every legend key, and `hsv` was being recomputed on both sides
        /// of each comparison.
        var tone: (hue: Double, saturation: Double, value: Double, colourful: Bool) {
            let t = hsv
            return (t.hue, t.saturation, t.value, t.saturation > 0.18 && t.value > 0.25)
        }
    }

    private struct Blob {
        var rect: CGRect
        var colour: RGB
    }

    private struct LegendEntry {
        var label: String
        var colour: RGB
        var meansDayOff: Bool
    }

    private static let monthNames: [String: Int] = [
        "JANUARY": 1, "FEBRUARY": 2, "MARCH": 3, "APRIL": 4, "MAY": 5, "JUNE": 6,
        "JULY": 7, "AUGUST": 8, "SEPTEMBER": 9, "OCTOBER": 10, "NOVEMBER": 11, "DECEMBER": 12,
        "JAN": 1, "FEB": 2, "MAR": 3, "APR": 4, "JUN": 6, "JUL": 7,
        "AUG": 8, "SEP": 9, "SEPT": 9, "OCT": 10, "NOV": 11, "DEC": 12
    ]

    // MARK: - Entry point

    static func parse(document: PDFDocument, headingYear: Int?) -> [CalendarCandidate] {
        var candidates: [CalendarCandidate] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            candidates.append(contentsOf: parse(page: page, headingYear: headingYear))
        }
        return ICSParser.deduplicate(candidates)
    }

    private static func parse(page: PDFPage, headingYear: Int?) -> [CalendarCandidate] {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 1, bounds.height > 1,
              let canvas = Canvas(page: page, bounds: bounds) else { return [] }

        let blobs = canvas.colourBlobs()
        guard blobs.count >= 4 else { return [] }

        // Classify every patch of colour by what is printed on it.
        var chips: [Blob] = []           // nothing printed — a legend key
        var dayCells: [(blob: Blob, numbers: [Int])] = []
        var headers: [(month: Int, rect: CGRect)] = []

        for blob in blobs {
            let inside = text(in: blob.rect.insetBy(dx: 0.5, dy: 0.5), of: page)

            if inside.isEmpty {
                chips.append(blob)
                continue
            }
            if let month = monthName(in: inside) {
                headers.append((month, blob.rect))
                continue
            }
            let numbers = dayNumbers(in: inside)
            if !numbers.isEmpty { dayCells.append((blob, numbers)) }
        }

        guard headers.count >= 2, !dayCells.isEmpty else { return [] }

        let legend = readLegend(chips: chips, blobs: blobs, page: page, pageBounds: bounds)
        guard legend.count >= 2 else { return [] }

        let startMonth = openingMonth(headers: headers)
        var results: [CalendarCandidate] = []

        for cell in dayCells {
            guard let entry = match(cell.blob.colour, to: legend) else { continue }
            guard let header = owningMonth(for: cell.blob.rect, headers: headers) else { continue }
            guard let year = resolveYear(month: header.month,
                                         startMonth: startMonth,
                                         headingYear: headingYear) else { continue }

            for day in cell.numbers {
                guard let date = makeDate(year: year, month: header.month, day: day) else { continue }
                results.append(CalendarCandidate(
                    date: date,
                    title: entry.label,
                    include: entry.meansDayOff,
                    uncertainty: entry.meansDayOff
                        ? nil
                        : "Marked on the calendar, but not as a day off."
                ))
            }
        }

        return results
    }

    // MARK: - Reading text by region

    /// Asks PDFKit what is printed inside a rectangle. This is the only way text is
    /// read here, because per-character positions cannot be trusted.
    private static func text(in rect: CGRect, of page: PDFPage) -> String {
        guard rect.width > 0, rect.height > 0,
              let raw = page.selection(for: rect)?.string else { return "" }
        return raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func monthName(in text: String) -> Int? {
        let words = text.uppercased().components(separatedBy: CharacterSet.letters.inverted)
        for word in words where !word.isEmpty {
            if let month = monthNames[word] { return month }
        }
        return nil
    }

    /// The day numbers printed in a cell. A run of cells sharing one colour merges
    /// into a single patch, so this happily returns several.
    private static func dayNumbers(in text: String) -> [Int] {
        let pieces = text.components(separatedBy: CharacterSet.decimalDigits.inverted)
        var numbers: [Int] = []
        var sawSomethingElse = false

        for piece in text.components(separatedBy: .whitespaces) where !piece.isEmpty {
            let stripped = piece.trimmingCharacters(in: CharacterSet(charactersIn: "-–—.,"))
            if stripped.isEmpty { continue }
            if !stripped.allSatisfy(\.isNumber) { sawSomethingElse = true }
        }
        // Letters mean this is a caption or a panel of prose, not a grid cell.
        guard !sawSomethingElse || !text.contains(where: \.isLetter) else { return [] }

        for piece in pieces where !piece.isEmpty {
            guard piece.count <= 2, let value = Int(piece), (1...31).contains(value) else { continue }
            numbers.append(value)
        }
        return numbers
    }

    // MARK: - Legend

    /// Legend keys are the patches of colour with nothing printed on them. The words
    /// beside a key say what that colour means.
    private static func readLegend(chips: [Blob],
                                   blobs: [Blob],
                                   page: PDFPage,
                                   pageBounds: CGRect) -> [LegendEntry] {
        var entries: [LegendEntry] = []

        for chip in chips {
            guard chip.rect.height < 40, chip.rect.width < 200 else { continue }

            // Read rightwards, stopping before whatever is printed next along that
            // line, so a caption never runs into a neighbouring panel.
            let obstacle = blobs
                .filter { $0.rect.minX > chip.rect.maxX + 1 }
                .filter { $0.rect.maxY > chip.rect.minY && $0.rect.minY < chip.rect.maxY }
                .map(\.rect.minX)
                .min()

            let limit = min(obstacle ?? pageBounds.maxX, chip.rect.maxX + 260)
            let width = limit - chip.rect.maxX - 2
            guard width > 12 else { continue }

            let strip = CGRect(x: chip.rect.maxX + 1,
                               y: chip.rect.minY - 1,
                               width: width,
                               height: chip.rect.height + 2)
            let label = text(in: strip, of: page)

            guard label.filter(\.isLetter).count >= 5, label.count <= 90 else { continue }

            entries.append(LegendEntry(label: label,
                                       colour: chip.colour,
                                       meansDayOff: SkipDayHeuristics.looksLikeClosure(label)))
        }

        // Two captions sharing a colour would make matching ambiguous. Keep the one
        // that actually reads like a day off.
        var byColour: [RGB: LegendEntry] = [:]
        for entry in entries {
            if let existing = byColour[entry.colour] {
                if entry.meansDayOff, !existing.meansDayOff { byColour[entry.colour] = entry }
            } else {
                byColour[entry.colour] = entry
            }
        }
        return Array(byColour.values)
    }

    /// Matches a cell's fill to a legend key, by hue rather than by raw colour.
    ///
    /// Calendars are not made carefully. The one this was built against fills most
    /// teacher-workday cells with pure cyan but prints the legend chip, and one
    /// stray cell, in a paler cyan. Those are the same colour to a reader and must
    /// be the same colour here. Hue survives that kind of tint-and-shade drift,
    /// while still keeping red apart from orange.
    private static func match(_ colour: RGB, to legend: [LegendEntry]) -> LegendEntry? {
        var best: (entry: LegendEntry, score: Double)?
        let mine = colour.tone

        for entry in legend {
            let theirs = entry.colour.tone
            let score: Double
            if mine.colourful, theirs.colourful {
                let raw = abs(mine.hue - theirs.hue).truncatingRemainder(dividingBy: 360)
                let gap = min(raw, 360 - raw)
                guard gap < 14 else { continue }
                // Ignore a tone that is merely the same hue at a wildly different
                // brightness, such as navy against pale blue.
                guard abs(mine.value - theirs.value) < 0.45 else { continue }
                score = gap
            } else {
                let distance = Double(colour.distance(to: entry.colour))
                guard distance < 3_600 else { continue }
                score = 14 + distance / 3_600
            }
            if best == nil || score < best!.score { best = (entry, score) }
        }

        return best?.entry
    }

    // MARK: - Months and years

    /// Picks the month grid a cell belongs to: the header above it that is both
    /// closest vertically and best aligned horizontally.
    private static func owningMonth(for rect: CGRect,
                                    headers: [(month: Int, rect: CGRect)]) -> (month: Int, rect: CGRect)? {
        var best: (header: (month: Int, rect: CGRect), cost: CGFloat)?
        for header in headers {
            let drop = header.rect.midY - rect.midY
            guard drop > 0, drop < 300 else { continue }
            let overlap = min(header.rect.maxX, rect.maxX) - max(header.rect.minX, rect.minX)
            let misalignment = overlap > 0 ? 0 : abs(header.rect.midX - rect.midX)
            let cost = drop + 3 * misalignment
            if best == nil || cost < best!.cost { best = (header, cost) }
        }
        return best?.header
    }

    /// The month the calendar opens with, reading the top row first, left to right.
    private static func openingMonth(headers: [(month: Int, rect: CGRect)]) -> Int {
        guard let first = headers.min(by: { lhs, rhs in
            if abs(lhs.rect.midY - rhs.rect.midY) > 20 { return lhs.rect.midY > rhs.rect.midY }
            return lhs.rect.minX < rhs.rect.minX
        }) else { return 1 }
        return first.month
    }

    /// A calendar headed "2026-2027" runs from its opening month onwards, so months
    /// at or after that take the first year and the rest roll into the next.
    private static func resolveYear(month: Int, startMonth: Int, headingYear: Int?) -> Int? {
        guard let headingYear else { return nil }
        guard startMonth > 1 else { return headingYear }
        return month >= startMonth ? headingYear : headingYear + 1
    }

    private static func makeDate(year: Int, month: Int, day: Int) -> Date? {
        Calendar.current.strictDate(year: year, month: month, day: day)
    }

    // MARK: - Pixels

    /// The rendered page, used to find where the colour is.
    private final class Canvas {
        private let bounds: CGRect
        private let scale: CGFloat = 3
        private let width: Int
        private let height: Int
        private let data: UnsafeMutablePointer<UInt8>

        /// Held for as long as the pixels are read. `data` points into this
        /// context's buffer; without a strong reference the context would be
        /// released at the end of `init` and every read would touch freed memory.
        private let context: CGContext

        init?(page: PDFPage, bounds: CGRect) {
            self.bounds = bounds
            width = Int(bounds.width * scale)
            height = Int(bounds.height * scale)
            guard width > 0, height > 0, width * height < 40_000_000,
                  let context = CGContext(data: nil,
                                          width: width,
                                          height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
                  let buffer = context.data else { return nil }

            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -bounds.minX, y: -bounds.minY)
            page.draw(with: .mediaBox, to: context)

            self.context = context
            self.data = buffer.bindMemory(to: UInt8.self, capacity: width * height * 4)
        }

        private func pixel(x: Int, yFromBottom: Int) -> RGB? {
            guard x >= 0, x < width, yFromBottom >= 0, yFromBottom < height else { return nil }
            let row = height - 1 - yFromBottom
            let offset = row * width * 4 + x * 4
            return RGB(r: Int(data[offset]), g: Int(data[offset + 1]), b: Int(data[offset + 2]))
        }

        /// Print colours are flat, but rendering smears their edges. Rounding into
        /// buckets makes two patches of the same fill compare equal.
        private func quantise(_ colour: RGB) -> RGB {
            func bucket(_ value: Int) -> Int { min(255, (value / 16) * 16 + 8) }
            return RGB(r: bucket(colour.r), g: bucket(colour.g), b: bucket(colour.b))
        }

        /// Every solid patch of colour on the page, found by flood-filling a coarse
        /// grid. Ink and paper are ignored, so what comes back is the fills: legend
        /// chips, coloured day cells, header bars.
        func colourBlobs() -> [Blob] {
            let step = 3                                    // pixels per grid cell
            let gridWidth = width / step
            let gridHeight = height / step
            guard gridWidth > 4, gridHeight > 4 else { return [] }

            var colours = [RGB?](repeating: nil, count: gridWidth * gridHeight)
            for gy in 0..<gridHeight {
                for gx in 0..<gridWidth {
                    guard let raw = pixel(x: gx * step, yFromBottom: gy * step),
                          !raw.isNearWhite, !raw.isNearBlack, !raw.isPaleGrey else { continue }
                    colours[gy * gridWidth + gx] = quantise(raw)
                }
            }

            var visited = [Bool](repeating: false, count: gridWidth * gridHeight)
            var blobs: [Blob] = []
            var queue: [Int] = []

            for start in 0..<(gridWidth * gridHeight) {
                guard !visited[start], let colour = colours[start] else { continue }

                queue.removeAll(keepingCapacity: true)
                queue.append(start)
                visited[start] = true

                var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min
                var count = 0
                var head = 0

                while head < queue.count {
                    let index = queue[head]; head += 1
                    let gx = index % gridWidth, gy = index / gridWidth
                    minX = min(minX, gx); maxX = max(maxX, gx)
                    minY = min(minY, gy); maxY = max(maxY, gy)
                    count += 1

                    for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                        let nx = gx + dx, ny = gy + dy
                        guard nx >= 0, nx < gridWidth, ny >= 0, ny < gridHeight else { continue }
                        let neighbour = ny * gridWidth + nx
                        guard !visited[neighbour], colours[neighbour] == colour else { continue }
                        visited[neighbour] = true
                        queue.append(neighbour)
                    }
                }

                let cells = (maxX - minX + 1) * (maxY - minY + 1)
                guard count >= 12, Double(count) / Double(cells) >= 0.6 else { continue }

                let pointsPerCell = CGFloat(step) / scale
                let rect = CGRect(x: bounds.minX + CGFloat(minX) * pointsPerCell,
                                  y: bounds.minY + CGFloat(minY) * pointsPerCell,
                                  width: CGFloat(maxX - minX + 1) * pointsPerCell,
                                  height: CGFloat(maxY - minY + 1) * pointsPerCell)
                // Anything this thin is a ruled line between cells, not a fill.
                guard rect.width >= 4, rect.height >= 4 else { continue }
                blobs.append(Blob(rect: rect, colour: colour))
            }

            return blobs
        }
    }
}
