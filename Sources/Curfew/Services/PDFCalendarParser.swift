import Foundation
import PDFKit

/// Best-effort reader for a calendar published as a PDF.
///
/// A PDF has no structure worth trusting. PDFKit hands back a page as one run of
/// text with the line breaks and reading order it happens to infer, which is often
/// not the order a human sees. So rather than reading line by line, this finds
/// every date in the document and labels each one with the words that follow it,
/// up to wherever the next date starts. That survives a scrambled layout, and
/// everything it produces goes to the review screen for confirmation.
enum PDFCalendarParser {

    static func parse(url: URL) throws -> [CalendarCandidate] {
        guard let document = PDFDocument(url: url) else { throw CalendarParseError.unreadable }

        var text = ""
        for index in 0..<document.pageCount {
            if let page = document.page(at: index), let pageText = page.string {
                text += pageText + "\n"
            }
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CalendarParseError.noTextLayer
        }

        let headingYear = detectHeadingYear(in: text)
        let academicYearHeading = hasAcademicYearRange(in: text)

        // A wall-calendar grid says what it means in colour, not in words. Try to
        // read it that way first; only fall back to scanning for dated lines when
        // the page turns out to be a plain list.
        let fromGrid = PDFGridParser.parse(document: document, headingYear: headingYear)
        if !fromGrid.isEmpty { return fromGrid }

        let matches = findDates(in: text,
                                headingYear: headingYear,
                                academicYearHeading: academicYearHeading)
        guard !matches.isEmpty else { throw CalendarParseError.nothingFound }

        var candidates: [CalendarCandidate] = []
        for (index, match) in matches.enumerated() {
            let nextStart = index + 1 < matches.count ? matches[index + 1].range.location : (text as NSString).length
            let title = label(in: text, after: match.range, before: nextStart)
            let closure = SkipDayHeuristics.looksLikeClosure(title)

            var notes: [String] = []
            if !match.hadExplicitYear {
                notes.append(headingYear == nil
                    ? "No year was printed with this date."
                    : "The year came from the “\(headingYear!)–\(headingYear! + 1)” heading.")
            }
            if match.wasRange { notes.append("Part of a date range.") }
            if !closure { notes.append("Doesn’t read like a day off.") }

            for day in match.days {
                candidates.append(CalendarCandidate(
                    date: day,
                    title: title.isEmpty ? "Untitled entry" : title,
                    include: closure,
                    uncertainty: notes.isEmpty ? nil : notes.joined(separator: " ")
                ))
            }
        }

        return ICSParser.deduplicate(candidates)
    }

    // MARK: - Labelling

    /// The words sitting between one date and the next. In every calendar layout
    /// worth supporting, that text is the entry's description.
    private static func label(in text: String, after range: NSRange, before nextStart: Int) -> String {
        let ns = text as NSString
        let start = range.location + range.length
        guard nextStart > start, start < ns.length else { return "" }

        var slice = ns.substring(with: NSRange(location: start, length: min(nextStart - start, 120)))
        slice = slice.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        // Strip leading joiners left over from ranges and bullet layouts.
        slice = slice.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n-–—,•|:;"))
        // A description runs until the next sentence-like break.
        if let cut = slice.range(of: #"\s{3,}"#, options: .regularExpression) {
            slice = String(slice[..<cut.lowerBound])
        }
        return String(slice.prefix(70)).trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Year handling

    /// Looks for a heading like "2025-2026" — the way school years, fiscal years and
    /// season calendars are usually titled — and returns the first of the two years.
    /// July through December map to it, January through June to the year after.
    static func detectHeadingYear(in text: String) -> Int? {
        let ranged = #"(20\d{2})\s*[-–—/]\s*(?:20)?\d{2}\b"#
        if let year = firstCapture(ranged, in: text) { return year }
        return firstCapture(#"\b(20\d{2})\b"#, in: text)
    }

    static func hasAcademicYearRange(in text: String) -> Bool {
        text.range(of: #"20\d{2}\s*[-–—/]\s*(?:20)?\d{2}\b"#,
                   options: .regularExpression) != nil
    }

    private static func firstCapture(_ pattern: String, in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[range])
    }

    static func year(forMonth month: Int,
                     headingStart: Int?,
                     academicYearHeading: Bool) -> Int? {
        guard let headingStart else { return nil }
        return academicYearHeading && month < 7 ? headingStart + 1 : headingStart
    }

    // MARK: - Date extraction

    private struct DateMatch {
        var range: NSRange
        var days: [Date]
        var hadExplicitYear: Bool
        var wasRange: Bool
    }

    private static let monthNames: [String: Int] = [
        "jan": 1, "january": 1, "feb": 2, "february": 2, "mar": 3, "march": 3,
        "apr": 4, "april": 4, "may": 5, "jun": 6, "june": 6, "jul": 7, "july": 7,
        "aug": 8, "august": 8, "sep": 9, "sept": 9, "september": 9,
        "oct": 10, "october": 10, "nov": 11, "november": 11, "dec": 12, "december": 12
    ]

    private static let monthAlternation =
        "jan|january|feb|february|mar|march|apr|april|may|jun|june|jul|july|aug|august|sep|sept|september|oct|october|nov|november|dec|december"

    /// Scans the whole document rather than a line at a time, because PDFKit's line
    /// breaks do not reliably correspond to rows on the page.
    private static func findDates(in text: String,
                                  headingYear: Int?,
                                  academicYearHeading: Bool) -> [DateMatch] {
        var results: [DateMatch] = []

        // "September 5, 2025" · "Sept 5" · "Oct 13 - 17" · "Nov 24 - Nov 28, 2025"
        let namedPattern = "(?i)\\b(\(monthAlternation))\\.?\\s+(\\d{1,2})(?:\\s*(?:[-–—]|to|through)\\s*(?:(\(monthAlternation))\\.?\\s+)?(\\d{1,2}))?(?:\\s*,?\\s*(20\\d{2}))?"

        if let regex = try? NSRegularExpression(pattern: namedPattern) {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let startMonth = capture(match, 1, in: text).flatMap({ monthNames[$0.lowercased()] }),
                      let startDay = capture(match, 2, in: text).flatMap({ Int($0) }) else { continue }

                let endMonth = capture(match, 3, in: text).flatMap { monthNames[$0.lowercased()] } ?? startMonth
                let endDay = capture(match, 4, in: text).flatMap { Int($0) }
                let explicitYear = capture(match, 5, in: text).flatMap { Int($0) }

                guard let startYear = explicitYear ?? year(forMonth: startMonth,
                                                           headingStart: headingYear,
                                                           academicYearHeading: academicYearHeading),
                      let first = makeDate(year: startYear, month: startMonth, day: startDay) else { continue }

                guard let endDay else {
                    results.append(DateMatch(range: match.range, days: [first],
                                             hadExplicitYear: explicitYear != nil, wasRange: false))
                    continue
                }

                // A range that runs backwards through the months has crossed New
                // Year. Only nudge the year forward when it was not already
                // resolved from the heading, which accounts for the roll on its own.
                let endYear: Int
                if let explicitYear {
                    endYear = endMonth < startMonth ? explicitYear + 1 : explicitYear
                } else if let inferred = year(forMonth: endMonth,
                                              headingStart: headingYear,
                                              academicYearHeading: academicYearHeading) {
                    endYear = inferred
                } else {
                    endYear = endMonth < startMonth ? startYear + 1 : startYear
                }

                guard let last = makeDate(year: endYear, month: endMonth, day: endDay),
                      last >= first,
                      last.timeIntervalSince(first) < 120 * 86_400 else {
                    results.append(DateMatch(range: match.range, days: [first],
                                             hadExplicitYear: explicitYear != nil, wasRange: false))
                    continue
                }

                results.append(DateMatch(range: match.range,
                                         days: days(from: first, through: last),
                                         hadExplicitYear: explicitYear != nil,
                                         wasRange: true))
            }
        }

        // "9/5/2025" · "9/5/25" · "9/5"
        if let regex = try? NSRegularExpression(pattern: #"\b(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?\b"#) {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                // Skip anything already covered by a written-out month.
                if results.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 }) { continue }

                guard let month = capture(match, 1, in: text).flatMap({ Int($0) }),
                      let day = capture(match, 2, in: text).flatMap({ Int($0) }) else { continue }

                var explicitYear = capture(match, 3, in: text).flatMap { Int($0) }
                if let value = explicitYear, value < 100 { explicitYear = 2000 + value }

                guard let resolved = explicitYear ?? year(forMonth: month,
                                                          headingStart: headingYear,
                                                          academicYearHeading: academicYearHeading),
                      let date = makeDate(year: resolved, month: month, day: day) else { continue }

                results.append(DateMatch(range: match.range, days: [date],
                                         hadExplicitYear: explicitYear != nil, wasRange: false))
            }
        }

        return results.sorted { $0.range.location < $1.range.location }
    }

    private static func days(from first: Date, through last: Date) -> [Date] {
        var result: [Date] = []
        var cursor = first
        while cursor <= last && result.count < 200 {
            result.append(cursor)
            guard let next = Calendar.current.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = Calendar.current.startOfDay(for: next)
        }
        return result
    }

    private static func capture(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
        guard index < match.numberOfRanges,
              let range = Range(match.range(at: index), in: text) else { return nil }
        let value = String(text[range])
        return value.isEmpty ? nil : value
    }

    private static func makeDate(year: Int, month: Int, day: Int) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day), (2000...2100).contains(year) else { return nil }
        return Calendar.current.strictDate(year: year, month: month, day: day)
    }
}
