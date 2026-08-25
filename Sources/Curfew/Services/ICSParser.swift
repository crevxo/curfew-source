import Foundation

enum CalendarParseError: LocalizedError {
    case unreadable
    case nothingFound
    case noTextLayer

    var errorDescription: String? {
        switch self {
        case .unreadable:
            return "That file could not be read."
        case .nothingFound:
            return "No dates could be found in that file."
        case .noTextLayer:
            return "That PDF is a picture of a calendar rather than a document, so there is no text in it to read. Ask for a .ics version, or add the days by hand."
        }
    }
}

/// A small, dependency-free .ics reader. It only cares about event titles and the
/// days they cover, which is all a calendar needs to contribute here.
enum ICSParser {

    static func parse(url: URL) throws -> [CalendarCandidate] {
        guard let raw = readText(at: url) else { throw CalendarParseError.unreadable }

        let lines = unfold(raw)
        var candidates: [CalendarCandidate] = []

        var inEvent = false
        var summary = ""
        var start: (date: Date, allDay: Bool)?
        var end: (date: Date, allDay: Bool)?

        for line in lines {
            let upper = line.uppercased()

            if upper.hasPrefix("BEGIN:VEVENT") {
                inEvent = true; summary = ""; start = nil; end = nil
                continue
            }
            if upper.hasPrefix("END:VEVENT") {
                if inEvent, let start {
                    let days = expand(start: start, end: end)
                    let title = summary.isEmpty ? "Untitled event" : summary
                    let closure = SkipDayHeuristics.looksLikeClosure(title)
                    for day in days {
                        candidates.append(CalendarCandidate(
                            date: day,
                            title: title,
                            include: closure,
                            uncertainty: closure ? nil : "Not obviously a day off — tick it if you want it skipped."
                        ))
                    }
                }
                inEvent = false
                continue
            }

            guard inEvent else { continue }

            let (name, params, value) = split(line)
            switch name {
            case "SUMMARY":
                summary = unescape(value)
            case "DTSTART":
                start = parseDate(value, params: params)
            case "DTEND":
                end = parseDate(value, params: params)
            default:
                break
            }
        }

        guard !candidates.isEmpty else { throw CalendarParseError.nothingFound }
        return deduplicate(candidates)
    }

    // MARK: - Text handling

    private static func readText(at url: URL) -> String? {
        if let text = try? String(contentsOf: url, encoding: .utf8) { return text }
        for encoding: String.Encoding in [.isoLatin1, .windowsCP1252, .utf16] {
            if let text = try? String(contentsOf: url, encoding: encoding) { return text }
        }
        return nil
    }

    /// iCalendar wraps long lines and continues them with a leading space or tab.
    private static func unfold(_ raw: String) -> [String] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
                            .replacingOccurrences(of: "\r", with: "\n")
        var result: [String] = []
        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            if (line.hasPrefix(" ") || line.hasPrefix("\t")), !result.isEmpty {
                result[result.count - 1] += line.dropFirst()
            } else {
                result.append(String(line))
            }
        }
        return result
    }

    /// "DTSTART;VALUE=DATE:20250905" → ("DTSTART", ["VALUE": "DATE"], "20250905")
    private static func split(_ line: String) -> (String, [String: String], String) {
        guard let colon = line.firstIndex(of: ":") else { return ("", [:], "") }
        let head = String(line[line.startIndex..<colon])
        let value = String(line[line.index(after: colon)...])

        let pieces = head.split(separator: ";")
        let name = pieces.first.map { $0.uppercased() } ?? ""
        var params: [String: String] = [:]
        for piece in pieces.dropFirst() {
            let kv = piece.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { params[kv[0].uppercased()] = String(kv[1]) }
        }
        return (name, params, value)
    }

    private static func unescape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\n", with: " ")
             .replacingOccurrences(of: "\\N", with: " ")
             .replacingOccurrences(of: "\\,", with: ",")
             .replacingOccurrences(of: "\\;", with: ";")
             .replacingOccurrences(of: "\\\\", with: "\\")
             .trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Dates

    private static func parseDate(_ value: String, params: [String: String]) -> (Date, Bool)? {
        let text = value.trimmingCharacters(in: .whitespaces)
        let isAllDay = params["VALUE"]?.uppercased() == "DATE" || text.count == 8

        var calendar = Calendar(identifier: .gregorian)
        // An all-day entry names a calendar day, not an instant, so it is read in
        // the local zone. A timestamped entry is read in the zone it declares.
        if let tzid = params["TZID"], let zone = TimeZone(identifier: tzid), !isAllDay {
            calendar.timeZone = zone
        } else if text.hasSuffix("Z"), !isAllDay {
            calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        } else {
            calendar.timeZone = .current
        }

        let digits = text.filter { $0.isNumber }
        guard digits.count >= 8 else { return nil }

        let year = Int(digits.prefix(4)) ?? 0
        let month = Int(digits.dropFirst(4).prefix(2)) ?? 0
        let day = Int(digits.dropFirst(6).prefix(2)) ?? 0
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }

        var components = DateComponents()
        components.year = year; components.month = month; components.day = day
        if !isAllDay, digits.count >= 14 {
            components.hour = Int(digits.dropFirst(8).prefix(2))
            components.minute = Int(digits.dropFirst(10).prefix(2))
        }

        guard let date = calendar.date(from: components) else { return nil }
        return (date, isAllDay)
    }

    /// Turns a start/end pair into the list of days it covers. For all-day events
    /// DTEND is exclusive, which is the classic off-by-one in .ics handling.
    private static func expand(start: (date: Date, allDay: Bool),
                               end: (date: Date, allDay: Bool)?) -> [Date] {
        let calendar = Calendar.current
        let first = calendar.startOfDay(for: start.date)

        guard let end else { return [first] }

        var last = calendar.startOfDay(for: end.date)
        if end.allDay || start.allDay {
            last = calendar.date(byAdding: .day, value: -1, to: last) ?? last
        }
        if last < first { return [first] }

        var days: [Date] = []
        var cursor = first
        // A guard against a malformed file claiming a decade-long event.
        while cursor <= last && days.count < 400 {
            days.append(cursor)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return days
    }

    /// Collapses duplicate days, keeping the strongest signal for each.
    static func deduplicate(_ candidates: [CalendarCandidate]) -> [CalendarCandidate] {
        var byDay: [Date: CalendarCandidate] = [:]
        for candidate in candidates {
            let day = Calendar.current.startOfDay(for: candidate.date)
            if let existing = byDay[day] {
                if candidate.include && !existing.include {
                    byDay[day] = candidate
                } else if candidate.include == existing.include,
                          !existing.title.contains(candidate.title) {
                    var merged = existing
                    merged.title += " • " + candidate.title
                    byDay[day] = merged
                }
            } else {
                var normalized = candidate
                normalized.date = day
                byDay[day] = normalized
            }
        }
        return byDay.values.sorted { $0.date < $1.date }
    }
}
