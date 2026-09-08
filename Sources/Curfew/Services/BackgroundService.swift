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

    private static let byBundleID: [String: BackgroundService] = [
        "net.mullvad.vpn": BackgroundService(
            key: "mullvad",
            toggleLabel: "Also disconnect the VPN",
            explanation: """
                Quitting Mullvad only closes its window. The VPN itself keeps running \
                in the background, and once the window is gone there is no menu bar \
                icon left to show it. This disconnects it too, the same as pressing \
                Disconnect before quitting.
                """
        )
    ]

    /// The service belonging to an app, if Curfew knows about one.
    static func forBundleID(_ bundleID: String) -> BackgroundService? {
        byBundleID[bundleID]
    }
}
