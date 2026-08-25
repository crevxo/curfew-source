import Foundation
import AppKit

/// macOS Automation (Apple Events) access — the one permission Curfew needs.
///
/// It is required only to close an app the polite way, the equivalent of pressing
/// Command-Q. Everything else Curfew does needs no permission at all: opening apps,
/// force quitting, editing the Dock, and writing its own schedules.
///
/// Permission is granted per *pair* of apps — this sender, that target — so the
/// grant only means anything if the process asking is the same one that later sends
/// the event. That is why the quit is performed by Curfew itself rather than by a
/// shell tool: what the app checks here is exactly what it will use.
enum AutomationPermission {

    enum Status: Equatable {
        case granted
        case denied
        case notAsked
        /// macOS cannot answer for an app that is not running.
        case targetNotRunning
        case unknown(OSStatus)

        var isUsable: Bool { self == .granted }

        var label: String {
            switch self {
            case .granted:          return "Allowed"
            case .denied:           return "Not allowed"
            case .notAsked:         return "Not asked yet"
            case .targetNotRunning: return "Open the app to check"
            case .unknown:          return "Unknown"
            }
        }
    }

    /// Looks up the current state without ever showing a prompt.
    static func status(forBundleID bundleID: String) -> Status {
        check(bundleID, askUser: false)
    }

    /// Asks macOS for access, showing the system prompt if it has not been answered
    /// before. Must be called while the user is actually at the machine.
    @discardableResult
    static func request(forBundleID bundleID: String) -> Status {
        check(bundleID, askUser: true)
    }

    private static func check(_ bundleID: String, askUser: Bool) -> Status {
        guard !bundleID.isEmpty else { return .unknown(0) }
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        let code = AEDeterminePermissionToAutomateTarget(target.aeDesc,
                                                        typeWildCard,
                                                        typeWildCard,
                                                        askUser)
        switch code {
        case noErr:                            return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(procNotFound):           return .targetNotRunning
        case -1744:                            return .notAsked   // would require consent
        default:                               return .unknown(code)
        }
    }

    /// Sends a Quit Apple Event, the same thing Command-Q does.
    ///
    /// Returns false when the event could not be delivered — most often because
    /// Automation was refused — which is the signal for the caller to fall back to
    /// something that needs no permission.
    static func quit(bundleID: String) -> Bool {
        guard !bundleID.isEmpty else { return false }
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass),
                                           eventID: AEEventID(kAEQuitApplication),
                                           targetDescriptor: target,
                                           returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        do {
            try event.sendEvent(options: [.noReply], timeout: 10)
            return true
        } catch {
            return false
        }
    }
}
