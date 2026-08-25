import Foundation

/// One upcoming firing of one rule.
struct UpcomingAction: Identifiable, Hashable {
    var id = UUID()
    var rule: Rule
    var action: RuleAction
    var date: Date

    var verb: String { action == .open ? "Open" : "Close" }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEEE, MMM d"
        return f
    }()

    var relativeDescription: String {
        let calendar = Calendar.current
        let time = Self.timeFormatter.string(from: date)
        if calendar.isDateInToday(date) { return "Today at \(time)" }
        if calendar.isDateInTomorrow(date) { return "Tomorrow at \(time)" }
        return "\(Self.dayFormatter.string(from: date)) at \(time)"
    }
}

enum Scheduling {

    /// Works out what will actually happen next, skipping days the calendar says
    /// are closed. Looks 60 days ahead, enough to see past a summer break.
    static func upcoming(rules: [Rule],
                         skipDays: (Rule) -> Set<Date>,
                         from now: Date = Date(),
                         limit: Int = 8) -> [UpcomingAction] {
        let calendar = Calendar.current
        var results: [UpcomingAction] = []

        for rule in rules where rule.isSchedulable {
            let offDays = skipDays(rule)
            // isSchedulable already guarantees at least one slot and at least one
            // weekday, so nothing more needs checking before looping over them.
            var slots: [(RuleAction, TimeOfDay)] = []
            if rule.opensEnabled { slots.append((.open, rule.openTime)) }
            if rule.closesEnabled { slots.append((.close, rule.closeTime)) }

            for (action, time) in slots {
                var dayOffset = 0
                while dayOffset <= 60 {
                    guard let day = calendar.date(byAdding: .day, value: dayOffset,
                                                  to: calendar.startOfDay(for: now)) else { break }
                    dayOffset += 1

                    let weekdayValue = calendar.component(.weekday, from: day)
                    guard let weekday = Weekday(rawValue: weekdayValue),
                          rule.weekdays.contains(weekday) else { continue }
                    if offDays.contains(day) { continue }

                    var components = calendar.dateComponents([.year, .month, .day], from: day)
                    components.hour = time.hour
                    components.minute = time.minute
                    guard let fireDate = calendar.date(from: components), fireDate > now else { continue }

                    results.append(UpcomingAction(rule: rule, action: action, date: fireDate))
                    break
                }
            }
        }

        return Array(results.sorted { $0.date < $1.date }.prefix(limit))
    }

    /// Reads back the wrapper script's log so the user can see what really happened.
    static func recentActivity(limit: Int = 60) -> [String] {
        guard let text = try? String(contentsOf: Paths.activityLog, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init).suffix(limit).reversed()
    }
}
