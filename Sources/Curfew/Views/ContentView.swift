import SwiftUI
import AppKit

enum SidebarSelection: Hashable {
    case status
    case calendar
    case rule(UUID)
}

struct ContentView: View {
    @EnvironmentObject private var ruleStore: RuleStore
    @EnvironmentObject private var skipDayStore: SkipDayStore
    @EnvironmentObject private var catalog: AppCatalog
    @EnvironmentObject private var session: EditorSession

    @State private var selection: SidebarSelection? = .status
    @State private var confirmingDelete: Rule?
    @State private var addingApp = false
    @State private var pendingAction: (() -> Void)?
    @State private var resyncSpin: Double = 0
    @State private var justResynced = false

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 260, ideal: 290, max: 360)
        } detail: {
            // The enclosing VStack is load-bearing, however odd that looks. Handed a
            // view that swaps its whole content, NavigationSplitView's detail column
            // keeps drawing whichever screen it rendered first while the sidebar
            // highlight moves on without it. Given a container to hold instead, the
            // swap happens inside it and the pane tracks the selection properly.
            VStack(spacing: 0) {
                DetailPane(selection: selection,
                           rules: ruleStore.rules,
                           onDelete: { confirmingDelete = $0 })
            }
        }
        .onAppear { catalog.loadIfNeeded() }
        .confirmationDialog(session.canSave
                            ? "Save changes to \(session.appName)?"
                            : "Discard changes to \(session.appName)?",
                            isPresented: Binding(get: { pendingAction != nil },
                                                 set: { if !$0 { pendingAction = nil } }),
                            titleVisibility: .visible) {
            // Saving is only offered when the draft is actually valid — otherwise
            // the button would appear to work while silently changing nothing.
            if session.canSave {
                Button("Save") {
                    session.save()
                    runPending()
                }
            }
            Button("Discard", role: .destructive) {
                session.discard()
                runPending()
            }
            Button("Cancel", role: .cancel) { pendingAction = nil }
        } message: {
            Text(session.canSave
                 ? "Your changes will be lost if you don't save them."
                 : "This app is missing something it needs, so the changes can't be saved.")
        }
        .alert("Remove this app?",
               isPresented: Binding(get: { confirmingDelete != nil },
                                    set: { if !$0 { confirmingDelete = nil } })) {
            Button("Remove", role: .destructive) {
                if let rule = confirmingDelete {
                    ruleStore.delete(rule)
                    if selection == .rule(rule.id) { selection = .status }
                }
                confirmingDelete = nil
            }
            Button("Keep it", role: .cancel) { confirmingDelete = nil }
        } message: {
            Text("Its schedule will be removed from your Mac.")
        }
        .alert("Something went wrong",
               isPresented: Binding(get: { ruleStore.lastError != nil },
                                    set: { if !$0 { ruleStore.lastError = nil } })) {
            Button("OK") { ruleStore.lastError = nil }
        } message: {
            Text(ruleStore.lastError ?? "")
        }
    }

    /// Runs an action immediately, or holds it behind the unsaved-changes prompt
    /// when the editor currently has something pending.
    private func guarded(_ action: @escaping () -> Void) {
        if session.hasChanges { pendingAction = action } else { action() }
    }

    private func runPending() {
        pendingAction?()
        pendingAction = nil
    }

    /// Rebuilding is usually instant, which reads as nothing having happened. The
    /// spin and the brief label are there purely so the click feels answered.
    private func resync() {
        withAnimation(.easeInOut(duration: 0.6)) { resyncSpin += 360 }
        ruleStore.resyncAll()
        withAnimation(.easeIn(duration: 0.15)) { justResynced = true }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(.easeOut(duration: 0.4)) { justResynced = false }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        // Selection is routed through here rather than bound straight to the
        // state, so a move away from an edited app can be held back until the user
        // says what to do with the changes.
        List(selection: Binding(
            get: { selection },
            set: { newValue in
                guard newValue != selection else { return }
                guarded { selection = newValue }
            }
        )) {
            Section {
                Label("Today", systemImage: "sun.max")
                    .tag(SidebarSelection.status)
                Label("Skip Days", systemImage: "calendar")
                    .badge(skipDayStore.totalCount)
                    .tag(SidebarSelection.calendar)
            }

            Section("Apps") {
                if ruleStore.rules.isEmpty {
                    Text("No apps yet")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                        .padding(.vertical, 4)
                }
                ForEach(ruleStore.rules) { rule in
                    RuleRow(rule: rule)
                        .tag(SidebarSelection.rule(rule.id))
                        .contextMenu {
                            Button(rule.enabled ? "Pause" : "Resume") {
                                ruleStore.setEnabled(!rule.enabled, for: rule)
                            }
                            Divider()
                            Button("Remove…", role: .destructive) { confirmingDelete = rule }
                        }
                }
            }
        }
        .listStyle(.sidebar)
        // Presented from the sidebar rather than from the split view itself:
        // modifiers hung on a NavigationSplitView interfere with its columns.
        .sheet(isPresented: $addingApp) {
            AppPickerView { chosen in
                // Adding an app *is* the act of creating the schedule, so it starts
                // life already filled in and ready to save.
                var rule = Rule()
                rule.appPath = chosen.path
                rule.appName = chosen.name
                rule.bundleID = chosen.bundleID
                rule.name = chosen.name
                // A new app follows every calendar that exists today. Anything
                // added later is opt-in, so it cannot silently change this one.
                rule.skipCalendarIDs = Set(skipDayStore.calendars.map(\.id))
                ruleStore.add(rule)
                selection = .rule(rule.id)
            }
            .environmentObject(catalog)
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button {
                    guarded { addingApp = true }
                } label: {
                    Label("Add App", systemImage: "plus")
                }
                .buttonStyle(PressableButtonStyle())

                Spacer()

                if justResynced {
                    Text("Rebuilt")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                }

                Button {
                    resync()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .rotationEffect(.degrees(resyncSpin))
                }
                .buttonStyle(PressableButtonStyle())
                .help("Rebuild all schedules")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)
        }
    }

}

/// The right-hand pane.
///
/// This is a view in its own right rather than a `switch` written inline in the
/// split view's `detail:` closure. That distinction matters: given a bare
/// conditional, `NavigationSplitView` keeps showing whichever screen it rendered
/// first while the sidebar highlight moves on without it. A concrete view type
/// gives the column something stable to hold, and its body is then free to swap
/// what it draws.
private struct DetailPane: View {
    let selection: SidebarSelection?
    let rules: [Rule]
    let onDelete: (Rule) -> Void

    var body: some View {
        switch selection {
        case .status, .none:
            StatusView()
        case .calendar:
            SkipDaysView()
        case .rule(let id):
            if let rule = rules.first(where: { $0.id == id }) {
                RuleEditorView(rule: rule) { onDelete(rule) }
                    .id(rule.id)
            } else {
                ContentUnavailableView("Not found", systemImage: "questionmark.folder")
            }
        }
    }
}

private struct RuleRow: View {
    let rule: Rule

    var body: some View {
        HStack(spacing: 10) {
            AppIcon(path: rule.appPath, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.displayName)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Text(rule.appPath.isEmpty
                     ? "No app chosen yet"
                     : "\(rule.timeSummary) · \(rule.weekdaySummary)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if rule.appPath.isEmpty {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help("No app chosen")
            } else if !rule.enabled {
                Image(systemName: "pause.circle.fill")
                    .foregroundStyle(.secondary)
                    .help("Paused")
            }
        }
        .padding(.vertical, 3)
        .opacity(rule.enabled ? 1 : 0.55)
    }
}

/// Dims and shrinks slightly while held, so a click registers as a press rather
/// than as nothing happening.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.90 : 1)
            .opacity(configuration.isPressed ? 0.55 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct AppIcon: View {
    let path: String
    var size: CGFloat = 32

    var body: some View {
        Group {
            if !path.isEmpty, FileManager.default.fileExists(atPath: path) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                    .resizable()
            } else {
                Image(systemName: "app.dashed")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.tertiary)
                    .padding(2)
            }
        }
        .frame(width: size, height: size)
    }
}