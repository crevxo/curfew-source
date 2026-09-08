import SwiftUI
import AppKit

struct RuleEditorView: View {
    @EnvironmentObject private var ruleStore: RuleStore
    @EnvironmentObject private var catalog: AppCatalog
    @EnvironmentObject private var skipDayStore: SkipDayStore
    @EnvironmentObject private var session: EditorSession

    let original: Rule
    let onDelete: () -> Void

    @State private var draft: Rule
    @State private var showingAppPicker = false
    @State private var testResult: String?
    @State private var automation: AutomationPermission.Status = .notAsked

    init(rule: Rule, onDelete: @escaping () -> Void) {
        self.original = rule
        self.onDelete = onDelete
        _draft = State(initialValue: rule)
    }

    private var hasChanges: Bool { draft != original }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                daysSection
                calendarsSection
                timesSection
                reliabilitySection
                removeSection
                Spacer(minLength: 0)
            }
            .padding(26)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .onAppear { publish(); refreshAutomation() }
        .onChange(of: draft.bundleID) { _, _ in refreshAutomation() }
        .onChange(of: draft.closeMode) { _, _ in refreshAutomation() }
        .onChange(of: draft) { _, _ in publish() }
        // Saving does not touch the draft, it moves the saved copy underneath it,
        // so the pending state has to be recalculated from that side too.
        .onChange(of: original) { _, _ in publish() }
        .onDisappear { session.clear() }
        .sheet(isPresented: $showingAppPicker) {
            AppPickerView { chosen in
                draft.appPath = chosen.path
                draft.appName = chosen.name
                draft.bundleID = chosen.bundleID
                if draft.name.isEmpty { draft.name = chosen.name }
            }
            .environmentObject(catalog)
        }
        .alert("Test run", isPresented: Binding(get: { testResult != nil },
                                                set: { if !$0 { testResult = nil } })) {
            Button("OK") { testResult = nil }
        } message: {
            Text(testResult ?? "")
        }
    }

    // MARK: - Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                AppIcon(path: draft.appPath, size: 38)
                Text(draft.appName.isEmpty ? "Choose an app" : draft.appName)
                    .font(.system(size: 26, weight: .semibold))
                Button("Change…") { showingAppPicker = true }
                    .buttonStyle(.link)
            }

            HStack(spacing: 12) {
                Toggle("Scheduled", isOn: $draft.enabled)
                    .toggleStyle(.switch)

                if let problem = draft.validationProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                } else if hasChanges {
                    Label("Unsaved changes", systemImage: "pencil")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Label("Saved and scheduled", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.green)
                }

                Spacer(minLength: 12)

                Button("Revert") { draft = original }
                    .disabled(!hasChanges)
                Button("Save") { ruleStore.update(draft, previous: original) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!hasChanges || draft.validationProblem != nil)
            }
        }
    }

    private var removeSection: some View {
        HStack {
            Spacer()
            Button(role: .destructive, action: onDelete) {
                Label("Remove this app", systemImage: "trash")
            }
        }
        .padding(.top, 4)
    }

    private var daysSection: some View {
        Card("Days") {
            HStack(spacing: 8) {
                ForEach(Weekday.allCases) { day in
                    WeekdayToggle(day: day, isOn: draft.weekdays.contains(day)) {
                        if draft.weekdays.contains(day) {
                            draft.weekdays.remove(day)
                        } else {
                            draft.weekdays.insert(day)
                        }
                    }
                }
                Spacer()
                Button("Weekdays") { draft.weekdays = Weekday.workWeek }
                    .buttonStyle(.link)
                    .font(.callout)
            }
        }
    }

    /// Which calendars pause this app. Nothing is ticked implicitly: an entry that
    /// predates calendars follows all of them until the user says otherwise, and
    /// touching any box here makes the choice explicit from then on.
    private var calendarsSection: some View {
        Card("Skip Days") {
            VStack(alignment: .leading, spacing: 10) {
                if skipDayStore.calendars.isEmpty {
                    Text("No calendars yet.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(skipDayStore.calendars) { calendar in
                        Toggle(isOn: Binding(
                            get: { draft.skipCalendarIDs?.contains(calendar.id) ?? true },
                            set: { isOn in
                                var chosen = draft.skipCalendarIDs
                                    ?? Set(skipDayStore.calendars.map(\.id))
                                if isOn { chosen.insert(calendar.id) } else { chosen.remove(calendar.id) }
                                draft.skipCalendarIDs = chosen
                            }
                        )) {
                            HStack(spacing: 6) {
                                Text(calendar.name)
                                Text("\(calendar.dates.count) days")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if (draft.skipCalendarIDs ?? Set(skipDayStore.calendars.map(\.id))).isEmpty {
                        Label("Never pauses", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .help("This app runs on every day you have ticked, holidays included.")
                    }
                }
            }
        }
    }

    private var timesSection: some View {
        Card("Times") {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: $draft.opensEnabled) {
                        Text("Open the app").fontWeight(.medium)
                    }
                    if draft.opensEnabled {
                        timePicker(label: "at", time: $draft.openTime)
                            .padding(.leading, 22)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: $draft.closesEnabled) {
                        Text("Close the app").fontWeight(.medium)
                    }
                    if draft.closesEnabled {
                        VStack(alignment: .leading, spacing: 10) {
                            timePicker(label: "at", time: $draft.closeTime)
                            Picker("How", selection: $draft.closeMode) {
                                ForEach(CloseMode.allCases) { mode in
                                    Text(mode.label).tag(mode).help(mode.explanation)
                                }
                            }
                            .pickerStyle(.radioGroup)

                            Divider()

                            Toggle("Remove from Dock", isOn: $draft.removeFromDockOnClose)
                                .help("Unpins the app so it is not on show once it has quit. Opening it again puts it back by itself.")

                            backgroundServiceRow

                            if draft.closeMode == .graceful { automationRow }
                        }
                        .padding(.leading, 22)
                    }
                }
            }
        }
    }

    /// Shown only for the apps that actually have a second half to shut down, with
    /// the reason spelled out: the whole problem with this one is that there is
    /// nothing on screen to tell you the app is still running.
    @ViewBuilder
    private var backgroundServiceRow: some View {
        if let service = draft.backgroundService {
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Toggle(service.toggleLabel, isOn: $draft.stopBackgroundServiceOnClose)
                Text(service.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 22)
            }
        } else if let installed = InstalledService.forApp(bundleID: draft.bundleID,
                                                          appPath: draft.appPath) {
            Divider()
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(draft.appName) runs something in the background")
                        .font(.caption)
                    Text(installed.runsAsRoot
                         ? "It installs a service (\(installed.label)) that keeps running after the app is quit. Curfew cannot stop it without an administrator password, so it will report what is still running instead of calling the app closed."
                         : "It installs a service (\(installed.label)) that keeps running after the app is quit. Curfew will try to stop it as well, and say so if it cannot.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
        }
    }

    /// Quitting politely is the one thing here that needs the user's permission.
    /// Force quit does not, so this only appears when it is actually relevant.
    @ViewBuilder
    private var automationRow: some View {
        Divider()
        HStack(spacing: 8) {
            Image(systemName: automation.isUsable ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(automation.isUsable ? .green : .orange)
            Text("Permission to quit \(draft.appName.isEmpty ? "this app" : draft.appName): \(automation.label)")
                .font(.caption)
                .foregroundStyle(.secondary)

            if !automation.isUsable {
                Button("Allow…") {
                    automation = AutomationPermission.request(forBundleID: draft.bundleID)
                }
                .font(.caption)
                .disabled(automation == .targetNotRunning)
            }
            Spacer()
        }
        .help(automation == .targetNotRunning
              ? "macOS can only answer this while the app is open. Open \(draft.appName) and come back."
              : "Without it Curfew still closes the app cleanly, it just cannot use the polite Command-Q route.")
    }

    private var reliabilitySection: some View {
        Card("Missed Actions") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Skip if late", isOn: $draft.skipIfLate)
                    .help("macOS runs a missed schedule as soon as the Mac wakes. With this on, anything later than the limit below is dropped instead.")
                if draft.skipIfLate {
                    Picker("Grace period", selection: $draft.latenessWindowMinutes) {
                        Text("30 minutes").tag(30)
                        Text("1 hour").tag(60)
                        Text("2 hours").tag(120)
                        Text("4 hours").tag(240)
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: 220, alignment: .leading)
                }

                Divider().padding(.vertical, 4)

                HStack {
                    Button("Test Now") { runNow() }
                        .disabled(hasChanges || draft.validationProblem != nil)
                        .help("Runs this app's actions immediately, exactly as the schedule would.")
                    if hasChanges {
                        Text("Save first").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func timePicker(label: String, time: Binding<TimeOfDay>) -> some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary)
            DatePicker("", selection: Binding(
                get: { time.wrappedValue.asDate() },
                set: { time.wrappedValue = TimeOfDay.from($0) }
            ), displayedComponents: .hourAndMinute)
            .labelsHidden()
            .datePickerStyle(.stepperField)
            .frame(width: 110)
        }
    }

    // MARK: - Actions

    /// Hands the sidebar the current unsaved state, refreshed on every edit so the
    /// closures always act on the latest draft.
    private func publish() {
        // Assigned only when actually different: these are published properties, and
        // rewriting them on every keystroke would redraw the sidebar for nothing.
        if session.hasChanges != hasChanges { session.hasChanges = hasChanges }
        let saveable = draft.validationProblem == nil
        if session.canSave != saveable { session.canSave = saveable }
        if session.appName != draft.displayName { session.appName = draft.displayName }
        session.save = {
            guard draft.validationProblem == nil else { return }
            ruleStore.update(draft, previous: original)
        }
        session.discard = { draft = original }
    }

    private func refreshAutomation() {
        guard draft.closesEnabled, draft.closeMode == .graceful, !draft.bundleID.isEmpty else { return }
        automation = AutomationPermission.status(forBundleID: draft.bundleID)
    }

    private func runNow() {
        var messages: [String] = []
        for action in RuleAction.allCases {
            let wanted = action == .open ? draft.opensEnabled : draft.closesEnabled
            guard wanted else { continue }
            let result = LaunchdManager.runNow(rule: draft,
                                               action: action,
                                               skipCalendars: ruleStore.skipCalendarsForRule(draft))
            messages.append(result.succeeded
                ? "Triggered the \(action.rawValue) action."
                : "Could not trigger the \(action.rawValue) action: \(result.output)")
        }
        messages.append("Check Today ▸ Recent activity to see what happened.")
        testResult = messages.joined(separator: "\n")
    }
}

// MARK: - Small pieces

struct Card<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .kerning(0.6)
            content
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor))
                )
        }
    }
}

private struct WeekdayToggle: View {
    let day: Weekday
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(day.shortLabel)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 32, height: 32)
                .background(
                    Circle().fill(isOn ? Color.accentColor : Color(nsColor: .controlColor))
                )
                .foregroundStyle(isOn ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
        .help(day.fullLabel)
    }
}
