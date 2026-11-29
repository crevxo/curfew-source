import SwiftUI

struct AppPickerView: View {
    @EnvironmentObject private var catalog: AppCatalog
    @Environment(\.dismiss) private var dismiss

    let onPick: (InstalledApp) -> Void

    @State private var query = ""
    @State private var selection: InstalledApp.ID?

    private var results: [InstalledApp] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return catalog.apps }
        return catalog.apps.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search your apps", text: $query)
                    .textFieldStyle(.plain)
                if catalog.isLoading { ProgressView().controlSize(.small) }
            }
            .padding(12)

            Divider()

            List(selection: $selection) {
                ForEach(results) { app in
                    HStack(spacing: 10) {
                        AppIcon(path: app.path, size: 24)
                        Text(app.name)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .tag(app.id)
                    .onTapGesture(count: 2) { choose(app) }
                }
            }
            .listStyle(.inset)

            Divider()

            HStack {
                Button("Rescan") { catalog.reload() }
                    .buttonStyle(.link)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Choose") {
                    if let app = results.first(where: { $0.id == selection }) { choose(app) }
                }
                .keyboardShortcut(.defaultAction)
                .glassButton(prominent: true)
                .disabled(selection == nil)
            }
            .padding(12)
        }
        .frame(width: 420, height: 460)
        .onAppear { catalog.loadIfNeeded() }
    }

    private func choose(_ app: InstalledApp) {
        onPick(app)
        dismiss()
    }
}
