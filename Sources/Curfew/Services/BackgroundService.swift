import Foundation

/// Some apps are only half of themselves. Quitting the window leaves a privileged
/// background service running and still doing its job, so Curfew reports the app as
/// closed while the part that matters carries on — Mullvad's VPN stays connected
/// with no menu bar icon left to say so.
///
/// An entry here names the extra shutoff step the close job should take. The wrapper
/// script matches on `key` and holds the commands itself rather than being handed a
/// command to run, so nothing from this table is ever interpolated into a shell.
struct BackgroundService {
    /// Matched by the wrapper script. Must stay in sync with the cases it handles.
    let key: String
    let toggleLabel: String
    let explanation: String
    /// Set when the wrapper can also turn the service on after opening the app.
    var startLabel: String? = nil

    private static let byBundleID: [String: BackgroundService] = [
        "net.mullvad.vpn": BackgroundService(
            key: "mullvad",
            toggleLabel: "Also disconnect the VPN",
            explanation: """
                Quitting Mullvad only closes its window. The VPN itself keeps running \
                in the background, and once the window is gone there is no menu bar \
                icon left to show it. This disconnects it too, the same as pressing \
                Disconnect before quitting.
                """,
            startLabel: "Also connect the VPN"
        )
    ]

    /// The service belonging to an app, if Curfew knows how to switch one off.
    static func forBundleID(_ bundleID: String) -> BackgroundService? {
        byBundleID[bundleID]
    }
}

/// A background service found on this Mac that belongs to some app, whether or not
/// Curfew knows how to stop it.
///
/// Knowing an app has one is worth something on its own. Curfew cannot switch off a
/// service it has not been taught, but it can stop claiming the app was closed and
/// say plainly what is still running — which is the part that actually goes wrong.
struct InstalledService {
    let label: String
    /// The binary launchd runs, used to spot the process after a close.
    let programPath: String
    /// System daemons run as root, which puts them beyond anything Curfew can do
    /// without an administrator password.
    let runsAsRoot: Bool

    /// Read once. These files only change when software is installed.
    private static let all: [(service: InstalledService, bundleIDs: [String])] = {
        let fm = FileManager.default
        let roots: [(URL, Bool)] = [
            (URL(fileURLWithPath: "/Library/LaunchDaemons"), true),
            (URL(fileURLWithPath: "/Library/LaunchAgents"), false),
            (fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents"), false)
        ]

        var found: [(InstalledService, [String])] = []
        for (root, isDaemon) in roots {
            let entries = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            for url in entries where url.pathExtension == "plist" {
                guard let data = try? Data(contentsOf: url),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                        as? [String: Any],
                      let label = plist["Label"] as? String,
                      // Apple's own services are not what this is looking for and
                      // there are hundreds of them.
                      !label.hasPrefix("com.apple.")
                else { continue }

                let program = (plist["Program"] as? String)
                    ?? (plist["ProgramArguments"] as? [String])?.first
                    ?? ""

                // launchd lets a service name the app it belongs to, which is the
                // most direct link there is. Both spellings appear in the wild.
                var bundleIDs: [String] = []
                if let one = plist["AssociatedBundleIdentifiers"] as? String { bundleIDs = [one] }
                if let many = plist["AssociatedBundleIdentifiers"] as? [String] { bundleIDs = many }

                found.append((InstalledService(label: label,
                                               programPath: program,
                                               runsAsRoot: isDaemon),
                              bundleIDs))
            }
        }
        return found
    }()

    /// The service belonging to this app, found either by the link launchd records
    /// or by the service's binary living inside the app itself.
    static func forApp(bundleID: String, appPath: String) -> InstalledService? {
        all.first { entry in
            if !bundleID.isEmpty, entry.bundleIDs.contains(bundleID) { return true }
            if !appPath.isEmpty, entry.service.programPath.hasPrefix(appPath + "/") { return true }
            return false
        }?.service
    }
}
