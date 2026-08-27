import Foundation

/// Reconciles overdue actions and exits. launchd starts this briefly every five
/// minutes; it is not a resident helper or background application.
enum CatchUpRunner {
    static func run(now: Date = Date()) {
        guard let data = try? Data(contentsOf: Paths.rulesFile),
              let rules = try? JSONDecoder().decode([Rule].self, from: data) else { return }

        let calendars: [SkipCalendar]
        if let data = try? Data(contentsOf: Paths.calendarsFile) {
            calendars = (try? JSONDecoder().decode([SkipCalendar].self, from: data)) ?? []
        } else {
            calendars = []
        }

        let components = Calendar.current.dateComponents([.weekday, .hour, .minute], from: now)
        guard let rawWeekday = components.weekday,
              let weekday = Weekday(rawValue: rawWeekday) else { return }
        let nowMinutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)

        for rule in rules where rule.enabled && rule.weekdays.contains(weekday) && !rule.appPath.isEmpty {
            let selected = rule.skipCalendarIDs.map { ids in calendars.filter { ids.contains($0.id) } } ?? calendars
            let skipFiles = selected.map { ($0.name, Paths.skipFile(for: $0)) }

            for action in RuleAction.allCases {
                let enabled = action == .open ? rule.opensEnabled : rule.closesEnabled
                let time = action == .open ? rule.openTime : rule.closeTime
                guard enabled, nowMinutes >= time.hour * 60 + time.minute else { continue }
                _ = LaunchdManager.run("/bin/bash",
                                       LaunchdManager.wrapperArguments(for: rule,
                                                                       action: action,
                                                                       skipCalendars: skipFiles))
            }
        }
    }
}
