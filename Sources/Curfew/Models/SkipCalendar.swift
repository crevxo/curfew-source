import Foundation

/// A named set of days on which nothing should run — a school calendar, a work
/// holiday calendar, a list of trips.
///
/// Keeping them separate rather than merging everything into one list is what lets
/// one app pause for school while another pauses for work.
struct SkipCalendar: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var dates: Set<Date> = []
    /// The file this came from, kept only so the user can recognise it later.
    var importedFrom: String?

    var sortedDates: [Date] { dates.sorted() }

    private static let spanFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    var coverage: String {
        guard let first = dates.min(), let last = dates.max() else { return "No dates yet" }
        return "\(Self.spanFormatter.string(from: first)) – \(Self.spanFormatter.string(from: last))"
    }

    func contains(_ date: Date) -> Bool {
        dates.contains(Calendar.current.startOfDay(for: date))
    }

    /// Filesystem-safe name for the plain-text copy the scheduled jobs read.
    var dateFileName: String { id.uuidString.lowercased() + ".txt" }
}
