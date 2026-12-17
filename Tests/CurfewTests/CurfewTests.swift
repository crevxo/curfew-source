import XCTest
@testable import Curfew

final class CurfewTests: XCTestCase {
    func testVersionComparison() {
        XCTAssertTrue(UpdateChecker.isNewer("v1.3", than: "1.2"))
        XCTAssertFalse(UpdateChecker.isNewer("v1.2.0", than: "1.2"))
        XCTAssertFalse(UpdateChecker.isNewer("v1.1.9", than: "1.2"))
    }

    func testWakeRecoveryChoosesFinalDueState() {
        var rule = Rule()
        rule.opensEnabled = true
        rule.openTime = TimeOfDay(hour: 8, minute: 0)
        rule.closesEnabled = true
        rule.closeTime = TimeOfDay(hour: 15, minute: 25)

        XCTAssertEqual(CatchUpRunner.latestDueAction(for: rule, nowMinutes: 9 * 60), .open)
        XCTAssertEqual(CatchUpRunner.latestDueAction(for: rule, nowMinutes: 16 * 60), .close)
    }

    func testEqualTimesPreferClose() {
        var rule = Rule()
        rule.openTime = TimeOfDay(hour: 8, minute: 0)
        rule.closeTime = TimeOfDay(hour: 8, minute: 0)
        XCTAssertEqual(CatchUpRunner.latestDueAction(for: rule, nowMinutes: 8 * 60), .close)
    }

    func testSingleYearPDFDoesNotRollJanuaryForward() {
        XCTAssertFalse(PDFCalendarParser.hasAcademicYearRange(in: "2026 Calendar"))
        XCTAssertEqual(PDFCalendarParser.year(forMonth: 2,
                                              headingStart: 2026,
                                              academicYearHeading: false), 2026)
        XCTAssertEqual(PDFCalendarParser.year(forMonth: 2,
                                              headingStart: 2026,
                                              academicYearHeading: true), 2027)
    }

    func testICSRecurrenceCancellationAndExclusion() throws {
        let text = """
        BEGIN:VCALENDAR
        BEGIN:VEVENT
        DTSTART;VALUE=DATE:20260907
        DTEND;VALUE=DATE:20260908
        SUMMARY:Office Closed
        RRULE:FREQ=YEARLY;COUNT=3
        EXDATE;VALUE=DATE:20270907
        END:VEVENT
        BEGIN:VEVENT
        DTSTART;VALUE=DATE:20261001
        SUMMARY:School Closed
        STATUS:CANCELLED
        END:VEVENT
        END:VCALENDAR
        """
        let candidates = try parseICS(text)
        let years = candidates.map { Calendar.current.component(.year, from: $0.date) }
        XCTAssertEqual(years, [2026, 2028])
        XCTAssertFalse(candidates.contains { Calendar.current.component(.month, from: $0.date) == 10 })
    }

    func testICSRejectsImpossibleDates() throws {
        let text = """
        BEGIN:VCALENDAR
        BEGIN:VEVENT
        DTSTART;VALUE=DATE:20260231
        SUMMARY:No School
        END:VEVENT
        END:VCALENDAR
        """
        XCTAssertThrowsError(try parseICS(text))
    }

    func testFailedWrapperActionCanRetry() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CurfewTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("wrapper.sh")
        try WrapperScript.body.write(to: script, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path, "--action", "open", "--app", "/missing/Test.app",
                             "--name", "Test", "--rule", "Test", "--key", "test.open"]
        process.environment = ["HOME": root.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        try process.run()
        process.waitUntilExit()

        XCTAssertNotEqual(process.terminationStatus, 0)
        let state = root.appendingPathComponent("Library/Application Support/Curfew/run-state")
        let markers = (try? FileManager.default.contentsOfDirectory(at: state,
                                                                    includingPropertiesForKeys: nil)) ?? []
        XCTAssertFalse(markers.contains { $0.pathExtension == "done" })
    }

    private func parseICS(_ text: String) throws -> [CalendarCandidate] {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CurfewTests-\(UUID().uuidString).ics")
        defer { try? FileManager.default.removeItem(at: url) }
        try text.write(to: url, atomically: true, encoding: .utf8)
        return try ICSParser.parse(url: url)
    }

    // MARK: - Missed-close recovery

    private struct RecoveryFixture {
        let dir: URL
        var rule = Rule()
        var runs: [[String]] = []
        let now: Date
        let day: (Int) -> String

        init(openTime: TimeOfDay = TimeOfDay(hour: 8, minute: 0),
             closeTime: TimeOfDay = TimeOfDay(hour: 15, minute: 25)) throws {
            dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("curfew-test-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            rule.name = "Probe"
            rule.appPath = "/Applications/Probe.app"
            rule.appName = "Probe"
            rule.bundleID = "com.example.probe"
            rule.openTime = openTime
            rule.closeTime = closeTime
            rule.weekdays = Set(Weekday.allCases)

            var c = DateComponents(year: 2026, month: 10, day: 14, hour: 8, minute: 40)
            c.timeZone = TimeZone.current
            now = Calendar.current.date(from: c)!
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            let n = now
            day = { offset in f.string(from: Calendar.current.date(byAdding: .day, value: offset, to: n)!) }
        }

        var activity: String { "\(day(-1)) 08:00:00\tProbe\topen\topened Probe\n" }

        func mark(_ offset: Int, _ action: RuleAction, _ suffix: String = "done") {
            let name = "\(day(offset))-\(LaunchdManager.label(for: rule, action: action)).\(suffix)"
            FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data())
        }

        func has(_ offset: Int, _ action: RuleAction, _ suffix: String = "done") -> Bool {
            let name = "\(day(offset))-\(LaunchdManager.label(for: rule, action: action)).\(suffix)"
            return FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path)
        }

        mutating func recover(activity override: String? = nil, succeed: Bool = true) {
            var captured: [[String]] = []
            CatchUpRunner.recoverMissedClose(for: rule, now: now,
                                             activity: override ?? activity,
                                             runStateDirectory: dir) { args in
                captured.append(args)
                return ShellResult(status: succeed ? 0 : 1, output: "")
            }
            runs += captured
        }
    }

    func testRecoveryClosesYesterdaysMissedCloseOnce() throws {
        var f = try RecoveryFixture()
        f.recover()
        addTeardownBlock { [dir = f.dir] in try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(f.runs.count, 1)
        XCTAssertTrue(f.runs[0].contains("--manual"))
        XCTAssertTrue(f.has(-1, .close))
        f.recover()
        XCTAssertEqual(f.runs.count, 1, "a completed recovery must not run again")
    }

    func testRecoveryIgnoresSkipCalendars() throws {
        var f = try RecoveryFixture()
        f.recover()
        addTeardownBlock { [dir = f.dir] in try? FileManager.default.removeItem(at: dir) }
        XCTAssertFalse(f.runs[0].contains("--skip"))
    }

    func testRecoveryLeavesAppAloneOnceTodaysOpenHasRunOrIsRunning() throws {
        var done = try RecoveryFixture()
        done.mark(0, .open)
        addTeardownBlock { [dir = done.dir] in try? FileManager.default.removeItem(at: dir) }
        done.recover()
        XCTAssertTrue(done.runs.isEmpty)

        var running = try RecoveryFixture()
        running.mark(0, .open, "done.lock")
        addTeardownBlock { [dir = running.dir] in try? FileManager.default.removeItem(at: dir) }
        running.recover()
        XCTAssertTrue(running.runs.isEmpty)
    }

    func testRecoveryWaitsOutTheMinuteTheOpenJobIsStarting() throws {
        var f = try RecoveryFixture(openTime: TimeOfDay(hour: 8, minute: 39))
        f.recover()
        addTeardownBlock { [dir = f.dir] in try? FileManager.default.removeItem(at: dir) }
        XCTAssertTrue(f.runs.isEmpty)
    }

    func testRecoverySkipsRulesThatOpenAfterTheyClose() throws {
        var f = try RecoveryFixture(openTime: TimeOfDay(hour: 20, minute: 0),
                                    closeTime: TimeOfDay(hour: 7, minute: 0))
        addTeardownBlock { [dir = f.dir] in try? FileManager.default.removeItem(at: dir) }
        f.mark(-1, .open)
        f.recover()
        XCTAssertTrue(f.runs.isEmpty)
    }

    func testRecoveryNeedsRecentActivityForTheRule() throws {
        var f = try RecoveryFixture()
        f.recover(activity: "")
        addTeardownBlock { [dir = f.dir] in try? FileManager.default.removeItem(at: dir) }
        XCTAssertTrue(f.runs.isEmpty)
        f.recover(activity: "2026-01-01 08:00:00\tProbe\topen\topened Probe\n")
        XCTAssertTrue(f.runs.isEmpty, "activity older than two weeks is not evidence")
    }

    func testRecoveryGivesUpAfterBoundedAttempts() throws {
        var f = try RecoveryFixture()
        addTeardownBlock { [dir = f.dir] in try? FileManager.default.removeItem(at: dir) }
        for _ in 0..<(CatchUpRunner.maxRecoveryAttempts + 3) { f.recover(succeed: false) }
        XCTAssertEqual(f.runs.count, CatchUpRunner.maxRecoveryAttempts)
        XCTAssertFalse(f.has(-1, .close))
    }

    /// Values confirmed against the system's DoNotDisturb framework: weekdays run
    /// Monday (bit 0) to Sunday (bit 6), and enabledSetting 2 means on.
    func testFocusScheduleDecoding() throws {
        let json = """
        {"data":[{"modeConfigurations":{
          "school":{"mode":{"name":"School"},"triggers":{"triggers":[
            {"enabledSetting":2,"timePeriodStartTimeHour":7,"timePeriodStartTimeMinute":30,
             "timePeriodEndTimeHour":14,"timePeriodEndTimeMinute":45,"timePeriodWeekdays":31}]}},
          "sleep":{"mode":{"name":"Sleep"},"triggers":{"triggers":[
            {"enabledSetting":1,"timePeriodStartTimeHour":22,"timePeriodEndTimeHour":6,
             "timePeriodWeekdays":64}]}}
        }}]}
        """
        let schedules = try FocusSchedules.parse(Data(json.utf8)).get()
        XCTAssertEqual(schedules.count, 2)

        let school = try XCTUnwrap(schedules.first)
        XCTAssertEqual(school.focusName, "School")
        XCTAssertTrue(school.isEnabled)
        XCTAssertEqual(school.weekdays, Weekday.workWeek)
        XCTAssertEqual(school.start, TimeOfDay(hour: 7, minute: 30))
        XCTAssertEqual(school.end, TimeOfDay(hour: 14, minute: 45))

        let sleep = schedules[1]
        XCTAssertFalse(sleep.isEnabled)
        XCTAssertEqual(sleep.weekdays, [.sunday])
    }

    func testKeepClosedOnlyActsWhenNeeded() {
        var rule = Rule()
        rule.bundleID = "com.example.app"
        rule.closesEnabled = true
        let running: (String) -> Bool = { _ in true }
        let stopped: (String) -> Bool = { _ in false }

        XCTAssertTrue(CatchUpRunner.shouldKeepClosed(rule, skipToday: false, isRunning: running))
        XCTAssertFalse(CatchUpRunner.shouldKeepClosed(rule, skipToday: false, isRunning: stopped))
        XCTAssertFalse(CatchUpRunner.shouldKeepClosed(rule, skipToday: true, isRunning: running))

        rule.keepClosed = false
        XCTAssertFalse(CatchUpRunner.shouldKeepClosed(rule, skipToday: false, isRunning: running))

        rule.keepClosed = true
        rule.bundleID = ""
        XCTAssertFalse(CatchUpRunner.shouldKeepClosed(rule, skipToday: false, isRunning: running))
    }

    func testOldRulesDecodeWithReliabilityDefaults() throws {
        let json = #"{"appName":"Discord","appPath":"/Applications/Discord.app","bundleID":"com.hnc.Discord"}"#
        let rule = try JSONDecoder().decode(Rule.self, from: Data(json.utf8))
        XCTAssertTrue(rule.keepClosed)
        XCTAssertTrue(rule.startBackgroundServiceOnOpen)
    }

    func testOpenPassesVPNServiceOnlyForKnownServices() {
        var mullvad = Rule()
        mullvad.bundleID = "net.mullvad.vpn"
        mullvad.appPath = "/Applications/Mullvad VPN.app"
        let args = LaunchdManager.wrapperArguments(for: mullvad, action: .open, skipCalendars: [])
        XCTAssertEqual(args.firstIndex(of: "--service").map { args[$0 + 1] }, "mullvad")

        mullvad.startBackgroundServiceOnOpen = false
        XCTAssertFalse(LaunchdManager.wrapperArguments(for: mullvad, action: .open, skipCalendars: []).contains("--service"))

        var discord = Rule()
        discord.bundleID = "com.hnc.Discord"
        XCTAssertFalse(LaunchdManager.wrapperArguments(for: discord, action: .open, skipCalendars: []).contains("--service"))
    }

    func testEveningCurfewCarriesOvernightOnly() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        var roblox = Rule()
        roblox.opensEnabled = false
        roblox.closesEnabled = true
        roblox.closeTime = TimeOfDay(hour: 19, minute: 30)
        roblox.weekdays = Weekday.workWeek

        // Tue Dec 15 night into Wed Dec 16.
        XCTAssertTrue(CatchUpRunner.carriesOvernight(roblox, now: at(16, 0, 30), calendars: [], calendar: cal))
        XCTAssertFalse(CatchUpRunner.carriesOvernight(roblox, now: at(16, 6, 0), calendars: [], calendar: cal))
        // Sunday night follows Saturday, which is not a schedule day.
        XCTAssertFalse(CatchUpRunner.carriesOvernight(roblox, now: at(14, 1, 0), calendars: [], calendar: cal))

        // A morning close does not carry over.
        var discord = roblox
        discord.closeTime = TimeOfDay(hour: 7, minute: 30)
        XCTAssertFalse(CatchUpRunner.carriesOvernight(discord, now: at(16, 0, 30), calendars: [], calendar: cal))

        // An app that opens after its close the same day is not carried over.
        var evening = roblox
        evening.closeTime = TimeOfDay(hour: 13, minute: 0)
        evening.opensEnabled = true
        evening.openTime = TimeOfDay(hour: 18, minute: 0)
        XCTAssertFalse(CatchUpRunner.carriesOvernight(evening, now: at(16, 0, 30), calendars: [], calendar: cal))
    }

    func testMorningCloseWithoutOpenStopsHolding() {
        var rule = Rule()
        rule.opensEnabled = false
        rule.closeTime = TimeOfDay(hour: 7, minute: 30)
        XCTAssertTrue(rule.needsKeepClosedEnd)
        XCTAssertTrue(CatchUpRunner.withinKeepClosed(rule, nowMinutes: 8 * 60))
        XCTAssertTrue(CatchUpRunner.withinKeepClosed(rule, nowMinutes: 15 * 60 + 29))
        XCTAssertFalse(CatchUpRunner.withinKeepClosed(rule, nowMinutes: 15 * 60 + 30))
        XCTAssertFalse(CatchUpRunner.withinKeepClosed(rule, nowMinutes: 20 * 60 + 46))

        rule.keepClosedUntil = TimeOfDay(hour: 12, minute: 0)
        XCTAssertFalse(CatchUpRunner.withinKeepClosed(rule, nowMinutes: 12 * 60))

        rule.opensEnabled = true
        rule.openTime = TimeOfDay(hour: 15, minute: 0)
        XCTAssertFalse(rule.needsKeepClosedEnd)

        var evening = Rule()
        evening.opensEnabled = false
        evening.closeTime = TimeOfDay(hour: 21, minute: 0)
        XCTAssertFalse(evening.needsKeepClosedEnd)
        XCTAssertTrue(CatchUpRunner.withinKeepClosed(evening, nowMinutes: 23 * 60))
    }
}
