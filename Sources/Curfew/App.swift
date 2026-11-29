import SwiftUI
import AppKit

struct CurfewApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    @StateObject private var ruleStore = RuleStore()
    @StateObject private var skipDayStore = SkipDayStore()
    @StateObject private var catalog = AppCatalog()
    @StateObject private var editorSession = EditorSession()

    var body: some Scene {
        WindowGroup("Curfew") {
            ContentView()
                .environmentObject(ruleStore)
                .environmentObject(skipDayStore)
                .environmentObject(catalog)
                .environmentObject(editorSession)
                .frame(minWidth: 860, minHeight: 600)
                .onAppear {
                    delegate.editorSession = editorSession
                    // Rules are written to launchd with the skip files they follow,
                    // so the rule store needs a way to ask which those are.
                    ruleStore.skipCalendarsForRule = { [weak skipDayStore] rule in
                        skipDayStore?.skipCalendars(for: rule) ?? []
                    }
                    skipDayStore.onCalendarsChanged = { [weak ruleStore] deleted in
                        guard let ruleStore else { return }
                        if let deleted { ruleStore.forgetCalendar(deleted) }
                        ruleStore.resyncAll()
                    }
                    ruleStore.adoptExistingCalendars(Set(skipDayStore.calendars.map(\.id)))
                    ruleStore.resyncAll()
                }
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandGroup(after: .appInfo) {
                Button("Rebuild All Schedules") {
                    ruleStore.resyncAll()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Open the Schedule Manager Folder") {
                    NSWorkspace.shared.open(Paths.supportDirectory)
                }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {

    /// Set by the app right after launch, purely so termination can be held back
    /// while the rule editor has something unsaved.
    weak var editorSession: EditorSession?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A normal dock app, not a menu bar extra.
        NSApp.setActivationPolicy(.regular)
        Paths.ensureDirectories()
        try? WrapperScript.install()

        // Fully async and best-effort: nothing here may delay the window opening,
        // and this fires exactly once, right after launch — not from a SwiftUI
        // view's onAppear, which can in principle run again later.
        UpdateChecker.checkForUpdate { release in
            UpdateChecker.presentBanner(for: release) {
                UpdateChecker.downloadAndInstall(release) { error in
                    let alert = NSAlert()
                    alert.messageText = "Could not install the update"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        FocusRunner.hasBeenActivated = true
    }

    /// Closing the window quits. The schedules live in launchd, so there is no
    /// reason for anything of ours to stay resident.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Quitting is itself a way to lose unsaved edits, same as switching screens.
    /// This is decided outside SwiftUI because by the time termination reaches it,
    /// the window is already on its way down.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let session = editorSession, session.hasChanges else { return .terminateNow }

        let alert = NSAlert()
        alert.messageText = session.canSave
            ? "Save changes to \(session.appName)?"
            : "Discard changes to \(session.appName)?"
        alert.informativeText = session.canSave
            ? "Your changes will be lost if you don't save them."
            : "This app is missing something it needs, so the changes can't be saved."

        if session.canSave {
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Discard")
            alert.addButton(withTitle: "Cancel")
        } else {
            alert.addButton(withTitle: "Discard")
            alert.addButton(withTitle: "Cancel")
        }

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if session.canSave { session.save() } else { session.discard() }
        case .alertSecondButtonReturn:
            if session.canSave { session.discard() } else { return .terminateCancel }
        default:
            return .terminateCancel
        }
        return .terminateNow
    }
}
