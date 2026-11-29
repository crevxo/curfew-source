import SwiftUI
import AppKit

struct StatusView: View {
    @EnvironmentObject private var ruleStore: RuleStore
    @EnvironmentObject private var skipDayStore: SkipDayStore

    /// Opens the app picker. Owned by the sidebar, which presents the sheet.
    var onAddApp: () -> Void = {}

    @State private var activity: [String] = []
    @State private var now = Date()
    @State private var expectedCount = 0
    @State private var missingCount = 0
    @State private var recoveryMissing = false
    @State private var healthCheck: Task<Void, Never>?
    @State private var permissionGaps: [String] = []
    @State private var showAllActivity = false

    private let tick = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    /// Calendars that mark today as a day off.
    private var offToday: [SkipCalendar] { skipDayStore.calendarsMarking(now) }
    private var anyOffToday: Bool { !offToday.isEmpty }
    private var healthy: Bool { missingCount == 0 && !recoveryMissing }

    private var upcoming: [UpcomingAction] {
        Scheduling.upcoming(rules: ruleStore.rules,
                            skipDays: { skipDayStore.skipDates(for: $0) },
                            from: now)
    }

    var body: some View {
        Screen(title: "Today",
               subtitle: Self.dateFormatter.string(from: now),
               tint: anyOffToday ? .indigo : .accentColor) {
            if ruleStore.rules.isEmpty {
                welcome
            } else {
                todayCard
                if !permissionGaps.isEmpty { permissionCard }
            }
            activityCard
        }
        .onAppear { refresh() }
        .onReceive(tick) { _ in refresh() }
        // A rule being saved, removed or re-synced changes what launchd holds, so
        // the reading below has to be taken again rather than left as it was.
        .onChange(of: ruleStore.rules) { _, _ in refresh() }
    }

    private func refresh() {
        now = Date()
        activity = Scheduling.recentActivity(limit: 40)

        // Asking launchd what it holds means running a subprocess per job, which is
        // far too slow to sit inside a view's body. It happens here instead, off the
        // main thread, and the answer is kept until something changes.
        let wanted = ruleStore.rules.flatMap { rule -> [String] in
            guard rule.isSchedulable else { return [] }
            var labels: [String] = []
            if rule.opensEnabled { labels.append(LaunchdManager.label(for: rule, action: .open)) }
            if rule.closesEnabled { labels.append(LaunchdManager.label(for: rule, action: .close)) }
            return labels
        }
        // Only apps set to quit politely need Automation, and macOS can only answer
        // for one that is running — anything else is reported as no gap rather than
        // as a scary warning the user cannot act on.
        permissionGaps = ruleStore.rules
            .filter { $0.enabled && !$0.appPath.isEmpty && ($0.isSchedulable && $0.closesEnabled || $0.followsFocus)
                && $0.closeMode == .graceful && !$0.bundleID.isEmpty }
            .filter { AutomationPermission.status(forBundleID: $0.bundleID) == .denied }
            .map(\.displayName)

        // One check at a time: refreshes overlap (timer, rule change, appearing),
        // and without this an older slower answer can land after a newer one and
        // leave the card reporting a state that is no longer true.
        healthCheck?.cancel()
        healthCheck = Task.detached(priority: .utility) {
            let missing = wanted.filter { !LaunchdManager.isLoaded(label: $0) }.count
            let recoveryMissing = !wanted.isEmpty
                && !LaunchdManager.isLoaded(label: LaunchdManager.catchUpLabel)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.expectedCount = wanted.count
                self.missingCount = missing
                self.recoveryMissing = recoveryMissing
            }
        }
    }

    // MARK: - Welcome

    private var welcome: some View {
        Card("No apps yet", systemImage: "moon.stars") {
            Button {
                onAddApp()
            } label: {
                Label("Add App", systemImage: "plus")
            }
            .glassButton(prominent: true)
        }
    }

    // MARK: - Today

    /// One card that answers "is everything going to happen today?": whether
    /// today is a skip day, and whether macOS actually holds the schedules.
    private var todayCard: some View {
        Card(anyOffToday
             ? "Day off for \(offToday.map(\.name).joined(separator: ", "))"
             : (runsToday ? "Coming up today" : "Nothing scheduled today"),
             systemImage: anyOffToday ? "moon.zzz" : "clock",
             tint: anyOffToday ? .indigo : (healthy ? nil : .orange)) {
            VStack(alignment: .leading, spacing: 14) {
                if anyOffToday { Text(reason).foregroundStyle(.secondary) }
                upcomingList

                if !healthy {
                    Divider()
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(recoveryMissing
                             ? "Wake recovery isn't loaded."
                             : "\(missingCount) of \(expectedCount) schedules aren't loaded.")
                            .font(.callout)
                        Spacer(minLength: 8)
                        Button("Fix") {
                            ruleStore.resyncAll()
                            refresh()
                        }
                        .glassButton(prominent: true)
                        .tint(.orange)
                    }
                }
            }
        }
    }

    private var reason: String {
        if anyOffToday {
            let paused = ruleStore.rules
                .filter { $0.isSchedulable && skipDayStore.isSkipDay(now, for: $0) }
                .map(\.displayName)
            if paused.isEmpty { return "No app uses this calendar." }
            return "Skipped: \(paused.joined(separator: ", "))"
        }
        return ""
    }

    private var runsToday: Bool {
        upcoming.contains { Calendar.current.isDate($0.date, inSameDayAs: now) }
    }

    // MARK: - Next up

    @ViewBuilder
    private var upcomingList: some View {
        if upcoming.isEmpty {
            emptyLine("Nothing scheduled.")
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(upcoming.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider().padding(.vertical, 10) }
                    HStack(spacing: 10) {
                        AppIcon(path: item.rule.appPath, size: 28)
                        Text("\(item.verb) \(item.rule.appName.isEmpty ? item.rule.displayName : item.rule.appName)")
                            .fontWeight(index == 0 ? .semibold : .regular)
                        Spacer()
                        Text(item.relativeDescription)
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(index == 0 ? .primary : .secondary)
                    }
                }
            }
        }
    }

    /// Only shown when something actually needs attention. Apps set to force quit
    /// need no permission, so they never appear here.
    private var permissionCard: some View {
        Card("Needs permission to quit \(permissionGaps.joined(separator: ", "))",
             systemImage: "hand.raised",
             tint: .orange) {
            Text("Select it in the sidebar and click Allow.")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Activity

    private var activityCard: some View {
        let limit = showAllActivity ? 15 : 4
        return Card("Recent activity", systemImage: "list.bullet") {
            if activity.isEmpty {
                emptyLine("Nothing has run yet.")
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(activity.prefix(limit).enumerated()), id: \.offset) { index, line in
                        if index > 0 { Divider().padding(.vertical, 8) }
                        ActivityLine(raw: line)
                    }
                    HStack {
                        if activity.count > 4 {
                            Button(showAllActivity ? "Show less" : "Show more") {
                                withAnimation(.snappy) { showAllActivity.toggle() }
                            }
                        }
                        Spacer()
                        Button("Open Full Log") {
                            NSWorkspace.shared.open(Paths.activityLog)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.callout)
                    .padding(.top, 12)
                }
            }
        }
    }

    private func emptyLine(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEEE, MMMM d"
        return f
    }()
}

/// One tab-separated line from the wrapper script's log.
private struct ActivityLine: View {
    let raw: String

    private var parts: [String] { raw.components(separatedBy: "\t") }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(parts.count > 3 ? parts[3] : raw)
                    .font(.callout)
                if parts.count > 1, !parts[1].isEmpty, parts[1] != "?" {
                    Text(parts[1])
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let stamp = parts.first {
                Text(stamp)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
