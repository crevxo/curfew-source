import Foundation
import AppKit

/// Reconciles overdue actions, closes apps reopened after their close time, and
/// exits. launchd starts this briefly every minute; it is not a resident helper
/// or background application.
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

        let activity = (try? String(contentsOf: Paths.activityLog, encoding: .utf8)) ?? ""

        for rule in rules where rule.enabled && !rule.appPath.isEmpty {
            let selected = rule.skipCalendarIDs.map { ids in calendars.filter { ids.contains($0.id) } } ?? calendars
            let skipFiles = selected.map { ($0.name, Paths.skipFile(for: $0)) }

            // A close that never ran must not be lost because the day rolled over:
            // the app it was meant to stop is still up, and may keep a service
            // running with nothing on screen to show it.
            recoverMissedClose(for: rule, now: now, activity: activity)

            // An evening curfew still holds after midnight, until early morning.
            if carriesOvernight(rule, now: now, calendars: selected) {
                keepClosedIfRunning(rule)
            }

            guard rule.weekdays.contains(weekday) else { continue }

            // Reconcile only the latest action that should have happened. If the
            // Mac wakes after both an open and a close slot, opening and then
            // immediately closing can race the app's launch and leave it open.
            guard let action = latestDueAction(for: rule, nowMinutes: nowMinutes) else { continue }
            _ = LaunchdManager.run("/bin/bash",
                                   LaunchdManager.wrapperArguments(for: rule,
                                                                   action: action,
                                                                   skipCalendars: skipFiles))

            let skipToday = selected.contains { $0.contains(now) }
            if action == .close, !skipToday, withinKeepClosed(rule, nowMinutes: nowMinutes) {
                keepClosedIfRunning(rule)
            }
        }
    }

    /// Whether a morning close with no later open is still inside its hold.
    static func withinKeepClosed(_ rule: Rule, nowMinutes: Int) -> Bool {
        guard rule.needsKeepClosedEnd else { return true }
        let end = rule.keepClosedEnd
        return nowMinutes < end.hour * 60 + end.minute
    }

    /// An evening close (noon or later) keeps holding after midnight until this
    /// minute of the next morning.
    static let overnightEndMinutes = 6 * 60

    /// Whether it is early morning after a scheduled evening close that was the
    /// last action of its day. Today's own actions take over from 6:00 AM, and
    /// earlier if one of them is already due.
    static func carriesOvernight(_ rule: Rule,
                                 now: Date,
                                 calendars: [SkipCalendar],
                                 calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute, .weekday], from: now)
        let nowMinutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        guard nowMinutes < overnightEndMinutes,
              rule.closesEnabled,
              rule.closeTime.hour >= 12,
              latestDueAction(for: rule, nowMinutes: 24 * 60) == .close,
              let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
              let raw = calendar.dateComponents([.weekday], from: yesterday).weekday,
              let yesterdayWeekday = Weekday(rawValue: raw),
              rule.weekdays.contains(yesterdayWeekday),
              !calendars.contains(where: { $0.contains(yesterday) }) else { return false }
        if let weekday = parts.weekday.flatMap(Weekday.init(rawValue:)),
           rule.weekdays.contains(weekday),
           latestDueAction(for: rule, nowMinutes: nowMinutes) != nil { return false }
        return true
    }

    private static func keepClosedIfRunning(_ rule: Rule, now: Date = Date()) {
        guard shouldKeepClosed(rule, skipToday: false, isRunning: isRunning) else { return }
        let failures = Paths.runStateDirectory.appendingPathComponent(
            "\(dayFormatter.string(from: now))-\(LaunchdManager.label(for: rule, action: .close)).keep-failures")
        let count = (try? String(contentsOf: failures, encoding: .utf8))
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        // A close that keeps failing is not retried, and logged, all day long.
        guard count < maxKeepClosedFailures else { return }
        if !keepClosed(rule) {
            try? String(count + 1).write(to: failures, atomically: true, encoding: .utf8)
        }
    }

    static let maxKeepClosedFailures = 3

    /// Whether a rule whose close is the latest action due today needs closing
    /// again: it asks for it, it is running, and today is not one of its days off.
    static func shouldKeepClosed(_ rule: Rule,
                                 skipToday: Bool,
                                 isRunning: (String) -> Bool) -> Bool {
        rule.keepClosed && rule.closesEnabled && !rule.bundleID.isEmpty
            && !skipToday && isRunning(rule.bundleID)
    }

    /// Asked through Launch Services by bundle ID, which still finds an app that
    /// has moved itself out of the folder it was picked from.
    static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Runs the close again outside the once-a-day bookkeeping, with no lateness
    /// limit, and labelled so the log shows why it ran.
    @discardableResult
    private static func keepClosed(_ rule: Rule) -> Bool {
        var arguments = LaunchdManager.wrapperArguments(for: rule,
                                                        action: .close,
                                                        skipCalendars: [],
                                                        manual: true)
        if let index = arguments.firstIndex(of: "--window"), index + 1 < arguments.count {
            arguments[index + 1] = "0"
        }
        if let index = arguments.firstIndex(of: "--rule"), index + 1 < arguments.count {
            arguments[index + 1] = "\(rule.displayName) (reopened)"
        }
        return LaunchdManager.run("/bin/bash", arguments).succeeded
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// A failing recovery is retried for about a quarter of an hour (one attempt a
    /// minute), not all day.
    static let maxRecoveryAttempts = 15

    /// Runs the most recent earlier close that was never completed, so a close
    /// missed while the Mac slept or was shut is made good at the next opportunity
    /// rather than waiting for the following afternoon.
    ///
    /// What keeps this from closing something the user wants open:
    /// - today's open must not have run, be running, or be about to run;
    /// - no open may have completed since the missed close (rules that open in
    ///   the evening and close the next morning);
    /// - the rule must have done something in the last 14 days, so one made this
    ///   morning does not "recover" a close it was never scheduled for;
    /// - each missed close is retried a bounded number of times.
    ///
    /// Today's skip calendars are deliberately not applied: they say whether the
    /// app should be *opened* today, not whether a service left running from an
    /// earlier day may stay up.
    static func recoverMissedClose(for rule: Rule,
                                   now: Date,
                                   activity: String,
                                   runStateDirectory: URL = Paths.runStateDirectory,
                                   calendar: Calendar = .current,
                                   run: ([String]) -> ShellResult = { LaunchdManager.run("/bin/bash", $0) }) {
        guard rule.closesEnabled else { return }
        let fm = FileManager.default
        let today = dayFormatter.string(from: now)
        func state(_ day: String, _ action: RuleAction, _ suffix: String) -> URL {
            runStateDirectory.appendingPathComponent(
                "\(day)-\(LaunchdManager.label(for: rule, action: action)).\(suffix)")
        }

        if rule.opensEnabled {
            // Done, mid-run (the wrapper holds this lock until it finishes), or
            // within the minute launchd is about to start it.
            if fm.fileExists(atPath: state(today, .open, "done").path) { return }
            if fm.fileExists(atPath: state(today, .open, "done.lock").path) { return }
            let parts = calendar.dateComponents([.hour, .minute], from: now)
            let nowMinutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            let openMinutes = rule.openTime.hour * 60 + rule.openTime.minute
            let weekdayRaw = calendar.component(.weekday, from: now)
            if let weekday = Weekday(rawValue: weekdayRaw), rule.weekdays.contains(weekday),
               nowMinutes >= openMinutes, nowMinutes - openMinutes < 2 { return }
        }

        for offset in 1...3 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: now),
                  let raw = calendar.dateComponents([.weekday], from: day).weekday,
                  let weekday = Weekday(rawValue: raw),
                  rule.weekdays.contains(weekday) else { continue }

            let dayString = dayFormatter.string(from: day)
            if fm.fileExists(atPath: state(dayString, .close, "done").path) { return }

            // An open later that same day came after the close, so the app is
            // running on purpose, not left over.
            let opensAfterClose = rule.opensEnabled
                && rule.openTime.hour * 60 + rule.openTime.minute
                    > rule.closeTime.hour * 60 + rule.closeTime.minute
            if opensAfterClose, fm.fileExists(atPath: state(dayString, .open, "done").path) { return }

            let attemptsFile = state(dayString, .close, "recovery-attempts")
            let attempts = (try? String(contentsOf: attemptsFile, encoding: .utf8))
                .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
            if attempts >= maxRecoveryAttempts { return }

            guard let cutoff = calendar.date(byAdding: .day, value: -14, to: now) else { return }
            let since = dayFormatter.string(from: cutoff)
            let isLive = activity.split(separator: "\n").contains { line in
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                return fields.count >= 2 && String(fields[1]) == rule.displayName
                    && String(fields[0].prefix(10)) >= since
            }
            guard isLive else { return }

            // Manual, so the wrapper does not claim today's close for a close that
            // belongs to an earlier day. The marker is written here instead.
            var arguments = LaunchdManager.wrapperArguments(for: rule,
                                                            action: .close,
                                                            skipCalendars: [],
                                                            manual: true)
            if let index = arguments.firstIndex(of: "--window"), index + 1 < arguments.count {
                arguments[index + 1] = "0"
            }
            if run(arguments).succeeded {
                fm.createFile(atPath: state(dayString, .close, "done").path, contents: Data())
            } else {
                try? String(attempts + 1).write(to: attemptsFile, atomically: true, encoding: .utf8)
            }
            return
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
