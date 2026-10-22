<img src="icon.png" width="128" height="128" alt="Curfew icon">

# Curfew

A small macOS app that opens and closes other apps at times you choose.

It is a **setup tool, not a background app**. You open it when you want to change
something, then quit it. The schedules keep running because they are handed to
macOS itself (launchd), not kept alive by this app. Nothing of ours runs when the
window is closed.

## Using it

**Apps** -- press "Add App", pick an app, and set the times you want it opened and
closed and the days that applies to. It can open only, close only, or both.
Closing either asks the app to quit politely (like pressing Command-Q) or forces
it if it refuses.

Closing can also **take the app out of the Dock**, for something you would rather
not have on show. Only the pinned icon is removed; there is no matching option for
opening, because macOS puts a running app in the Dock by itself.

**Skip Days** -- dates when apps are left alone. They live in named calendars -- a
school one, a work one -- and each app chooses which of them it follows, so one app
can pause for school while another pauses for work. Importing a calendar is the
quick way to fill one in, and you can add single dates by hand.

A newly imported calendar starts unticked on every app; tick the ones that should
follow it. Deleting a calendar tells you which apps it will affect first.

A `.ics` file is ideal. A `.pdf` calendar also works, including the colour-coded
wall-chart kind where a day's meaning is shown by the colour of its box and a key
at the bottom. Those are read by looking at the page rather than at its text: the
app finds the colour swatches, reads the caption next to each one, then reads the
colour behind every date. Days that mean a closure -- holidays, breaks, staff-only
days -- are ticked for you, and days that are still normal school days, like an
early release or the end of a quarter, are left unticked. Nothing is saved until
you confirm.

**Today** -- shows whether rules will run today, what is scheduled next, whether
macOS has actually accepted every schedule, and a log of what really happened.

## Two things worth knowing

**Missed times.** If the Mac is asleep or off at a scheduled moment, Curfew's
short wake check catches the action after macOS wakes. Left alone, an 8:00 AM
"open" could fire at 2 PM.
Each rule has a switch (on by default) that drops an action that is more than a
set amount late.

**Permission.** Curfew needs one, and only for closing an app the polite way --
the Command-Q route, which macOS calls Automation. Opening apps, force quitting,
Dock removal and the schedules themselves need nothing.

The app shows the real state under an app set to "Quit normally", with an Allow
button that raises the system prompt. macOS can only answer while the target app is
running, so if it is closed the app says so rather than guessing. Without the
permission nothing breaks: Curfew still shuts the app down cleanly, it just cannot
use the polite route. Apps set to "Force quit" never need it.

## Where things live

    ~/Library/Application Support/Curfew/
        rules.json            your apps and their times
        calendars.json        your skip calendars
        skip/<id>.txt         one calendar's dates, one per line, hand-editable
        schedule_wrapper.sh   the script every schedule calls
        activity.log          what actually ran

    ~/Library/LaunchAgents/com.appscheduler.*.plist   the schedules themselves

Deleting a rule in the app removes its schedule from macOS. The refresh button at
the bottom of the sidebar rebuilds everything from scratch if things ever look
out of sync.

## Building it again

    ./build.sh

Produces `dist/Curfew.app`. It is signed only ad-hoc, so the first launch
needs a right-click ▸ Open to get past Gatekeeper.
