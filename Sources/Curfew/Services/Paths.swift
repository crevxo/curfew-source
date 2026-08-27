import Foundation

/// Every file the app owns on disk lives here.
enum Paths {
    static let supportDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Curfew", isDirectory: true)
    }()

    static var rulesFile: URL { supportDirectory.appendingPathComponent("rules.json") }
    static var calendarsFile: URL { supportDirectory.appendingPathComponent("calendars.json") }

    /// One plain-text list of dates per calendar, which is what the scheduled jobs
    /// read. Kept as flat files so they stay readable and greppable from a script.
    static var skipDirectory: URL { supportDirectory.appendingPathComponent("skip", isDirectory: true) }

    static func skipFile(for calendar: SkipCalendar) -> URL {
        skipDirectory.appendingPathComponent(calendar.dateFileName)
    }

    static var wrapperScript: URL { supportDirectory.appendingPathComponent("schedule_wrapper.sh") }
    static var activityLog: URL { supportDirectory.appendingPathComponent("activity.log") }
    static var runStateDirectory: URL { supportDirectory.appendingPathComponent("run-state", isDirectory: true) }

    static var launchAgentsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    }

    static let labelPrefix = "com.curfew"

    /// Moves an unreadable file aside instead of leaving it to be overwritten.
    /// Starting empty is recoverable; silently saving over the original is not.
    @discardableResult
    static func setAside(_ url: URL) -> Bool {
        let target = url.appendingPathExtension("bad")
        try? FileManager.default.removeItem(at: target)
        return (try? FileManager.default.moveItem(at: url, to: target)) != nil
    }

    static func ensureDirectories() {
        for dir in [supportDirectory, skipDirectory, runStateDirectory, launchAgentsDirectory] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
