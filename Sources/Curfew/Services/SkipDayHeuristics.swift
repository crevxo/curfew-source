import Foundation

/// Shared judgement about whether a calendar entry means "nothing should run".
///
/// A calendar mixes days off with events that happen *during* a normal day —
/// a meeting, a deadline, picture day. Rather than guess silently, both importers
/// use this to pre-tick the obvious days off and leave everything else for the
/// user to confirm.
enum SkipDayHeuristics {

    private static let closurePhrases = [
        "no school", "no classes", "school closed", "closed", "holiday", "break",
        "recess", "vacation", "no student", "student holiday", "staff development",
        "professional development", "in-service", "inservice", "teacher work",
        "teacher workday", "staff only", "non-attendance", "no attendance",
        "furlough", "institute day", "snow day", "day off", "campus closed",
        "public holiday", "bank holiday", "annual leave", "out of office", "ooo",
        "pto", "time off", "office closed", "shutdown", "observed",
        "winter break", "spring break", "fall break", "summer break", "thanksgiving",
        "christmas", "new year", "memorial day", "labor day", "independence day",
        "juneteenth", "presidents day", "president's day", "veterans day",
        "veteran's day", "martin luther king", "mlk", "columbus day",
        "indigenous peoples", "good friday", "easter monday", "yom kippur",
        "rosh hashanah", "eid", "diwali", "lunar new year"
    ]

    /// Entries that sound calendar-ish but are still ordinary working days.
    private static let attendancePhrases = [
        "early release", "early dismissal", "half day", "minimum day",
        "late start", "delayed start", "conference night", "back to school night",
        "open house", "picture day", "report card", "progress report",
        "first day", "last day", "graduation", "field trip", "assembly",
        "testing", "exam", "finals", "spirit week", "pep rally", "game",
        "concert", "practice", "tryout", "registration", "orientation"
    ]

    /// Phrases that settle the question outright. These beat the exclusions below,
    /// because a label like "Graduation, No School for grades 9-11" is a day off
    /// however much the word "graduation" suggests otherwise.
    private static let decisivePhrases = [
        "no school", "no classes", "no students", "no student", "school closed",
        "campus closed", "office closed", "closed all day", "non-attendance",
        "no attendance", "student holiday", "no pupil"
    ]

    /// True when the title reads like a day off rather than an event.
    static func looksLikeClosure(_ title: String) -> Bool {
        let text = title.lowercased()
        if decisivePhrases.contains(where: { text.contains($0) }) { return true }
        if attendancePhrases.contains(where: { text.contains($0) }) { return false }
        return closurePhrases.contains(where: { text.contains($0) })
    }
}
