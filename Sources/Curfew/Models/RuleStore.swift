import Foundation
import SwiftUI

@MainActor
final class RuleStore: ObservableObject {
    @Published private(set) var rules: [Rule] = []
    @Published var lastError: String?

    /// Set when the store could not read its file *and* could not move it aside.
    /// Saving is blocked while true so nothing is written over recoverable data.
    private var loadFailed = false

    /// Supplies the skip-day files a given rule follows. Set once at start-up so
    /// the store can rebuild jobs without reaching for the calendar store itself.
    var skipCalendarsForRule: (Rule) -> [(name: String, url: URL)] = { _ in [] }

    init() {
        Paths.ensureDirectories()
        try? WrapperScript.install()
        load()
        LaunchdManager.pruneOrphans(keeping: rules)
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: Paths.rulesFile) else { return }
        do {
            rules = try JSONDecoder().decode([Rule].self, from: data)
        } catch {
            // Starting empty is only safe if the original is preserved: the very
            // next save would otherwise write an empty list over it for good.
            let saved = Paths.setAside(Paths.rulesFile)
            lastError = saved
                ? "Your saved apps could not be read, so the list started empty. The old file was kept as rules.json.bad."
                : "Your saved apps could not be read, and the file could not be set aside. Nothing has been changed."
            loadFailed = !saved
        }
    }

    @discardableResult
    func save() -> Bool {
        // Refuse to write over a file we could not read and could not preserve.
        guard !loadFailed else { return false }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(rules).write(to: Paths.rulesFile, options: .atomic)
            return true
        } catch {
            lastError = "Could not save your rules: \(error.localizedDescription)"
            return false
        }
    }

    // MARK: - Editing

    @discardableResult
    func add(_ rule: Rule) -> Bool {
        rules.append(rule)
        if save() {
            applySchedule(for: rule)
            return true
        } else {
            rules.removeAll { $0.id == rule.id }
            return false
        }
    }

    /// Replaces a rule and rebuilds its launchd jobs. The old jobs are removed by
    /// label first, because renaming a rule changes the label it schedules under.
    func update(_ rule: Rule, previous: Rule?) {
        let savedRules = rules
        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[index] = rule
        } else {
            rules.append(rule)
        }
        guard save() else { rules = savedRules; return }
        if let previous, previous.slug != rule.slug {
            LaunchdManager.remove(rule: previous)
        }
        applySchedule(for: rule)
    }

    func delete(_ rule: Rule) {
        let savedRules = rules
        rules.removeAll { $0.id == rule.id }
        guard save() else { rules = savedRules; return }
        LaunchdManager.remove(rule: rule)
    }

    func setEnabled(_ enabled: Bool, for rule: Rule) {
        guard var copy = rules.first(where: { $0.id == rule.id }) else { return }
        copy.enabled = enabled
        update(copy, previous: rule)
    }

    private func applySchedule(for rule: Rule) {
        let problems = LaunchdManager.sync(rule: rule, skipCalendars: skipCalendarsForRule(rule))
        if !problems.isEmpty {
            lastError = problems.joined(separator: "\n")
        }
    }

    /// Gives every app an explicit list of the calendars it follows.
    ///
    /// An app created before calendars existed has no list, which is read as "all of
    /// them". Left that way, two apps that look identical in the editor would behave
    /// differently the next time a calendar is imported — one would pick it up, the
    /// other would not. Writing the list out once makes the rule simple and the same
    /// everywhere: a newly imported calendar starts unticked, and you say which apps
    /// should follow it.
    func adoptExistingCalendars(_ ids: Set<UUID>) {
        let savedRules = rules
        var changed = false
        for index in rules.indices where rules[index].skipCalendarIDs == nil {
            rules[index].skipCalendarIDs = ids
            changed = true
        }
        if changed, !save() { rules = savedRules }
    }

    /// Drops a deleted calendar from every app that referenced it.
    ///
    /// Without this an app could be left following a calendar that no longer
    /// exists, which reads as "follows nothing" and would quietly stop it pausing
    /// on any day at all.
    func forgetCalendar(_ id: UUID) {
        let savedRules = rules
        var changed = false
        for index in rules.indices where rules[index].skipCalendarIDs?.contains(id) == true {
            rules[index].skipCalendarIDs?.remove(id)
            changed = true
        }
        if changed, !save() { rules = savedRules }
    }

    /// Rewrites every job from scratch. Useful after a macOS update or if the
    /// user suspects things have drifted.
    func resyncAll() {
        try? WrapperScript.install()
        LaunchdManager.pruneOrphans(keeping: rules)
        var problems: [String] = []
        for rule in rules {
            problems.append(contentsOf: LaunchdManager.sync(rule: rule, skipCalendars: skipCalendarsForRule(rule)))
        }
        if let problem = LaunchdManager.syncCatchUpAgent(rules: rules) {
            problems.append("Could not start wake recovery: \(problem)")
        }
        lastError = problems.isEmpty ? nil : problems.joined(separator: "\n")
    }
}
