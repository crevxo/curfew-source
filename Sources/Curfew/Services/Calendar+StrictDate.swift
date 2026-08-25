import Foundation

extension Calendar {
    /// Builds a date from year/month/day, rejecting anything that would silently
    /// roll over — February 31 becoming March 3, for instance. Both PDF parsers
    /// need this: the dates they extract come from scanned or loosely formatted
    /// text, not a validated format like .ics.
    func strictDate(year: Int, month: Int, day: Int) -> Date? {
        var components = DateComponents()
        components.year = year; components.month = month; components.day = day
        guard let date = self.date(from: components) else { return nil }
        let check = self.dateComponents([.year, .month, .day], from: date)
        guard check.month == month, check.day == day else { return nil }
        return startOfDay(for: date)
    }
}
