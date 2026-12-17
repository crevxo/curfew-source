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
    @State private var showingMore = false
    @State private var showingFocusSchedules = false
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
            VStack(alignment: .leading, spacing: 18) {
                header
                // The set times are the schedule; following a Focus is an optional
                // extra, so it comes after everything the times depend on.
                scheduleSection
                if draft.closesEnabled || draft.followsFocus { closingSection }
                calendarsSection
                focusSection
                moreSection
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
            .toggleStyle(RowSwitchToggleStyle())
            .animation(.snappy, value: draft.closesEnabled)
            .animation(.snappy, value: draft.followsFocus)
            .animation(.snappy, value: showingMore)
        }
        .background { PaneBackground() }
        .safeAreaInset(edge: .bottom) { saveBar }
        .onAppear { publish(); refreshAutomation() }
        .onChange(of: draft.bundleID) { _, _ in refreshAutomation() }
        .onChange(of: draft.closeMode) { _, _ in refreshAutomation() }
        .onChange(of: draft.followsFocus) { _, _ in refreshAutomation() }
        .onChange(of: draft.closesEnabled) { _, _ in refreshAutomation() }
        .onChange(of: draft) { _, _ in publish() }
        // Saving does not touch the draft, it moves the saved copy underneath it,
        // so the pending state has to be recalculated from that side too.
        .onChange(of: original) { _, _ in publish() }
        // The sidebar switch changes the saved copy directly. Follow it, unless
        // the switch here has already been changed and not saved.
        .onChange(of: original.enabled) { old, new in
            if draft.enabled == old { draft.enabled = new }
        }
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
        .sheet(isPresented: $showingFocusSchedules) {
            FocusSchedulePicker(appName: appLabel, action: draft.focusAction) { schedule, action in
                apply(schedule, action)
            }
        }
        .alert("Test run", isPresented: Binding(get: { testResult != nil },
                                                set: { if !$0 { testResult = nil } })) {
            Button("OK") { testResult = nil }
        } message: {
            Text(testResult ?? "")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 16) {
            AppIcon(path: draft.appPath, size: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text(draft.appName.isEmpty ? "Choose an app" : draft.appName)
                    .font(.largeTitle.weight(.bold))
                    .lineLimit(1)
                Button(draft.appPath.isEmpty ? "Choose app…" : "Change app…") {
                    showingAppPicker = true
                }
                .buttonStyle(.link)
                .font(.callout)
            }
            Spacer(minLength: 12)
            Toggle("Active", isOn: $draft.enabled)
                .toggleStyle(.switch)
                .fixedSize()
                .help(draft.enabled ? "Turn off to pause this app's schedule" : "Turn on to resume this app's schedule")
        }
        .padding(.bottom, 4)
    }

    // MARK: - Schedule

    /// Days and times together, because together they are the schedule.
    private var scheduleSection: some View {
        Card("Schedule", systemImage: "calendar.badge.clock") {
            VStack(alignment: .leading, spacing: 14) {
                GlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(Weekday.allCases) { day in
                            WeekdayToggle(day: day, isOn: draft.weekdays.contains(day)) {
                                if draft.weekdays.contains(day) {
                                    draft.weekdays.remove(day)
                                } else {
                                    draft.weekdays.insert(day)
                                }
                            }
                        }
                        Spacer(minLength: 8)
                        Menu("Presets") {
                            Button("Weekdays") { draft.weekdays = Weekday.workWeek }
                            Button("Every day") { draft.weekdays = Set(Weekday.allCases) }
                            Button("Weekends") { draft.weekdays = Set(Weekday.allCases).subtracting(Weekday.workWeek) }
                            Divider()
                            Button("Copy from a Focus…") { showingFocusSchedules = true }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }

                Divider()

                timeRow(title: "Open at",
                        icon: "sunrise.fill",
                        isOn: $draft.opensEnabled,
                        time: $draft.openTime)
                if draft.opensEnabled, let label = draft.backgroundService?.startLabel {
                    Toggle(label, isOn: $draft.startBackgroundServiceOnOpen)
                        .padding(.leading, 32)
                }
                timeRow(title: "Close at",
                        icon: "moon.fill",
                        isOn: $draft.closesEnabled,
                        time: $draft.closeTime)
            }
        }
    }

    private func timeRow(title: String,
                         icon: String,
                         isOn: Binding<Bool>,
                         time: Binding<TimeOfDay>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(isOn.wrappedValue ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .frame(width: 22)
            Text(title)
            Spacer()
            DatePicker("", selection: Binding(
                get: { time.wrappedValue.asDate() },
                set: { time.wrappedValue = TimeOfDay.from($0) }
            ), displayedComponents: .hourAndMinute)
            .labelsHidden()
            .datePickerStyle(.stepperField)
            .frame(width: 110)
            .disabled(!isOn.wrappedValue)
            .opacity(isOn.wrappedValue ? 1 : 0.4)
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }

    /// When keep-closed stops, for the cases with no picker, matching
    /// CatchUpRunner: the open time if it comes later the same day, else 6:00 AM
    /// the next morning after an evening close.
    private var keepClosedEnd: String {
        let open = draft.openTime.hour * 60 + draft.openTime.minute
        let close = draft.closeTime.hour * 60 + draft.closeTime.minute
        if draft.opensEnabled && open > close { return "\(draft.openTime.display), when it opens" }
        return "6:00 AM the next morning"
    }

    private var keepClosedEndIsBeforeClose: Bool {
        guard draft.needsKeepClosedEnd else { return false }
        let end = draft.keepClosedEnd
        return end.hour * 60 + end.minute <= draft.closeTime.hour * 60 + draft.closeTime.minute
    }

    private var keepClosedCaption: String {
        if keepClosedEndIsBeforeClose {
            return "Pick a time after \(draft.closeTime.display)."
        }
        return "If \(appLabel) is opened after \(draft.closeTime.display), it's quit again."
    }

    // MARK: - Focus

    private var appLabel: String { draft.appName.isEmpty ? "the app" : draft.appName }

    /// Follows a Focus live through Curfew's Focus Filter.
    private var focusSection: some View {
        Card("Focus", systemImage: "moon") {
            VStack(alignment: .leading, spacing: 14) {
                Toggle("Follow a Focus", isOn: $draft.followsFocus)

                if draft.followsFocus {
                    HStack {
                        Text("When the Focus turns on")
                        Spacer()
                        Picker("When the Focus turns on", selection: $draft.focusAction) {
                            Text("Open \(appLabel)").tag(FocusAction.openDuringFocus)
                            Text("Close \(appLabel)").tag(FocusAction.closeDuringFocus)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }

                    Text(draft.focusAction == .closeDuringFocus
                         ? "\(appLabel) reopens when the Focus turns off."
                         : "\(appLabel) closes when the Focus turns off.")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    Divider()

                    HStack(spacing: 10) {
                        Text("In Focus settings, open your Focus, add Curfew under Focus Filters, and turn on Use Curfew.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Open Settings") {
                            NSWorkspace.shared.open(FocusSchedules.focusSettings)
                        }
                        .glassButton()
                    }
                }
            }
        }
    }

    /// Copies a Focus window into the open and close times, the right way round
    /// for what this app does while the Focus is on.
    private func apply(_ schedule: FocusSchedule, _ action: FocusAction) {
        switch action {
        case .closeDuringFocus:
            draft.closeTime = schedule.start
            draft.openTime = schedule.end
        case .openDuringFocus:
            draft.openTime = schedule.start
            draft.closeTime = schedule.end
        }
        draft.opensEnabled = true
        draft.closesEnabled = true
        draft.weekdays = schedule.weekdays
    }

    // MARK: - Closing

    private var closingSection: some View {
        Card("When it closes", systemImage: "xmark.app") {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("How to quit")
                    Spacer()
                    Picker("How to quit", selection: $draft.closeMode) {
                        ForEach(CloseMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help(draft.closeMode.explanation)
                }

                if draft.closeMode == .graceful { automationRow }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Keep it closed", isOn: $draft.keepClosed)
                        .help("If \(appLabel) is opened again, Curfew quits it within a minute.")
                    if draft.keepClosed {
                        HStack {
                            Text("Until")
                                .foregroundStyle(.secondary)
                            Spacer()
                            if draft.needsKeepClosedEnd {
                                DatePicker("Until", selection: Binding(
                                    get: { draft.keepClosedEnd.asDate() },
                                    set: { draft.keepClosedUntil = TimeOfDay.from($0) }
                                ), displayedComponents: .hourAndMinute)
                                .labelsHidden()
                                .datePickerStyle(.stepperField)
                                .frame(width: 110)
                            } else {
                                Text(keepClosedEnd)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.leading, 16)
                        Text(keepClosedCaption)
                            .font(.callout)
                            .foregroundStyle(keepClosedEndIsBeforeClose ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                            .padding(.leading, 16)
                    }
                }

                Toggle("Remove from Dock", isOn: $draft.removeFromDockOnClose)
                    .help("Opening the app again puts it back by itself.")

                backgroundServiceRow
            }
        }
    }

    /// Shown only for the apps that actually have a second half to shut down, with
    /// the reason spelled out: the whole problem with this one is that there is
    /// nothing on screen to tell you the app is still running.
    @ViewBuilder
    private var backgroundServiceRow: some View {
        if let service = draft.backgroundService {
            Toggle(service.toggleLabel, isOn: $draft.stopBackgroundServiceOnClose)
                .help(service.explanation)
        } else if let installed = InstalledService.forApp(bundleID: draft.bundleID,
                                                          appPath: draft.appPath) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(.orange)
                Text(installed.runsAsRoot
                     ? "\(draft.appName) leaves a helper running (\(installed.label)). Stopping it needs an administrator password."
                     : "\(draft.appName) leaves a helper running (\(installed.label)). Curfew stops it too.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
    }

    /// Quitting politely is the one thing here that needs the user's permission.
    /// Force quit does not, so this only appears when it is actually relevant.
    @ViewBuilder
    private var automationRow: some View {
        // Nothing to show once permission is granted.
        if !automation.isUsable {
            HStack(spacing: 10) {
                Text(automation == .targetNotRunning
                     ? "Open \(draft.appName) to grant permission."
                     : "Needs permission to quit \(draft.appName.isEmpty ? "this app" : draft.appName).")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Allow…") {
                    automation = AutomationPermission.request(forBundleID: draft.bundleID)
                }
                .glassButton()
                .disabled(automation == .targetNotRunning)
            }
            .help("Without it Curfew still closes the app cleanly, it just can't use the Command-Q route.")
        }
    }

    // MARK: - Skip days

    /// Which calendars pause this app. Nothing is ticked implicitly: an entry that
    /// predates calendars follows all of them until the user says otherwise, and
    /// touching any box here makes the choice explicit from then on.
    private var calendarsSection: some View {
        Card("Skip days", systemImage: "beach.umbrella") {
            VStack(alignment: .leading, spacing: 14) {
                if skipDayStore.calendars.isEmpty {
                    Text("No calendars yet. Import one under Skip Days.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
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
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if (draft.skipCalendarIDs ?? Set(skipDayStore.calendars.map(\.id))).isEmpty {
                        Label("Never pauses, holidays included", systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    // MARK: - More

    /// Things most people never need, folded away until asked for.
    private var moreSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                showingMore.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(showingMore ? 90 : 0))
                        .font(.caption.weight(.bold))
                    Text("More options")
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showingMore {
                Card {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("Skip missed actions after")
                            Spacer()
                            Picker("Skip missed actions after", selection: Binding(
                                get: { draft.skipIfLate ? draft.latenessWindowMinutes : 0 },
                                set: { minutes in
                                    draft.skipIfLate = minutes > 0
                                    if minutes > 0 { draft.latenessWindowMinutes = minutes }
                                }
                            )) {
                                Text("30 minutes").tag(30)
                                Text("1 hour").tag(60)
                                Text("2 hours").tag(120)
                                Text("4 hours").tag(240)
                                Divider()
                                Text("Never").tag(0)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                        .help("macOS runs a missed schedule as soon as the Mac wakes. With this on, anything later than the limit is dropped instead.")

                        Divider()

                        HStack(spacing: 10) {
                            Button {
                                runNow()
                            } label: {
                                Label("Test Now", systemImage: "play.fill")
                            }
                            .glassButton()
                            .disabled(hasChanges || draft.validationProblem != nil)
                            .help("Runs this app's actions right away, exactly as the schedule would.")
                            if hasChanges {
                                Text("Save first")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive, action: onDelete) {
                                Label("Remove App", systemImage: "trash")
                            }
                            .glassButton()
                            .tint(.red)
                        }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    // MARK: - Save bar

    /// Appears only while there is something to save or fix, so a saved app shows
    /// no buttons at all.
    @ViewBuilder
    private var saveBar: some View {
        let problem = draft.validationProblem
        if hasChanges || problem != nil {
            HStack(spacing: 12) {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else {
                    Label("Unsaved changes", systemImage: "pencil.circle.fill")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button("Revert") { draft = original }
                    .glassButton()
                    .disabled(!hasChanges)
                Button("Save") { ruleStore.update(draft, previous: original) }
                    .glassButton(prominent: true)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!hasChanges || problem != nil)
            }
            .font(.callout)
            .padding(.leading, 18)
            .padding(.trailing, 10)
            .padding(.vertical, 10)
            .glassPanel(cornerRadius: 26)
            .frame(maxWidth: 620)
            .padding(.horizontal, 28)
            .padding(.bottom, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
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
        guard draft.closesEnabled || draft.followsFocus,
              draft.closeMode == .graceful, !draft.bundleID.isEmpty else { return }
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
        messages.append("See Today ▸ Recent activity for what happened.")
        testResult = messages.joined(separator: "\n")
    }
}

// MARK: - Small pieces

/// Lists the schedules set on the user's Focus modes.
private struct FocusSchedulePicker: View {
    @Environment(\.dismiss) private var dismiss

    let appName: String
    let onPick: (FocusSchedule, FocusAction) -> Void

    @State private var action: FocusAction
    @State private var result: Result<[FocusSchedule], FocusSchedules.Failure>?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Copy from a Focus")
                    .font(.title2.weight(.semibold))
                HStack {
                    Text("During the Focus")
                    Spacer()
                    Picker("During the Focus", selection: $action) {
                        Text("Open \(appName)").tag(FocusAction.openDuringFocus)
                        Text("Close \(appName)").tag(FocusAction.closeDuringFocus)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            .padding(20)

            Divider()

            Group {
                switch result {
                case .none:
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failure(.noAccess):
                    noAccess
                case .failure(.unreadable):
                    message("Couldn't read your Focus settings.")
                case .success(let schedules) where schedules.isEmpty:
                    message("None of your Focus modes has a schedule.")
                case .success(let schedules):
                    List(schedules) { schedule in
                        Button {
                            onPick(schedule, action)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(schedule.focusName).fontWeight(.medium)
                                        if !schedule.isEnabled {
                                            Text("Schedule off")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(schedule.summary)
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(action == .closeDuringFocus
                                     ? "Closes \(schedule.start.display)"
                                     : "Opens \(schedule.start.display)")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.inset)
                }
            }
            .frame(maxHeight: .infinity)

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .glassButton()
            }
            .padding(14)
        }
        .frame(width: 440, height: 380)
        .onAppear(perform: reload)
    }

    init(appName: String, action: FocusAction, onPick: @escaping (FocusSchedule, FocusAction) -> Void) {
        self.appName = appName
        self.onPick = onPick
        _action = State(initialValue: action)
    }

    private var noAccess: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Curfew needs Full Disk Access to read Focus schedules.")
                .fontWeight(.medium)
            Text("Turn on Curfew in Privacy & Security > Full Disk Access, then try again.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Settings") { NSWorkspace.shared.open(FocusSchedules.fullDiskAccessSettings) }
                    .glassButton(prominent: true)
                Button("Try Again", action: reload)
                    .glassButton()
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func reload() {
        result = FocusSchedules.load()
    }
}

/// Label on the left, switch at the right edge, so every setting lines up.
private struct RowSwitchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 12)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
                .labelsHidden()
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
                .frame(width: 34, height: 34)
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .modifier(DayChipBackground(isOn: isOn))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(day.fullLabel)
        .accessibilityLabel(day.fullLabel)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct DayChipBackground: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(isOn ? .regular.tint(.accentColor).interactive() : .regular.interactive(),
                                in: .circle)
        } else {
            content.background(
                Circle().fill(isOn ? Color.accentColor : Color(nsColor: .controlColor))
            )
        }
    }
}
