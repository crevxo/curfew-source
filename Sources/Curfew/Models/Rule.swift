import Foundation

/// A time of day with minute resolution.
struct TimeOfDay: Codable, Hashable {
    var hour: Int
    var minute: Int

    static let defaultOpen = TimeOfDay(hour: 8, minute: 0)
    static let defaultClose = TimeOfDay(hour: 15, minute: 0)

    /// Built once: DateFormatter is expensive, and this is read for every row on
    /// every redraw of the sidebar.
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    var display: String { Self.timeFormatter.string(from: asDate()) }

    /// Today's date at this time, used to drive SwiftUI's DatePicker.
    func asDate() -> Date {
        var c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        c.hour = hour
        c.minute = minute
        return Calendar.current.date(from: c) ?? Date()
    }

    static func from(_ date: Date) -> TimeOfDay {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return TimeOfDay(hour: c.hour ?? 0, minute: c.minute ?? 0)
    }

    /// "08:05" — the form the wrapper script expects.
    var clockString: String { String(format: "%02d:%02d", hour, minute) }
}

/// What a rule does while a Focus is on. The opposite happens when it ends.
enum FocusAction: String, Codable, CaseIterable, Identifiable {
    case openDuringFocus
    case closeDuringFocus

    var id: String { rawValue }

    var label: String {
        switch self {
        case .closeDuringFocus: return "Close it"
        case .openDuringFocus: return "Open it"
        }
    }

    /// The action to run when the Focus turns on (true) or off (false).
    func action(focusOn: Bool) -> RuleAction {
        switch self {
        case .closeDuringFocus: return focusOn ? .close : .open
        case .openDuringFocus: return focusOn ? .open : .close
        }
    }
}

enum CloseMode: String, Codable, CaseIterable, Identifiable {
    case graceful
    case force

    var id: String { rawValue }

    var label: String {
        switch self {
        case .graceful: return "Quit normally"
        case .force: return "Force quit"
        }
    }

    var explanation: String {
        switch self {
        case .graceful: return "Asks the app to quit, the same as pressing Command-Q. Unsaved work may prompt."
        case .force: return "Kills the app immediately. Nothing is saved. Use this if the app refuses to quit."
        }
    }
}

/// Weekday numbering follows Foundation's Calendar: 1 = Sunday … 7 = Saturday.
enum Weekday: Int, CaseIterable, Identifiable, Codable {
    case sunday = 1, monday, tuesday, wednesday, thursday, friday, saturday

    var id: Int { rawValue }

    /// launchd uses 0 = Sunday … 6 = Saturday.
    var launchdValue: Int { rawValue - 1 }

    var shortLabel: String {
        switch self {
        case .sunday: return "S"
        case .monday: return "M"
        case .tuesday: return "T"
        case .wednesday: return "W"
        case .thursday: return "T"
        case .friday: return "F"
        case .saturday: return "S"
        }
    }

    var fullLabel: String {
        switch self {
        case .sunday: return "Sunday"
        case .monday: return "Monday"
        case .tuesday: return "Tuesday"
        case .wednesday: return "Wednesday"
        case .thursday: return "Thursday"
        case .friday: return "Friday"
        case .saturday: return "Saturday"
        }
    }

    static let workWeek: Set<Weekday> = [.monday, .tuesday, .wednesday, .thursday, .friday]
}

struct Rule: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String = ""
    var appPath: String = ""
    var appName: String = ""
    var bundleID: String = ""

    var opensEnabled: Bool = true
    var openTime: TimeOfDay = .defaultOpen

    var closesEnabled: Bool = true
    var closeTime: TimeOfDay = .defaultClose
    var closeMode: CloseMode = .graceful

    var weekdays: Set<Weekday> = Weekday.workWeek

    /// If the Mac was asleep or off at the scheduled minute, wake recovery runs it
    /// late. When true the action is skipped if it has drifted more than
    /// `latenessWindowMinutes` past its slot.
    var skipIfLate: Bool = true
    var latenessWindowMinutes: Int = 120

    /// Which skip calendars pause this app. `nil` means every calendar, which is
    /// both a sensible default and what an entry made before calendars existed
    /// should keep doing. An empty set means the app never pauses.
    var skipCalendarIDs: Set<UUID>?

    /// Take the app's pinned icon out of the Dock when it is closed. There is no
    /// matching option for opening, because macOS shows a running app in the Dock
    /// by itself.
    var removeFromDockOnClose: Bool = false

    /// Shut down the app's background half as well, for the apps that have one.
    /// Defaults on, and does nothing at all for an app with no such service: a
    /// close that leaves the app still working is the wrong answer often enough
    /// that it should not have to be found and switched on first.
    var stopBackgroundServiceOnClose: Bool = true

    /// Turn that background half on when the app is opened, for the apps whose
    /// service can be started (Mullvad's VPN). Defaults on: opening a VPN app on a
    /// schedule is done to be connected.
    var startBackgroundServiceOnOpen: Bool = true

    /// After the close time, close the app again whenever it is found running,
    /// until its next open. Checked each minute by wake recovery.
    var keepClosed: Bool = true

    /// When keep-closed stops after a morning close with no open later that day.
    /// `nil` means eight hours after the close.
    var keepClosedUntil: TimeOfDay? = nil

    /// A close before noon with no open after it would otherwise hold until
    /// midnight, so it gets its own end time. An evening close holds until 6:00
    /// AM, and an open later the same day ends the hold by itself.
    var needsKeepClosedEnd: Bool {
        let open = openTime.hour * 60 + openTime.minute
        let close = closeTime.hour * 60 + closeTime.minute
        return closeTime.hour < 12 && !(opensEnabled && open > close)
    }

    var keepClosedEnd: TimeOfDay {
        keepClosedUntil ?? TimeOfDay(hour: min(closeTime.hour + 8, 23), minute: closeTime.minute)
    }

    /// The background service this rule's app runs, if Curfew knows of one.
    var backgroundService: BackgroundService? {
        BackgroundService.forBundleID(bundleID)
    }

    var enabled: Bool = true

    /// Act whenever a Focus with Curfew's Focus Filter turns on or off, on top of
    /// (or instead of) the fixed times.
    var followsFocus: Bool = false
    var focusAction: FocusAction = .closeDuringFocus

    // MARK: - Codable

    /// Decoded field by field rather than by the compiler's synthesised version,
    /// which treats every key as required and would reject a file written before a
    /// new setting existed. Anything missing falls back to its default.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decode(T.self, forKey: key)) ?? fallback
        }

        id = value(.id, UUID())
        name = value(.name, "")
        appPath = value(.appPath, "")
        appName = value(.appName, "")
        bundleID = value(.bundleID, "")
        opensEnabled = value(.opensEnabled, true)
        openTime = value(.openTime, TimeOfDay.defaultOpen)
        closesEnabled = value(.closesEnabled, true)
        closeTime = value(.closeTime, TimeOfDay.defaultClose)
        closeMode = value(.closeMode, CloseMode.graceful)
        weekdays = value(.weekdays, Weekday.workWeek)
        skipIfLate = value(.skipIfLate, true)
        latenessWindowMinutes = value(.latenessWindowMinutes, 120)
        skipCalendarIDs = try? container.decodeIfPresent(Set<UUID>.self, forKey: .skipCalendarIDs)
        removeFromDockOnClose = value(.removeFromDockOnClose, false)
        stopBackgroundServiceOnClose = value(.stopBackgroundServiceOnClose, true)
        startBackgroundServiceOnOpen = value(.startBackgroundServiceOnOpen, true)
        keepClosed = value(.keepClosed, true)
        keepClosedUntil = try? container.decodeIfPresent(TimeOfDay.self, forKey: .keepClosedUntil)
        enabled = value(.enabled, true)
        followsFocus = value(.followsFocus, false)
        focusAction = value(.focusAction, FocusAction.closeDuringFocus)
    }

    init() { }

    /// Stable, filesystem-safe identifier used in launchd labels and plist filenames.
    var slug: String {
        let base = name.isEmpty ? appName : name
        let allowed = CharacterSet.alphanumerics
        var out = ""
        for scalar in base.unicodeScalars {
            if allowed.contains(scalar) {
                out.unicodeScalars.append(scalar)
            } else if !out.hasSuffix("-") {
                out.append("-")
            }
        }
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: "-")).lowercased()
        if out.isEmpty { out = "rule" }
        return out + "-" + id.uuidString.prefix(8).lowercased()
    }

    var displayName: String {
        if !name.isEmpty { return name }
        if !appName.isEmpty { return appName }
        return "Untitled"
    }

    var weekdaySummary: String {
        if weekdays.isEmpty { return "No days" }
        if weekdays == Weekday.workWeek { return "Weekdays" }
        if weekdays.count == 7 { return "Every day" }
        return Weekday.allCases
            .filter { weekdays.contains($0) }
            .map { $0.shortLabel }
            .joined(separator: " ")
    }

    var timeSummary: String {
        if followsFocus && !opensEnabled && !closesEnabled { return "Follows Focus" }
        switch (opensEnabled, closesEnabled) {
        case (true, true):  return "\(openTime.display) – \(closeTime.display)"
        case (true, false): return "Opens \(openTime.display)"
        case (false, true): return "Closes \(closeTime.display)"
        case (false, false): return "No actions"
        }
    }

    /// True when this entry has everything it needs to be handed to launchd.
    var isSchedulable: Bool {
        enabled && !appPath.isEmpty && !weekdays.isEmpty && (opensEnabled || closesEnabled)
    }

    var validationProblem: String? {
        if appPath.isEmpty { return "Pick an app first." }
        // Following a Focus is a schedule in its own right, so fixed times are optional.
        if followsFocus && !opensEnabled && !closesEnabled { return nil }
        if !opensEnabled && !closesEnabled { return "Turn on an open time, a close time, or both." }
        if weekdays.isEmpty { return "Pick at least one day of the week." }
        return nil
    }
}
