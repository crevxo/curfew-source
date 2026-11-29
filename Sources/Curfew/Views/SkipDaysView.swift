import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// A parsed calendar file waiting to be confirmed and named.
private struct ImportSession: Identifiable {
    let id = UUID()
    var fileName: String
    var candidates: [CalendarCandidate]
    /// Set when re-importing over a calendar that already exists.
    var replacing: UUID?
    var suggestedName: String
}

struct SkipDaysView: View {
    @EnvironmentObject private var skipDayStore: SkipDayStore
    @EnvironmentObject private var ruleStore: RuleStore

    @State private var review: ImportSession?
    @State private var importError: String?
    @State private var expanded: Set<UUID> = []
    @State private var confirmingDelete: SkipCalendar?

    var body: some View {
        Group {
            if let session = review {
                ReviewList(session: session,
                           onCancel: { review = nil },
                           onSave: save)
            } else {
                overview
            }
        }
        .alert("Could not read that file",
               isPresented: Binding(get: { importError != nil },
                                    set: { if !$0 { importError = nil } })) {
            Button("OK") { importError = nil }
        } message: {
            Text(importError ?? "")
        }
        .confirmationDialog("Delete “\(confirmingDelete?.name ?? "")”?",
                            isPresented: Binding(get: { confirmingDelete != nil },
                                                 set: { if !$0 { confirmingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let calendar = confirmingDelete { skipDayStore.deleteCalendar(calendar.id) }
                confirmingDelete = nil
            }
            Button("Keep it", role: .cancel) { confirmingDelete = nil }
        } message: {
            Text(deleteWarning(for: confirmingDelete))
        }
    }

    /// Spells out what deleting a calendar actually costs, naming the apps that
    /// follow it and calling out any that would be left following nothing at all —
    /// which quietly means "never pause again".
    private func deleteWarning(for calendar: SkipCalendar?) -> String {
        guard let calendar else { return "" }
        let following = ruleStore.rules.filter { rule in
            skipDayStore.calendars(withIDs: rule.skipCalendarIDs).contains { $0.id == calendar.id }
        }
        guard !following.isEmpty else {
            return "No app follows this calendar, so nothing else changes."
        }

        let remaining = { (rule: Rule) -> Int in
            var ids = rule.skipCalendarIDs ?? Set(skipDayStore.calendars.map(\.id))
            ids.remove(calendar.id)
            return ids.count
        }
        let stranded = following.filter { remaining($0) == 0 }.map(\.displayName)
        let names = following.map(\.displayName).joined(separator: ", ")

        if stranded.isEmpty {
            return "\(names) will stop pausing on its \(calendar.dates.count) days."
        }
        return "\(names) will stop pausing on its \(calendar.dates.count) days. "
             + "\(stranded.joined(separator: ", ")) would then follow no calendar at all, "
             + "so \(stranded.count == 1 ? "it" : "they") would run on every day you have ticked, holidays included."
    }

    // MARK: - Overview

    private var overview: some View {
        Screen(title: "Skip Days", tint: .indigo) {
            HStack(spacing: 12) {
                Button {
                    pickFile(replacing: nil)
                } label: {
                    Label("Import Calendar…", systemImage: "square.and.arrow.down")
                        .padding(.horizontal, 4)
                }
                .glassButton(prominent: true)
                .controlSize(.large)

                Text(".ics or .pdf")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .help("Colour-coded wall-chart PDFs are read too: each day's meaning comes from its colour and the key at the bottom. Days off are picked out for you to confirm.")
            }

            if skipDayStore.calendars.isEmpty {
                Card("No calendars yet", systemImage: "calendar") {
                    Text("Import one to get started.")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(skipDayStore.calendars) { calendar in
                    calendarCard(calendar)
                }
            }
        }
    }

    private func calendarCard(_ calendar: SkipCalendar) -> some View {
        CalendarCard(calendar: calendar,
                     isExpanded: expanded.contains(calendar.id),
                     onToggleExpanded: {
                         if expanded.contains(calendar.id) { expanded.remove(calendar.id) }
                         else { expanded.insert(calendar.id) }
                     },
                     onReplace: { pickFile(replacing: calendar.id) },
                     onDelete: { confirmingDelete = calendar })
    }

    // MARK: - Importing

    private func pickFile(replacing: UUID?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a calendar file to import skip days from"

        var types: [UTType] = [.pdf]
        if let ics = UTType(filenameExtension: "ics") { types.append(ics) }
        panel.allowedContentTypes = types

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let parsed: [CalendarCandidate]
            if url.pathExtension.lowercased() == "pdf" {
                parsed = try PDFCalendarParser.parse(url: url)
            } else {
                parsed = try ICSParser.parse(url: url)
            }
            let suggested = replacing.flatMap { id in skipDayStore.calendars.first { $0.id == id }?.name }
                ?? url.deletingPathExtension().lastPathComponent
            review = ImportSession(fileName: url.lastPathComponent,
                                   candidates: parsed,
                                   replacing: replacing,
                                   suggestedName: suggested)
        } catch {
            importError = (error as? LocalizedError)?.errorDescription
                ?? "That file could not be read. If it is a PDF, try exporting the calendar as .ics instead."
        }
    }

    private func save(_ session: ImportSession, name: String) {
        let chosen = session.candidates.filter(\.include).map(\.date)
        if let existing = session.replacing {
            skipDayStore.replaceDates(of: existing, with: chosen, importedFrom: session.fileName)
            skipDayStore.rename(existing, to: name)
        } else {
            skipDayStore.addCalendar(named: name, dates: chosen, importedFrom: session.fileName)
        }
        review = nil
    }
}

// MARK: - Review

/// Nothing an importer finds is trusted straight into a calendar. Both the .ics and
/// .pdf paths land here first so the user can confirm, which is the only honest way
/// to handle a PDF that had to be guessed at.
private struct ReviewList: View {
    let session: ImportSession
    let onCancel: () -> Void
    let onSave: (ImportSession, String) -> Void

    @State private var candidates: [CalendarCandidate]
    @State private var name: String
    @State private var showOnlyUncertain = false

    init(session: ImportSession,
         onCancel: @escaping () -> Void,
         onSave: @escaping (ImportSession, String) -> Void) {
        self.session = session
        self.onCancel = onCancel
        self.onSave = onSave
        _candidates = State(initialValue: session.candidates)
        _name = State(initialValue: session.suggestedName)
    }

    private var selectedCount: Int { candidates.filter(\.include).count }
    private var uncertainCount: Int { candidates.filter(\.isUncertain).count }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Check what was found")
                    .font(.system(size: 22, weight: .semibold))
                Text("From \(session.fileName). Tick the days to skip.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Text("Calendar name")
                    TextField("Name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 200)
                }

                HStack(spacing: 10) {
                    Button("Tick all") { setAll(true) }
                    Button("Untick all") { setAll(false) }
                    if uncertainCount > 0 {
                        Toggle("Only unclear (\(uncertainCount))", isOn: $showOnlyUncertain)
                            .toggleStyle(.checkbox)
                    }
                    Spacer()
                }
                .font(.callout)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)

            Divider()

            List {
                ForEach($candidates) { $candidate in
                    if !showOnlyUncertain || candidate.isUncertain {
                        HStack(alignment: .top, spacing: 10) {
                            Toggle("", isOn: $candidate.include).labelsHidden()
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(dayFormatter.string(from: candidate.date)).fontWeight(.medium)
                                    if candidate.isUncertain {
                                        Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange)
                                    }
                                }
                                Text(candidate.title)
                                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                                if let note = candidate.uncertainty {
                                    Text(note).font(.caption).foregroundStyle(.orange)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .listStyle(.inset)

            Divider()

            HStack {
                Text("\(selectedCount) of \(candidates.count) ticked")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .glassButton()
                Button(session.replacing == nil ? "Create calendar" : "Replace calendar") {
                    var updated = session
                    updated.candidates = candidates
                    onSave(updated, name)
                }
                .keyboardShortcut(.defaultAction)
                .glassButton(prominent: true)
                .disabled(selectedCount == 0 || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(16)
        }
    }

    private func setAll(_ value: Bool) {
        for index in candidates.indices where !showOnlyUncertain || candidates[index].isUncertain {
            candidates[index].include = value
        }
    }

    private var dayFormatter: DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "EEE, MMM d, yyyy"
        return f
    }
}

// MARK: - One calendar

/// A single calendar's card.
///
/// Its own view rather than a helper on the parent so the name field and the date
/// picker each hold their own state. Sharing one `@State` across every card meant
/// picking a date in one moved it in all of them.
private struct CalendarCard: View {
    @EnvironmentObject private var skipDayStore: SkipDayStore
    @EnvironmentObject private var ruleStore: RuleStore

    let calendar: SkipCalendar
    let isExpanded: Bool
    let onToggleExpanded: () -> Void
    let onReplace: () -> Void
    let onDelete: () -> Void

    /// Edited locally and pushed to the store on commit. Writing on every
    /// keystroke rebuilt every launchd job once per character typed.
    @State private var draftName: String
    @State private var manualDate = Date()
    @State private var choosingApps = false

    init(calendar: SkipCalendar,
         isExpanded: Bool,
         onToggleExpanded: @escaping () -> Void,
         onReplace: @escaping () -> Void,
         onDelete: @escaping () -> Void) {
        self.calendar = calendar
        self.isExpanded = isExpanded
        self.onToggleExpanded = onToggleExpanded
        self.onReplace = onReplace
        self.onDelete = onDelete
        _draftName = State(initialValue: calendar.name)
    }

    private static let longFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEEE, MMMM d, yyyy"
        return f
    }()

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "calendar")
                        .font(.headline)
                        .foregroundStyle(.tint)
                        .frame(width: 20)
                    TextField("Name", text: $draftName)
                        .textFieldStyle(.plain)
                        .font(.headline)
                        .onSubmit { commitName() }
                        .onChange(of: calendar.name) { _, latest in draftName = latest }

                    Menu {
                        Button("Replace from File…", action: onReplace)
                        Divider()
                        Button("Delete Calendar…", role: .destructive, action: onDelete)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("More")
                }

                HStack(spacing: 6) {
                    Text("\(calendar.dates.count) \(calendar.dates.count == 1 ? "day" : "days")")
                        .fontWeight(.medium)
                    Text("·").foregroundStyle(.tertiary)
                    Text(calendar.coverage)
                        .foregroundStyle(.secondary)
                    if let from = calendar.importedFrom {
                        Text("·").foregroundStyle(.tertiary)
                        Text(from)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                .font(.callout)

                HStack(spacing: 10) {
                    Button(isExpanded ? "Hide Days" : "Show Days", action: onToggleExpanded)
                        .glassButton()
                    Button(appsLabel) { choosingApps = true }
                        .glassButton()
                        .popover(isPresented: $choosingApps, arrowEdge: .bottom) { appChooser }
                    Spacer()
                    DatePicker("Add a day", selection: $manualDate, displayedComponents: .date)
                        .fixedSize()
                    Button("Add") { skipDayStore.addDates([manualDate], to: calendar.id) }
                        .glassButton()
                }
                .font(.callout)

                if isExpanded {
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(calendar.sortedDates.enumerated()), id: \.element) { index, date in
                            if index > 0 { Divider() }
                            HStack {
                                Text(Self.longFormatter.string(from: date))
                                Spacer()
                                Button {
                                    skipDayStore.remove(date: date, from: calendar.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Remove this day")
                            }
                            .padding(.vertical, 6)
                        }
                    }
                }
            }
            .animation(.snappy, value: isExpanded)
        }
        // Commit whatever is in the field when the card goes away, so a rename
        // typed but never submitted is not silently lost.
        .onDisappear { commitName() }
    }

    // MARK: - Apps

    /// Whether a rule pauses on this calendar. `nil` on the rule means it follows
    /// every calendar, this one included.
    private func follows(_ rule: Rule) -> Bool {
        rule.skipCalendarIDs?.contains(calendar.id) ?? true
    }

    private func set(_ on: Bool, for rule: Rule) {
        guard follows(rule) != on else { return }
        var updated = rule
        var ids = rule.skipCalendarIDs ?? Set(skipDayStore.calendars.map(\.id))
        if on { ids.insert(calendar.id) } else { ids.remove(calendar.id) }
        updated.skipCalendarIDs = ids
        ruleStore.update(updated, previous: rule)
    }

    private var appsLabel: String {
        let rules = ruleStore.rules
        let count = rules.filter(follows).count
        if rules.isEmpty || count == 0 { return "Apply to…" }
        if count == rules.count { return "Applies to all apps" }
        return "Applies to \(count) of \(rules.count) apps"
    }

    private var appChooser: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Apply to")
                .font(.headline)
            if ruleStore.rules.isEmpty {
                Text("No apps yet.")
                    .foregroundStyle(.secondary)
            } else {
                Toggle("All apps", isOn: Binding(
                    get: { ruleStore.rules.allSatisfy(follows) },
                    set: { on in for rule in ruleStore.rules { set(on, for: rule) } }
                ))
                .fontWeight(.medium)
                Divider()
                ForEach(ruleStore.rules) { rule in
                    Toggle(isOn: Binding(get: { follows(rule) },
                                         set: { set($0, for: rule) })) {
                        HStack(spacing: 8) {
                            AppIcon(path: rule.appPath, size: 18)
                            Text(rule.displayName)
                        }
                    }
                }
            }
        }
        .toggleStyle(.checkbox)
        .padding(16)
        .frame(minWidth: 220, alignment: .leading)
    }

    private func commitName() {
        skipDayStore.rename(calendar.id, to: draftName)
    }
}
