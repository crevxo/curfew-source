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
        var status = ""
        var recurrenceRule: String?
        var excludedDays: Set<Date> = []

        for line in lines {
            let upper = line.uppercased()

            if upper.hasPrefix("BEGIN:VEVENT") {
                inEvent = true; summary = ""; start = nil; end = nil
                status = ""; recurrenceRule = nil; excludedDays = []
                continue
            }
            if upper.hasPrefix("END:VEVENT") {
                if inEvent, let start, status != "CANCELLED" {
                    let duration = max(1, expand(start: start, end: end).count)
                    let starts = recurrenceStarts(first: start,
                                                  rule: recurrenceRule,
                                                  excluding: excludedDays)
                    let title = summary.isEmpty ? "Untitled event" : summary
                    let closure = SkipDayHeuristics.looksLikeClosure(title)
                    for occurrence in starts {
                        for offset in 0..<duration {
                            guard let day = Calendar.current.date(byAdding: .day,
                                                                 value: offset,
                                                                 to: occurrence) else { continue }
                            candidates.append(CalendarCandidate(
                                date: day,
                                title: title,
                                include: closure,
                                uncertainty: closure ? nil : "Not obviously a day off — tick it if you want it skipped."
                            ))
                        }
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
            case "STATUS":
                status = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            case "RRULE":
                recurrenceRule = value
            case "EXDATE":
                for item in value.split(separator: ",") {
                    if let parsed = parseDate(String(item), params: params) {
                        excludedDays.insert(Calendar.current.startOfDay(for: parsed.0))
                    }
                }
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
        let fields: Set<Calendar.Component> = isAllDay
            ? [.year, .month, .day]
            : [.year, .month, .day, .hour, .minute]
        let check = calendar.dateComponents(fields, from: date)
        guard check.year == year, check.month == month, check.day == day,
              isAllDay || (check.hour == components.hour && check.minute == components.minute) else {
            return nil
        }
        return (date, isAllDay)
    }

    // MARK: - Recurrence

    /// Expands the common RFC 5545 recurrence shapes without bringing a calendar
    /// framework into the launch app. Unbounded rules are capped at five years and
    /// 1,000 occurrences so a malformed feed cannot consume unbounded memory.
    private static func recurrenceStarts(first: (date: Date, allDay: Bool),
                                         rule: String?,
                                         excluding excludedDays: Set<Date>) -> [Date] {
        let calendar = Calendar.current
        let firstDay = calendar.startOfDay(for: first.date)
        guard let rule, !rule.isEmpty else {
            return excludedDays.contains(firstDay) ? [] : [firstDay]
        }

        var fields: [String: String] = [:]
        for item in rule.split(separator: ";") {
            let pair = item.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { fields[pair[0].uppercased()] = String(pair[1]).uppercased() }
        }
        guard let frequency = fields["FREQ"] else {
            return excludedDays.contains(firstDay) ? [] : [firstDay]
        }

        let interval = max(1, Int(fields["INTERVAL"] ?? "1") ?? 1)
        let count = fields["COUNT"].flatMap(Int.init)
        let until = fields["UNTIL"].flatMap { parseDate($0, params: [:])?.0 }
        let hardEnd = calendar.date(byAdding: .year, value: 5, to: firstDay) ?? firstDay
        let end = min(until.map { calendar.startOfDay(for: $0) } ?? hardEnd, hardEnd)
        let byMonths = integerList(fields["BYMONTH"])
        let byMonthDays = integerList(fields["BYMONTHDAY"])
        let byDays = weekdayList(fields["BYDAY"])
        let firstParts = calendar.dateComponents([.year, .month, .day, .weekday], from: firstDay)

        var cursor = firstDay
        var generated = 0
        var result: [Date] = []
        while cursor <= end, generated < 1_000 {
            let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: cursor)
            let dayDistance = calendar.dateComponents([.day], from: firstDay, to: cursor).day ?? 0
            let monthDistance = calendar.dateComponents([.month], from: firstDay, to: cursor).month ?? 0
            let yearDistance = (parts.year ?? 0) - (firstParts.year ?? 0)

            var matchesCycle = false
            switch frequency {
            case "DAILY":
                matchesCycle = dayDistance % interval == 0
            case "WEEKLY":
                matchesCycle = (dayDistance / 7) % interval == 0
                    && (byDays.isEmpty ? parts.weekday == firstParts.weekday
                                       : matchesWeekday(parts, rules: byDays, calendar: calendar, date: cursor))
            case "MONTHLY":
                matchesCycle = monthDistance >= 0 && monthDistance % interval == 0
                    && (byMonthDays.isEmpty && byDays.isEmpty
                        ? parts.day == firstParts.day
                        : monthDayMatches(parts.day, rules: byMonthDays, calendar: calendar, date: cursor)
                          && (byDays.isEmpty || matchesWeekday(parts, rules: byDays, calendar: calendar, date: cursor)))
            case "YEARLY":
                let monthOK = byMonths.isEmpty ? parts.month == firstParts.month : byMonths.contains(parts.month ?? 0)
                let dayOK = byMonthDays.isEmpty && byDays.isEmpty
                    ? parts.day == firstParts.day
                    : monthDayMatches(parts.day, rules: byMonthDays, calendar: calendar, date: cursor)
                      && (byDays.isEmpty || matchesWeekday(parts, rules: byDays, calendar: calendar, date: cursor))
                matchesCycle = yearDistance >= 0 && yearDistance % interval == 0 && monthOK && dayOK
            default:
                return excludedDays.contains(firstDay) ? [] : [firstDay]
            }

            if matchesCycle,
               (byMonths.isEmpty || byMonths.contains(parts.month ?? 0)),
               (frequency == "MONTHLY" || frequency == "YEARLY" || byMonthDays.isEmpty
                    || monthDayMatches(parts.day, rules: byMonthDays, calendar: calendar, date: cursor)),
               (frequency == "WEEKLY" || frequency == "MONTHLY" || frequency == "YEARLY" || byDays.isEmpty
                    || matchesWeekday(parts, rules: byDays, calendar: calendar, date: cursor)) {
                generated += 1
                if count.map({ generated > $0 }) == true { break }
                if !excludedDays.contains(cursor) { result.append(cursor) }
            }

            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = calendar.startOfDay(for: next)
        }
        return result
    }

    private static func integerList(_ raw: String?) -> Set<Int> {
        Set((raw ?? "").split(separator: ",").compactMap { Int($0) })
    }

    private static func monthDayMatches(_ day: Int?,
                                        rules: Set<Int>,
                                        calendar: Calendar,
                                        date: Date) -> Bool {
        guard !rules.isEmpty, let day,
              let range = calendar.range(of: .day, in: .month, for: date) else { return rules.isEmpty }
        return rules.contains(day) || rules.contains(day - range.count - 1)
    }

    private static func weekdayList(_ raw: String?) -> [(ordinal: Int?, weekday: Int)] {
        let names = ["SU": 1, "MO": 2, "TU": 3, "WE": 4, "TH": 5, "FR": 6, "SA": 7]
        return (raw ?? "").split(separator: ",").compactMap { token in
            let text = String(token)
            guard text.count >= 2, let weekday = names[String(text.suffix(2))] else { return nil }
            let prefix = text.dropLast(2)
            return (prefix.isEmpty ? nil : Int(prefix), weekday)
        }
    }

    private static func matchesWeekday(_ parts: DateComponents,
                                       rules: [(ordinal: Int?, weekday: Int)],
                                       calendar: Calendar,
                                       date: Date) -> Bool {
        guard let weekday = parts.weekday, let day = parts.day,
              let days = calendar.range(of: .day, in: .month, for: date)?.count else { return false }
        return rules.contains { rule in
            guard rule.weekday == weekday else { return false }
            guard let ordinal = rule.ordinal else { return true }
            let actual = ordinal > 0 ? (day - 1) / 7 + 1 : -((days - day) / 7 + 1)
            return actual == ordinal
        }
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
