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
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Skip Days")
                        .font(.system(size: 26, weight: .semibold))
                    Text("Days when apps are left alone. Each app picks the calendars it follows.")
                        .foregroundStyle(.secondary)
                }

                Card("Import") {
                    VStack(alignment: .leading, spacing: 12) {
                        Button {
                            pickFile(replacing: nil)
                        } label: {
                            Label("Choose a calendar file…", systemImage: "square.and.arrow.down")
                        }
                        .controlSize(.large)

                        Text("Supports .ics and .pdf calendars.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("Colour-coded wall-chart PDFs are read too: each day's meaning comes from its colour and the key at the bottom. Days off are picked out for you to confirm.")
                    }
                }

                if skipDayStore.calendars.isEmpty {
                    Card("Calendars") {
                        Text("No calendars yet.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(skipDayStore.calendars) { calendar in
                        calendarCard(calendar)
                    }
                }
            }
            .padding(26)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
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
                Button(session.replacing == nil ? "Create calendar" : "Replace calendar") {
                    var updated = session
                    updated.candidates = candidates
                    onSave(updated, name)
                }
                .keyboardShortcut(.defaultAction)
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

    let calendar: SkipCalendar
    let isExpanded: Bool
    let onToggleExpanded: () -> Void
    let onReplace: () -> Void
    let onDelete: () -> Void

    /// Edited locally and pushed to the store on commit. Writing on every
    /// keystroke rebuilt every launchd job once per character typed.
    @State private var draftName: String
    @State private var manualDate = Date()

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
        Card(calendar.name) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 26) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(calendar.dates.count)").font(.system(size: 28, weight: .semibold))
                        Text(calendar.dates.count == 1 ? "day" : "days")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Divider().frame(height: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Covers").font(.caption).foregroundStyle(.secondary)
                        Text(calendar.coverage).font(.body.weight(.medium))
                        if let from = calendar.importedFrom {
                            Text("from \(from)")
                                .font(.caption).foregroundStyle(.tertiary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer()
                }

                HStack(spacing: 10) {
                    TextField("Name", text: $draftName)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 180)
                        .onSubmit { commitName() }
                        .onChange(of: calendar.name) { _, latest in draftName = latest }

                    Button("Replace…", action: onReplace)
                    Button(isExpanded ? "Hide days" : "Show days", action: onToggleExpanded)
                    Spacer()
                    Button("Delete", role: .destructive, action: onDelete)
                }
                .font(.callout)

                HStack(spacing: 10) {
                    DatePicker("", selection: $manualDate, displayedComponents: .date)
                        .labelsHidden()
                    Button("Add") { skipDayStore.addDates([manualDate], to: calendar.id) }
                    Spacer()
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
                            .padding(.vertical, 5)
                        }
                    }
                }
            }
        }
        // Commit whatever is in the field when the card goes away, so a rename
        // typed but never submitted is not silently lost.
        .onDisappear { commitName() }
    }

    private func commitName() {
        skipDayStore.rename(calendar.id, to: draftName)
    }
}
