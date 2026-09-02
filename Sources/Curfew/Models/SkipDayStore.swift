import Foundation
import SwiftUI

/// One candidate skip day, as it appears in the review list before it is saved.
struct CalendarCandidate: Identifiable, Hashable {
    var id = UUID()
    var date: Date
    var title: String
    var include: Bool
    /// Set when the parser had to guess — a missing year, a fuzzy date range.
    var uncertainty: String?

    var isUncertain: Bool { uncertainty != nil }
}

@MainActor
final class SkipDayStore: ObservableObject {
    @Published private(set) var calendars: [SkipCalendar] = []
    @Published var lastError: String?

    /// Set when the store could not read its file *and* could not move it aside.
    /// Saving is blocked while true so nothing is written over recoverable data.
    private var loadFailed = false

    /// Called when the set of calendars changes shape — one added, renamed or
    /// deleted. The scheduled jobs name the calendars they follow, so they have to
    /// be rewritten when that list changes. Editing the dates inside a calendar
    /// does not need this: the file it lives in stays put.
    var onCalendarsChanged: ((_ deleted: UUID?) -> Void)?

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        return f
    }()

    init() {
        Paths.ensureDirectories()
        load()
    }

    // MARK: - Derived facts

    /// Every day off across every calendar. Used for overviews, never for deciding
    /// whether a particular app should run.
    var totalCount: Int { union(of: calendars).count }

    func calendars(withIDs ids: Set<UUID>?) -> [SkipCalendar] {
        guard let ids else { return calendars }        // nil means "all of them"
        return calendars.filter { ids.contains($0.id) }
    }

    /// The calendars that mark this date as a day off.
    func calendarsMarking(_ date: Date) -> [SkipCalendar] {
        calendars.filter { $0.contains(date) }
    }

    /// Every day off that applies to one rule.
    func skipDates(for rule: Rule) -> Set<Date> {
        union(of: calendars(withIDs: rule.skipCalendarIDs))
    }

    private func union(of calendars: [SkipCalendar]) -> Set<Date> {
        calendars.reduce(into: Set<Date>()) { $0.formUnion($1.dates) }
    }

    /// The calendars a rule's scheduled jobs must check, named so the activity log
    /// can say which one caused a skip.
    func skipCalendars(for rule: Rule) -> [(name: String, url: URL)] {
        calendars(withIDs: rule.skipCalendarIDs).map { ($0.name, Paths.skipFile(for: $0)) }
    }

    /// Whether a given rule should stand down today.
    func isSkipDay(_ date: Date, for rule: Rule) -> Bool {
        calendars(withIDs: rule.skipCalendarIDs).contains { $0.contains(date) }
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: Paths.calendarsFile) else { return }
        do {
            calendars = try JSONDecoder().decode([SkipCalendar].self, from: data)
        } catch {
            // Nothing here may fall through to a code path that writes: doing so
            // would overwrite a file that is unreadable but still recoverable.
            let saved = Paths.setAside(Paths.calendarsFile)
            lastError = saved
                ? "Your skip calendars could not be read, so the list started empty. The old file was kept as calendars.json.bad."
                : "Your skip calendars could not be read, and the file could not be set aside. Nothing has been changed."
            loadFailed = !saved
            return
        }
        do {
            try writeDateFiles()
        } catch {
            lastError = "Your calendars loaded, but their schedule files could not be refreshed: \(error.localizedDescription)"
        }
    }

    private func save() {
        guard !loadFailed else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(calendars).write(to: Paths.calendarsFile, options: .atomic)
            try writeDateFiles()
        } catch {
            lastError = "Could not save your skip calendars: \(error.localizedDescription)"
        }
    }

    /// Mirrors each calendar to a plain text file, one ISO date per line. This is
    /// what the scheduled jobs actually read — they cannot parse JSON, and a flat
    /// list stays readable and hand-editable.
    private func writeDateFiles() throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: Paths.skipDirectory, withIntermediateDirectories: true)

        var expected = Set<String>()
        for calendar in calendars {
            expected.insert(calendar.dateFileName)
            let body = calendar.sortedDates.map { Self.dayFormatter.string(from: $0) }.joined(separator: "\n")
            let text = body.isEmpty ? "" : body + "\n"
            try text.write(to: Paths.skipFile(for: calendar), atomically: true, encoding: .utf8)
        }

        // Sweep up files belonging to calendars that no longer exist.
        let existing = (try? fileManager.contentsOfDirectory(at: Paths.skipDirectory,
                                                             includingPropertiesForKeys: nil)) ?? []
        for url in existing where url.pathExtension == "txt" && !expected.contains(url.lastPathComponent) {
            try fileManager.removeItem(at: url)
        }
    }

    // MARK: - Editing

    @discardableResult
    func addCalendar(named name: String, dates: [Date], importedFrom: String?) -> SkipCalendar {
        let calendar = SkipCalendar(name: name,
                                    dates: Set(dates.map { Calendar.current.startOfDay(for: $0) }),
                                    importedFrom: importedFrom)
        calendars.append(calendar)
        save()
        onCalendarsChanged?(nil)
        return calendar
    }

    func replaceDates(of id: UUID, with dates: [Date], importedFrom: String?) {
        edit(id) { calendar in
            calendar.dates = Set(dates.map { Calendar.current.startOfDay(for: $0) })
            if let importedFrom { calendar.importedFrom = importedFrom }
        }
    }

    func addDates(_ dates: [Date], to id: UUID) {
        edit(id) { calendar in
            for date in dates { calendar.dates.insert(Calendar.current.startOfDay(for: date)) }
        }
    }

    func remove(date: Date, from id: UUID) {
        edit(id) { $0.dates.remove(Calendar.current.startOfDay(for: date)) }
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              let index = calendars.firstIndex(where: { $0.id == id }),
              calendars[index].name != trimmed else { return }
        calendars[index].name = trimmed
        save()
        // Only signalled on a real change: every call rebuilds every launchd job.
        onCalendarsChanged?(nil)
    }

    func deleteCalendar(_ id: UUID) {
        calendars.removeAll { $0.id == id }
        save()
        onCalendarsChanged?(id)
    }

    /// Looks a calendar up by id, applies a change, and saves — the shared shape
    /// behind every edit above so each one only has to say what it changes.
    private func edit(_ id: UUID, _ change: (inout SkipCalendar) -> Void) {
        guard let index = calendars.firstIndex(where: { $0.id == id }) else { return }
        change(&calendars[index])
        save()
    }
}
