import Foundation

/// A scheduled time window taken from one of the user's Focus modes.
struct FocusSchedule: Identifiable, Hashable {
    let id = UUID()
    let focusName: String
    let start: TimeOfDay
    let end: TimeOfDay
    let weekdays: Set<Weekday>
    /// False when the schedule exists but is switched off in Focus settings.
    let isEnabled: Bool

    var summary: String {
        let days: String
        if weekdays == Weekday.workWeek { days = "Weekdays" }
        else if weekdays.count == 7 { days = "Every day" }
        else {
            days = Weekday.allCases.filter { weekdays.contains($0) }
                .map { String($0.fullLabel.prefix(3)) }
                .joined(separator: " ")
        }
        return "\(start.display) – \(end.display), \(days)"
    }
}

/// Reads Focus schedules from the file macOS keeps them in. The file sits in a
/// protected folder, so this only works once Curfew has Full Disk Access.
///
/// The format is Apple's own and undocumented. The key names and value meanings
/// below were confirmed against the system's DoNotDisturb framework (macOS 27):
/// its own converters (DNDWeekdaysFromDay, DNDEnabledSettingToString) and the key
/// strings its server writes. Anything that does not look like a schedule is
/// skipped rather than guessed at.
enum FocusSchedules {

    enum Failure: Error {
        case noAccess
        case unreadable
    }

    static let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/DoNotDisturb/DB/ModeConfigurations.json")

    static let fullDiskAccessSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
    static let focusSettings = URL(string: "x-apple.systempreferences:com.apple.Focus-Settings.extension")!

    static func load() -> Result<[FocusSchedule], Failure> {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            return .failure(.noAccess)
        } catch {
            // Without Full Disk Access macOS refuses with a variety of errors, so
            // anything other than "not found" is treated as no access.
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoSuchFileError {
                return .success([])
            }
            return .failure(.noAccess)
        }
        return parse(data)
    }

    static func parse(_ data: Data) -> Result<[FocusSchedule], Failure> {
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            return .failure(.unreadable)
        }
        var found: [FocusSchedule] = []
        collect(json, focusName: nil, into: &found)
        // Schedules that are switched on come first.
        return .success(found.sorted {
            if $0.isEnabled != $1.isEnabled { return $0.isEnabled }
            return $0.focusName.localizedCaseInsensitiveCompare($1.focusName) == .orderedAscending
        })
    }

    /// Walks the whole document. A Focus is any object with a `mode` holding a
    /// `name`; a schedule is any object below it with start and end hours.
    private static func collect(_ node: Any, focusName: String?, into found: inout [FocusSchedule]) {
        if let array = node as? [Any] {
            for item in array { collect(item, focusName: focusName, into: &found) }
            return
        }
        guard let dict = node as? [String: Any] else { return }

        var name = focusName
        if let mode = dict["mode"] as? [String: Any], let modeName = mode["name"] as? String, !modeName.isEmpty {
            name = modeName
        }

        if let schedule = schedule(from: dict, focusName: name) {
            found.append(schedule)
            return
        }
        for value in dict.values { collect(value, focusName: name, into: &found) }
    }

    private static func schedule(from dict: [String: Any], focusName: String?) -> FocusSchedule? {
        guard let focusName,
              let startHour = int(dict["timePeriodStartTimeHour"]),
              let endHour = int(dict["timePeriodEndTimeHour"]) else { return nil }
        let startMinute = int(dict["timePeriodStartTimeMinute"]) ?? 0
        let endMinute = int(dict["timePeriodEndTimeMinute"]) ?? 0

        // Apple's weekday bitmask runs Monday (bit 0) to Saturday (bit 5), with
        // Sunday last at bit 6. Monday to Friday is 31; every day is 127.
        var days: Set<Weekday> = []
        if let mask = int(dict["timePeriodWeekdays"]) {
            for day in Weekday.allCases where mask & (1 << bit(for: day)) != 0 {
                days.insert(day)
            }
        }
        if days.isEmpty { days = Set(Weekday.allCases) }

        // 2 is enabled, 1 is disabled, and 0 means the default, which for a
        // schedule is disabled.
        let enabled = int(dict["enabledSetting"]) == 2

        return FocusSchedule(focusName: focusName,
                             start: TimeOfDay(hour: startHour, minute: startMinute),
                             end: TimeOfDay(hour: endHour, minute: endMinute),
                             weekdays: days,
                             isEnabled: enabled)
    }

    private static func bit(for day: Weekday) -> Int {
        day == .sunday ? 6 : day.rawValue - 2
    }

    private static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }
}
