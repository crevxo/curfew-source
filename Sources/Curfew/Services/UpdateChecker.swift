import Foundation
import AppKit

/// A check-only, ask-first updater for an app that has no Sparkle framework and no
/// paid Apple Developer certificate to sign auto-updates with.
///
/// Curfew is distributed as a plain .zip on GitHub Releases. This asks GitHub once
/// per launch whether a newer tag exists and, if the user says yes, downloads,
/// verifies, and swaps the app bundle — but it never does any of that on its own.
/// A network hiccup or GitHub being down is not this app's problem to surface: the
/// check fails silently and the app opens exactly as if it were never asked.
enum UpdateChecker {

    struct Release {
        let version: String
        let zipURL: URL
    }

    // The public distribution repo, where zip releases are published — not
    // crevxo/curfew-source, which holds the source and has no releases.
    private static let repo = "crevxo/curfew"
    private static let apiURL = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!

    // MARK: - Checking

    /// Looks for a newer release and calls back on the main thread only if one
    /// exists. Every other outcome — offline, rate-limited, no releases published
    /// yet, a malformed response — resolves to nothing happening at all.
    static func checkForUpdate(completion: @escaping (Release) -> Void) {
        var request = URLRequest(url: apiURL)
        // GitHub's API refuses requests with no User-Agent at all.
        request.setValue("Curfew-Updater", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 8

        URLSession.shared.dataTask(with: request) { data, response, error in
            guard error == nil,
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let data,
                  let latest = try? JSONDecoder().decode(GitHubRelease.self, from: data),
                  let zipAsset = latest.assets.first(where: { $0.name.hasSuffix(".zip") }),
                  let zipURL = URL(string: zipAsset.browserDownloadURL),
                  let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                  isNewer(latest.tagName, than: currentVersion)
            else { return }

            DispatchQueue.main.async {
                completion(Release(version: latest.tagName, zipURL: zipURL))
            }
        }.resume()
    }

    /// Compares release tags like "v1.4" against a bundle version like "1.3.2",
    /// component by component, treating a missing component as zero so "v2" beats
    /// "1.9" and "1.3" does not falsely beat "1.3.0".
    static func isNewer(_ tag: String, than currentVersion: String) -> Bool {
        func components(_ raw: String) -> [Int] {
            var text = raw
            if text.first?.lowercased() == "v" { text.removeFirst() }
            return text.split(separator: ".").map { Int($0) ?? 0 }
        }
        let latest = components(tag)
        let current = components(currentVersion)
        for index in 0..<max(latest.count, current.count) {
            let a = index < latest.count ? latest[index] : 0
            let b = index < current.count ? current[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    private struct GitHubRelease: Decodable {
        let tagName: String
        let assets: [Asset]
        enum CodingKeys: String, CodingKey { case tagName = "tag_name", assets }
    }

    private struct Asset: Decodable {
        let name: String
        let browserDownloadURL: String
        enum CodingKeys: String, CodingKey { case name, browserDownloadURL = "browser_download_url" }
    }

    // MARK: - Presenting

    /// A small sheet on the frontmost window rather than a modal alert, so the
    /// prompt cannot block or delay anything else the app is doing. Shown at most
    /// once: the caller only invokes this from the completion handler above, which
    /// only ever fires once per launch.
    static func presentBanner(for release: Release, onUpdate: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = "A new version (\(release.version)) is available."
        alert.informativeText = "Curfew can download and install it now, or you can do this later from a fresh download."
        alert.addButton(withTitle: "Update")
        alert.addButton(withTitle: "Later")

        if let window = NSApp.windows.first(where: \.isVisible) {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { onUpdate() }
            }
        } else {
            // No window yet to hang a sheet off — still shown, just not attached.
            if alert.runModal() == .alertFirstButtonReturn { onUpdate() }
        }
    }

    // MARK: - Installing

    enum InstallError: LocalizedError {
        case downloadFailed
        case extractFailed
        case notAnApp
        case helperFailed

        var errorDescription: String? {
            switch self {
            case .downloadFailed: return "The update could not be downloaded."
            case .extractFailed:  return "The downloaded update could not be opened."
            case .notAnApp:       return "The downloaded file did not look like a valid app, so nothing was installed."
            case .helperFailed:    return "The update helper could not be started, so nothing was changed."
            }
        }
    }

    /// Downloads and verifies the release, then hands off to a short-lived helper
    /// script and quits. The running binary cannot overwrite the bundle it is
    /// executing from, so the actual file swap happens after this process is gone.
    static func downloadAndInstall(_ release: Release, onFailure: @escaping (Error) -> Void) {
        URLSession.shared.downloadTask(with: release.zipURL) { location, _, error in
            guard let location, error == nil else {
                return DispatchQueue.main.async { onFailure(InstallError.downloadFailed) }
            }

            let workDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("CurfewUpdate-\(UUID().uuidString)", isDirectory: true)
            let zipPath = workDir.appendingPathComponent("update.zip")
            let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)

            do {
                try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: location, to: zipPath)
                try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

                // ditto both extracts .zip files and is already relied on elsewhere
                // in this app, so no extra dependency is introduced.
                let unzip = Process()
                unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                unzip.arguments = ["-x", "-k", zipPath.path, extractDir.path]
                try unzip.run()
                unzip.waitUntilExit()
                guard unzip.terminationStatus == 0 else { throw InstallError.extractFailed }

                guard let newApp = verifiedApp(in: extractDir, expectedVersion: release.version) else {
                    throw InstallError.notAnApp
                }

                DispatchQueue.main.async {
                    do {
                        try relaunch(installing: newApp, cleaningUp: workDir)
                    } catch {
                        try? FileManager.default.removeItem(at: workDir)
                        onFailure(error)
                    }
                }
            } catch {
                try? FileManager.default.removeItem(at: workDir)
                DispatchQueue.main.async { onFailure(error) }
            }
        }.resume()
    }

    /// Finds the single .app in the extracted download and checks it is at least
    /// plausibly Curfew — same bundle identifier, and its declared executable
    /// actually exists — before anything is allowed to touch /Applications.
    private static func verifiedApp(in extractDir: URL, expectedVersion: String) -> URL? {
        let fm = FileManager.default
        let searchRoots = [extractDir] + ((try? fm.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil)) ?? [])

        let found: [URL] = searchRoots.flatMap { root -> [URL] in
            let entries = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            return entries.filter { $0.pathExtension == "app" }
        }
        guard found.count == 1, let appURL = found.first else { return nil }

        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String,
              bundleID == Bundle.main.bundleIdentifier,
              let executable = plist["CFBundleExecutable"] as? String,
              let version = plist["CFBundleShortVersionString"] as? String,
              normalizedVersion(version) == normalizedVersion(expectedVersion),
              fm.isExecutableFile(atPath: appURL.appendingPathComponent("Contents/MacOS/\(executable)").path)
        else { return nil }

        return appURL
    }

    /// Writes a small helper script that waits for this process to exit, swaps
    /// the app bundle, reopens it, and cleans up after itself — then launches that
    /// script as an independent process and quits.
    private static func normalizedVersion(_ raw: String) -> String {
        raw.lowercased().hasPrefix("v") ? String(raw.dropFirst()) : raw
    }

    private static func relaunch(installing newApp: URL, cleaningUp workDir: URL) throws {
        let currentApp = URL(fileURLWithPath: Bundle.main.bundlePath)
        let scriptURL = workDir.appendingPathComponent("finish_update.sh")
        let backupApp = currentApp.deletingLastPathComponent()
            .appendingPathComponent(".Curfew-update-backup-\(UUID().uuidString).app")

        let script = #"""
#!/bin/bash
# Generated once per update, deleted after it runs.
set -u
PID="$1"; NEW_APP="$2"; DEST_APP="$3"; WORK_DIR="$4"; BACKUP_APP="$5"

# Wait for Curfew to actually quit before touching its own bundle. Capped so a
# stray "Cancel" on the unsaved-changes prompt cannot leave this running forever.
for _ in $(seq 1 300); do
  kill -0 "$PID" 2>/dev/null || break
  sleep 1
done

# If termination was cancelled, leave the running app completely untouched.
if kill -0 "$PID" 2>/dev/null; then
  rm -rf "$WORK_DIR"
  exit 0
fi

if [ -d "$NEW_APP" ] && mv "$DEST_APP" "$BACKUP_APP"; then
  if /usr/bin/ditto "$NEW_APP" "$DEST_APP"; then
    rm -rf "$BACKUP_APP"
  else
    rm -rf "$DEST_APP"
    mv "$BACKUP_APP" "$DEST_APP"
  fi
  [ -d "$DEST_APP" ] && /usr/bin/open "$DEST_APP"
fi

rm -rf "$WORK_DIR"
rm -f "$0"
"""#

        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/bash")
            helper.arguments = [
                scriptURL.path,
                String(ProcessInfo.processInfo.processIdentifier),
                newApp.path,
                currentApp.path,
                workDir.path,
                backupApp.path
            ]
            try helper.run()   // deliberately not waited on: it must outlive this process
        } catch {
            throw InstallError.helperFailed
        }

        NSApp.terminate(nil)
    }
}
