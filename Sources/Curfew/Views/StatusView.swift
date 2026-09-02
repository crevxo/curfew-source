import SwiftUI
import AppKit

struct StatusView: View {
    @EnvironmentObject private var ruleStore: RuleStore
    @EnvironmentObject private var skipDayStore: SkipDayStore

    @State private var activity: [String] = []
    @State private var now = Date()
    @State private var expectedCount = 0
    @State private var missingCount = 0
    @State private var recoveryMissing = false
    @State private var healthCheck: Task<Void, Never>?
    @State private var permissionGaps: [String] = []

    private let tick = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    /// Calendars that mark today as a day off.
    private var offToday: [SkipCalendar] { skipDayStore.calendarsMarking(now) }
    private var anyOffToday: Bool { !offToday.isEmpty }

    private var upcoming: [UpcomingAction] {
        Scheduling.upcoming(rules: ruleStore.rules,
                            skipDays: { skipDayStore.skipDates(for: $0) },
                            from: now)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                todayBanner
                nextActions
                if !ruleStore.rules.isEmpty { healthCard }
                if !permissionGaps.isEmpty { permissionCard }
                activityCard
            }
            .padding(26)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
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
        // One check at a time: refreshes overlap (timer, rule change, appearing),
        // and without this an older slower answer can land after a newer one and
        // leave the card reporting a state that is no longer true.
        // Only apps set to quit politely need Automation, and macOS can only answer
        // for one that is running — anything else is reported as no gap rather than
        // as a scary warning the user cannot act on.
        permissionGaps = ruleStore.rules
            .filter { $0.isSchedulable && $0.closesEnabled && $0.closeMode == .graceful && !$0.bundleID.isEmpty }
            .filter { AutomationPermission.status(forBundleID: $0.bundleID) == .denied }
            .map(\.displayName)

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

    // MARK: - Today

    private var todayBanner: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Self.dateFormatter.string(from: now))
                .font(.system(size: 26, weight: .semibold))

            HStack(spacing: 12) {
                Image(systemName: anyOffToday ? "moon.zzz.fill" : "clock.badge.checkmark.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(anyOffToday ? Color.secondary : Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(anyOffToday ? "A skip day for \(offToday.map(\.name).joined(separator: ", "))" : "Schedules run today")
                        .font(.title3.weight(.semibold))
                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(anyOffToday ? Color(nsColor: .controlBackgroundColor)
                                      : Color.accentColor.opacity(0.10))
            )
        }
    }

    private var reason: String {
        if anyOffToday {
            let paused = ruleStore.rules
                .filter { $0.isSchedulable && skipDayStore.isSkipDay(now, for: $0) }
                .map(\.displayName)
            if paused.isEmpty { return "No app follows it." }
            return "Paused: \(paused.joined(separator: ", "))"
        }
        return skipDayStore.calendars.isEmpty ? "No skip days set." : "Everything runs as scheduled."
    }

    // MARK: - Next up

    private var nextActions: some View {
        Card("Coming up") {
            if ruleStore.rules.isEmpty {
                emptyLine("No apps yet.")
            } else if upcoming.isEmpty {
                emptyLine("Nothing scheduled.")
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(upcoming.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider().padding(.vertical, 8) }
                        HStack(spacing: 12) {
                            AppIcon(path: item.rule.appPath, size: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(item.verb) \(item.rule.appName.isEmpty ? item.rule.displayName : item.rule.appName)")
                                    .fontWeight(.medium)
                                Text(item.rule.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(item.relativeDescription)
                                .font(.callout)
                                .foregroundStyle(index == 0 ? .primary : .secondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Health

    /// A plain-language check that what the app thinks is scheduled is what
    /// launchd actually has loaded.
    private var healthCard: some View {
        Card("Status") {
            HStack(spacing: 12) {
                Image(systemName: missingCount == 0 && !recoveryMissing
                      ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(missingCount == 0 && !recoveryMissing ? .green : .orange)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(recoveryMissing
                         ? "Wake recovery is not loaded"
                         : missingCount == 0
                         ? "\(expectedCount) scheduled \(expectedCount == 1 ? "action" : "actions") handed to macOS"
                         : "\(missingCount) of \(expectedCount) scheduled actions are not loaded")
                        .fontWeight(.medium)
                    Text(missingCount == 0 && !recoveryMissing
                         ? "Runs with the app closed."
                         : "Try the refresh button in the sidebar.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    /// Only shown when something actually needs attention. Apps set to force quit
    /// need no permission, so they never appear here.
    private var permissionCard: some View {
        Card("Permission") {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cannot quit \(permissionGaps.joined(separator: ", ")) politely")
                        .fontWeight(.medium)
                    Text("Open the app in the sidebar to allow it. Until then it is closed cleanly by another route.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    // MARK: - Activity

    private var activityCard: some View {
        Card("Recent activity") {
            if activity.isEmpty {
                emptyLine("Nothing has run yet.")
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(activity.prefix(12).enumerated()), id: \.offset) { index, line in
                        if index > 0 { Divider().padding(.vertical, 6) }
                        ActivityLine(raw: line)
                    }
                    if activity.count > 12 {
                        Divider().padding(.vertical, 8)
                        Button("Open Full Log") {
                            NSWorkspace.shared.open(Paths.activityLog)
                        }
                        .buttonStyle(.link)
                        .font(.callout)
                    }
                }
            }
        }
    }

    private func emptyLine(_ text: String) -> some View {
        Text(text)
            .font(.callout)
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
