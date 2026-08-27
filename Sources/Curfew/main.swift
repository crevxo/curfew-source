import Foundation

if CommandLine.arguments.contains("--catch-up") {
    CatchUpRunner.run()
    exit(0)
}

// Curfew is normally a window you open to edit schedules, but its scheduled jobs
// also invoke this same binary with `--quit-app <bundle id>` to close an app.
//
// That indirection is deliberate. Automation access is granted per pair of apps —
// this sender, that target — so having Curfew send the Quit event means the
// permission the user is shown and asked for in the window is the very permission
// used when the schedule fires. Routing it through a shell tool instead would ask
// for access on behalf of one process and then send the event from another.
//
// Handled before the UI exists so nothing is drawn and nothing lingers.
if let flag = CommandLine.arguments.firstIndex(of: "--quit-app"),
   flag + 1 < CommandLine.arguments.count {
    exit(AutomationPermission.quit(bundleID: CommandLine.arguments[flag + 1]) ? 0 : 1)
}

CurfewApp.main()
