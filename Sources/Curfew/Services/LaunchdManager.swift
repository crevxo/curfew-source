import Foundation

enum RuleAction: String, CaseIterable {
    case open, close
}

struct ShellResult {
    var status: Int32
    var output: String
    var succeeded: Bool { status == 0 }
}

/// Writes launch agent plists and hands them to launchd.
///
/// Nothing here needs the app to stay running: once a plist is bootstrapped,
/// launchd owns the schedule and the app can quit entirely.
enum LaunchdManager {

    static let catchUpLabel = "\(Paths.labelPrefix).catchup"

    // MARK: - Naming

    static func label(for rule: Rule, action: RuleAction) -> String {
        "\(Paths.labelPrefix).\(rule.slug).\(action.rawValue)"
    }

    static func plistURL(for rule: Rule, action: RuleAction) -> URL {
        Paths.launchAgentsDirectory.appendingPathComponent(label(for: rule, action: action) + ".plist")
    }

    /// Every plist this app has ever written, found by prefix. Used to clean up
    /// jobs left behind by renamed or externally deleted rules.
    static func installedPlists() -> [URL] {
        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(at: Paths.launchAgentsDirectory,
                                                    includingPropertiesForKeys: nil)) ?? []
        return contents.filter {
            $0.lastPathComponent.hasPrefix(Paths.labelPrefix + ".") &&
            $0.pathExtension == "plist"
        }
    }

    // MARK: - Plist generation

    static func wrapperArguments(for rule: Rule,
                                 action: RuleAction,
                                 skipCalendars: [(name: String, url: URL)],
                                 manual: Bool = false) -> [String] {
        let time = action == .open ? rule.openTime : rule.closeTime
        var arguments: [String] = [
            Paths.wrapperScript.path,
            "--action", action.rawValue,
            "--app", rule.appPath,
            "--bundle", rule.bundleID,
            "--name", rule.appName,
            "--scheduled", time.clockString,
            "--window", String(rule.skipIfLate ? rule.latenessWindowMinutes : 0),
            "--rule", rule.displayName,
            "--key", label(for: rule, action: action)
        ]
        if manual { arguments.append("--manual") }
        if action == .open, rule.startBackgroundServiceOnOpen,
           let service = rule.backgroundService, service.startLabel != nil {
            arguments.append(contentsOf: ["--service", service.key])
        }
        if action == .close {
            arguments.append(contentsOf: ["--mode", rule.closeMode.rawValue])
            if rule.removeFromDockOnClose { arguments.append(contentsOf: ["--dock", "remove"]) }
            if rule.stopBackgroundServiceOnClose, let service = rule.backgroundService {
                arguments.append(contentsOf: ["--service", service.key])
            } else if let installed = InstalledService.forApp(bundleID: rule.bundleID,
                                                              appPath: rule.appPath),
                      !installed.programPath.isEmpty {
                // Not a service Curfew can switch off, but it can still watch for it
                // and say so rather than reporting a close it did not achieve.
                arguments.append(contentsOf: ["--watch", installed.programPath])
            }
        }

        // Only the calendars this app follows are handed to the job, which is what
        // lets one app stand down for school while another stands down for work.
        for calendar in skipCalendars {
            arguments.append(contentsOf: ["--skip", calendar.name, calendar.url.path])
        }

        return arguments
    }

    static func plistData(for rule: Rule,
                          action: RuleAction,
                          skipCalendars: [(name: String, url: URL)]) throws -> Data {
        let time = action == .open ? rule.openTime : rule.closeTime
        let calendarEntries = Weekday.allCases.compactMap { day -> [String: Any]? in
            guard rule.weekdays.contains(day) else { return nil }
            return ["Weekday": day.launchdValue, "Hour": time.hour, "Minute": time.minute]
        }
        let dict: [String: Any] = [
            "Label": label(for: rule, action: action),
            "Program": "/bin/bash",
            "ProgramArguments": ["/bin/bash"] + wrapperArguments(for: rule,
                                                                    action: action,
                                                                    skipCalendars: skipCalendars),
            "StartCalendarInterval": calendarEntries,
            "RunAtLoad": false,
            "ProcessType": "Interactive",
            "StandardErrorPath": Paths.supportDirectory.appendingPathComponent("launchd.err.log").path
        ]

        return try PropertyListSerialization.data(fromPropertyList: dict,
                                                  format: .xml,
                                                  options: 0)
    }

    /// One short-lived safety check for every schedule. StartInterval jobs run
    /// after wake, so this catches calendar jobs that macOS missed during sleep.
    static func syncCatchUpAgent(rules: [Rule]) -> String? {
        Paths.ensureDirectories()
        seedTodayFromExistingActivity(rules: rules)
        let url = Paths.launchAgentsDirectory.appendingPathComponent(catchUpLabel + ".plist")
        _ = bootout(label: catchUpLabel)
        guard let executable = Bundle.main.executablePath else { return "Could not locate Curfew." }
        let dict: [String: Any] = [
            "Label": catchUpLabel,
            "ProgramArguments": [executable, "--catch-up"],
            // Every minute: this is also what closes an app reopened after its
            // close time, so the gap has to stay short.
            "StartInterval": 60,
            "RunAtLoad": true,
            "ProcessType": "Background",
            "StandardErrorPath": Paths.supportDirectory.appendingPathComponent("launchd.err.log").path
        ]
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
            try data.write(to: url, options: .atomic)
            let result = bootstrap(plist: url)
            return result.succeeded ? nil : result.output
        } catch {
            return error.localizedDescription
        }
    }

    /// Updating Curfew late in the day must not replay actions that the old exact
    /// jobs already completed. This one-time migration turns today's existing log
    /// entries into the same small markers the new wrapper writes itself.
    private static func seedTodayFromExistingActivity(rules: [Rule]) {
        let migration = Paths.runStateDirectory.appendingPathComponent("wake-recovery-v1.done")
        guard !FileManager.default.fileExists(atPath: migration.path) else { return }

        let now = Date()
        let calendar = Calendar.current
        let components = calendar.dateComponents([.weekday, .hour, .minute], from: now)
        let weekday = components.weekday.flatMap(Weekday.init(rawValue:))
        let nowMinutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        let day = ISO8601DateFormatter.string(from: now,
                                              timeZone: .current,
                                              formatOptions: [.withFullDate])
        let activity = (try? String(contentsOf: Paths.activityLog, encoding: .utf8)) ?? ""

        for rule in rules where rule.enabled && weekday.map(rule.weekdays.contains) == true {
            for action in RuleAction.allCases {
                let enabled = action == .open ? rule.opensEnabled : rule.closesEnabled
                let time = action == .open ? rule.openTime : rule.closeTime
                let due = time.hour * 60 + time.minute <= nowMinutes
                let prefix = "\(day)"
                let signature = "\t\(rule.displayName)\t\(action.rawValue)\t"
                guard enabled, due,
                      activity.split(separator: "\n").contains(where: {
                          $0.hasPrefix(prefix) && $0.contains(signature)
                      }) else { continue }
                let marker = Paths.runStateDirectory
                    .appendingPathComponent("\(day)-\(label(for: rule, action: action)).done")
                FileManager.default.createFile(atPath: marker.path, contents: Data())
            }
        }
        FileManager.default.createFile(atPath: migration.path, contents: Data())
    }

    // MARK: - Sync

    /// Makes launchd's state match `rule`, removing any stale jobs for it first.
    @discardableResult
    static func sync(rule: Rule, skipCalendars: [(name: String, url: URL)]) -> [String] {
        Paths.ensureDirectories()
        var problems: [String] = []

        for action in RuleAction.allCases {
            let wanted: Bool
            switch action {
            case .open:  wanted = rule.enabled && rule.opensEnabled
            case .close: wanted = rule.enabled && rule.closesEnabled
            }

            let url = plistURL(for: rule, action: action)

            // Always unload first so an edited schedule is genuinely replaced.
            _ = bootout(label: label(for: rule, action: action))

            guard wanted, !rule.weekdays.isEmpty, !rule.appPath.isEmpty else {
                try? FileManager.default.removeItem(at: url)
                continue
            }

            do {
                let data = try plistData(for: rule, action: action, skipCalendars: skipCalendars)
                try data.write(to: url, options: .atomic)
                let result = bootstrap(plist: url)
                if !result.succeeded {
                    problems.append("Could not schedule the \(action.rawValue) job: \(result.output)")
                }
            } catch {
                problems.append("Could not write the \(action.rawValue) schedule: \(error.localizedDescription)")
            }
        }

        return problems
    }

    /// Unloads and deletes both jobs belonging to a rule.
    static func remove(rule: Rule) {
        for action in RuleAction.allCases {
            _ = bootout(label: label(for: rule, action: action))
            try? FileManager.default.removeItem(at: plistURL(for: rule, action: action))
        }
    }

    /// Deletes any plist with our prefix that no live rule claims. Catches jobs
    /// stranded by a rename or by editing rules.json outside the app.
    static func pruneOrphans(keeping rules: [Rule]) {
        var expected = Set<String>()
        for rule in rules {
            for action in RuleAction.allCases {
                expected.insert(plistURL(for: rule, action: action).lastPathComponent)
            }
        }
        for url in installedPlists() where !expected.contains(url.lastPathComponent) {
            let label = url.deletingPathExtension().lastPathComponent
            if label == catchUpLabel { continue }
            _ = bootout(label: label)
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// True when launchd currently knows about this job.
    static func isLoaded(label: String) -> Bool {
        let result = run("/bin/launchctl", ["print", "gui/\(getuid())/\(label)"])
        return result.succeeded
    }

    // MARK: - launchctl

    private static var domain: String { "gui/\(getuid())" }

    private static func bootstrap(plist: URL) -> ShellResult {
        let modern = run("/bin/launchctl", ["bootstrap", domain, plist.path])
        if modern.succeeded { return modern }
        // Fall back to the older verb on systems where bootstrap is unhappy.
        return run("/bin/launchctl", ["load", "-w", plist.path])
    }

    private static func bootout(label: String) -> ShellResult {
        let modern = run("/bin/launchctl", ["bootout", "\(domain)/\(label)"])
        if modern.succeeded { return modern }
        return run("/bin/launchctl", ["remove", label])
    }

    /// Runs a manual test without claiming the real scheduled action for today.
    static func runNow(rule: Rule,
                       action: RuleAction,
                       skipCalendars: [(name: String, url: URL)]) -> ShellResult {
        var arguments = wrapperArguments(for: rule,
                                         action: action,
                                         skipCalendars: skipCalendars,
                                         manual: true)
        if let index = arguments.firstIndex(of: "--window"), index + 1 < arguments.count {
            arguments[index + 1] = "0"
        }
        return run("/bin/bash", arguments)
    }

    @discardableResult
    static func run(_ launchPath: String, _ arguments: [String]) -> ShellResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
        } catch {
            return ShellResult(status: -1, output: error.localizedDescription)
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ShellResult(status: process.terminationStatus, output: text)
    }
}
