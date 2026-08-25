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

    static func plistData(for rule: Rule,
                          action: RuleAction,
                          skipCalendars: [(name: String, url: URL)]) throws -> Data {
        let time = action == .open ? rule.openTime : rule.closeTime

        var calendarEntries: [[String: Any]] = []
        for day in Weekday.allCases where rule.weekdays.contains(day) {
            calendarEntries.append([
                "Weekday": day.launchdValue,
                "Hour": time.hour,
                "Minute": time.minute
            ])
        }

        var arguments: [String] = [
            Paths.wrapperScript.path,
            "--action", action.rawValue,
            "--app", rule.appPath,
            "--bundle", rule.bundleID,
            "--name", rule.appName,
            "--scheduled", time.clockString,
            "--window", String(rule.skipIfLate ? rule.latenessWindowMinutes : 0),
            "--rule", rule.displayName
        ]
        if action == .close {
            arguments.append(contentsOf: ["--mode", rule.closeMode.rawValue])
            if rule.removeFromDockOnClose { arguments.append(contentsOf: ["--dock", "remove"]) }
        }

        // Only the calendars this app follows are handed to the job, which is what
        // lets one app stand down for school while another stands down for work.
        for calendar in skipCalendars {
            arguments.append(contentsOf: ["--skip", calendar.name, calendar.url.path])
        }

        let dict: [String: Any] = [
            "Label": label(for: rule, action: action),
            "Program": "/bin/bash",
            "ProgramArguments": ["/bin/bash"] + arguments,
            "StartCalendarInterval": calendarEntries,
            "RunAtLoad": false,
            "ProcessType": "Interactive",
            "StandardErrorPath": Paths.supportDirectory.appendingPathComponent("launchd.err.log").path
        ]

        return try PropertyListSerialization.data(fromPropertyList: dict,
                                                  format: .xml,
                                                  options: 0)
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

    /// Runs a job immediately, ignoring its schedule but still honouring the
    /// skip-day check inside the wrapper. Used by the "Run now" test button.
    static func kickstart(label: String) -> ShellResult {
        run("/bin/launchctl", ["kickstart", "-k", "\(domain)/\(label)"])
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
