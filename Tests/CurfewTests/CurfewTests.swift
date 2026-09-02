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
}
