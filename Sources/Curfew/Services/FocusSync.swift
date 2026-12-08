import Foundation
import AppIntents
import AppKit

/// Curfew's Focus Filter. Added to a Focus in System Settings, it runs each time
/// that Focus turns on or off, and the apps set to follow Focus open or close.
///
/// The filter has one switch. macOS calls `perform()` with the values the user set
/// when the Focus turns on, and with the defaults when it turns off, so a switch
/// that defaults to off is how the two cases are told apart.
struct CurfewFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Curfew"
    static let description: IntentDescription? = "Opens or closes the apps you set to follow Focus."

    @Parameter(title: "Use Curfew", default: false)
    var isActive: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: isActive ? "Apps follow this Focus" : "Off")
    }

    func perform() async throws -> some IntentResult {
        await FocusRunner.apply(focusOn: isActive)
        await FocusRunner.quitIfLaunchedForThis()
        return .result()
    }
}

@MainActor
enum FocusRunner {

    /// Set the first time the app comes to the front. A Focus change can start
    /// Curfew just to run the filter; that copy is never activated, and should
    /// not stay open.
    static var hasBeenActivated = false

    static func quitIfLaunchedForThis() {
        guard !hasBeenActivated else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if !hasBeenActivated { NSApp.terminate(nil) }
        }
    }

    /// Runs the open or close action of every enabled rule that follows Focus.
    /// Goes through the same wrapper script as the timed jobs, so skip days, the
    /// close mode and the activity log all behave the same way.
    static func apply(focusOn: Bool) async {
        let rules = loadRules().filter { $0.enabled && $0.followsFocus && !$0.appPath.isEmpty }
        Paths.ensureDirectories()
        // Logged every time, so the activity log shows whether the filter fires at
        // all, even when no app follows Focus.
        log(focusOn ? "on" : "off",
            "Focus turned \(focusOn ? "on" : "off"); \(rules.count) \(rules.count == 1 ? "app follows" : "apps follow") it")
        guard !rules.isEmpty else { return }
        try? WrapperScript.install()
        let skipDays = SkipDayStore()

        var jobs: [[String]] = []
        for rule in rules {
            let action = rule.focusAction.action(focusOn: focusOn)
            var arguments = LaunchdManager.wrapperArguments(for: rule,
                                                            action: action,
                                                            skipCalendars: skipDays.skipCalendars(for: rule),
                                                            manual: true)
            // No lateness check: a Focus change is never late.
            if let index = arguments.firstIndex(of: "--window"), index + 1 < arguments.count {
                arguments[index + 1] = "0"
            }
            if let index = arguments.firstIndex(of: "--rule"), index + 1 < arguments.count {
                arguments[index + 1] = "\(rule.displayName) (Focus)"
            }
            jobs.append(arguments)
        }

        // A polite quit can take several seconds, so the scripts run off the main
        // thread to keep an open Curfew window responsive.
        await Task.detached(priority: .userInitiated) {
            for arguments in jobs { LaunchdManager.run("/bin/bash", arguments) }
        }.value
    }

    /// Appends a line in the wrapper script's format: time, rule, action, message.
    private static func log(_ action: String, _ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let line = "\(formatter.string(from: Date()))\tFocus\t\(action)\t\(message)\n"
        let url = Paths.activityLog
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    private static func loadRules() -> [Rule] {
        guard let data = try? Data(contentsOf: Paths.rulesFile) else { return [] }
        return (try? JSONDecoder().decode([Rule].self, from: data)) ?? []
    }
}
