import Foundation

struct InstalledApp: Identifiable, Hashable {
    var id: String { path }
    var name: String
    var path: String
    var bundleID: String
}

enum AppScanner {

    private static let searchRoots: [URL] = {
        var roots: [URL] = [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/Applications/Utilities"),
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/System/Applications/Utilities")
        ]
        roots.append(FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true))
        return roots
    }()

    /// Reads the installed apps off disk. Called on a background queue because it
    /// touches a few hundred bundles.
    static func scan() -> [InstalledApp] {
        let fm = FileManager.default
        var found: [String: InstalledApp] = [:]

        for root in searchRoots {
            guard let entries = fm.enumerator(at: root,
                                              includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            while let entry = entries.nextObject() as? URL {
                guard entry.pathExtension.lowercased() == "app" else { continue }
                guard let bundle = Bundle(url: entry) else { continue }
                let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? entry.deletingPathExtension().lastPathComponent
                let bundleID = bundle.bundleIdentifier ?? ""
                found[entry.path] = InstalledApp(name: name, path: entry.path, bundleID: bundleID)
                entries.skipDescendants()
            }
        }

        return found.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

@MainActor
final class AppCatalog: ObservableObject {
    @Published private(set) var apps: [InstalledApp] = []
    @Published private(set) var isLoading = false

    func loadIfNeeded() {
        guard apps.isEmpty, !isLoading else { return }
        reload()
    }

    func reload() {
        isLoading = true
        Task.detached(priority: .userInitiated) {
            let scanned = AppScanner.scan()
            await MainActor.run {
                self.apps = scanned
                self.isLoading = false
            }
        }
    }
}
