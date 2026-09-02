import Foundation

/// Reconciles overdue actions and exits. launchd starts this briefly every five
/// minutes; it is not a resident helper or background application.
enum CatchUpRunner {
    static func run(now: Date = Date()) {
        guard let data = try? Data(contentsOf: Paths.rulesFile),
              let rules = try? JSONDecoder().decode([Rule].self, from: data) else { return }

        let calendars: [SkipCalendar]
        if let data = try? Data(contentsOf: Paths.calendarsFile) {
            // A damaged calendar file must fail closed. Treating it as an empty
            // list would make recovery run apps on holidays that are still shown
            // in the UI and still honoured by the exact-time jobs.
            guard let decoded = try? JSONDecoder().decode([SkipCalendar].self, from: data) else { return }
            calendars = decoded
        } else {
            // No file is normal before the first calendar is created. It is not
            // normal when a saved rule still names calendars that should exist.
            guard !rules.contains(where: { $0.skipCalendarIDs?.isEmpty == false }) else { return }
            calendars = []
        }

        let components = Calendar.current.dateComponents([.weekday, .hour, .minute], from: now)
        guard let rawWeekday = components.weekday,
              let weekday = Weekday(rawValue: rawWeekday) else { return }
        let nowMinutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)

        for rule in rules where rule.enabled && rule.weekdays.contains(weekday) && !rule.appPath.isEmpty {
            let selected = rule.skipCalendarIDs.map { ids in calendars.filter { ids.contains($0.id) } } ?? calendars
            let skipFiles = selected.map { ($0.name, Paths.skipFile(for: $0)) }

            // Reconcile only the latest action that should have happened. If the
            // Mac wakes after both an open and a close slot, opening and then
            // immediately closing can race the app's launch and leave it open.
            guard let action = latestDueAction(for: rule, nowMinutes: nowMinutes) else { continue }
            _ = LaunchdManager.run("/bin/bash",
                                   LaunchdManager.wrapperArguments(for: rule,
                                                                   action: action,
                                                                   skipCalendars: skipFiles))
        }
    }

    static func latestDueAction(for rule: Rule, nowMinutes: Int) -> RuleAction? {
        RuleAction.allCases.compactMap { action -> (RuleAction, TimeOfDay)? in
            let enabled = action == .open ? rule.opensEnabled : rule.closesEnabled
            let time = action == .open ? rule.openTime : rule.closeTime
            guard enabled, nowMinutes >= time.hour * 60 + time.minute else { return nil }
            return (action, time)
        }.max(by: { lhs, rhs in
            let left = lhs.1.hour * 60 + lhs.1.minute
            let right = rhs.1.hour * 60 + rhs.1.minute
            if left == right { return lhs.0 == .open && rhs.0 == .close }
            return left < right
        })?.0
    }
}
