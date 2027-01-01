# SelfControl Limits

Daily time limits for sites and apps on macOS, with a hard block when time runs out. Inspired by [SelfControl](https://selfcontrolapp.com), which it does not need.

It checks the front app, and the active Safari or Chrome tab, every 10 seconds. When a site's minutes run out, the site is blocked in every browser until 8 AM, and its tab is closed. Apps over their limit are asked to quit.

Click the hourglass and choose **Limits…** (or open the app again) to add, change or remove limits.

Needs macOS 14 or later and Xcode's command line tools.

- Install or update: `./scripts/install.sh`. It asks for your password when the system blocker is new or changed.
- Remove: `./scripts/uninstall.sh`. It refuses while a block is running.
- Tests: `swift test`. Icon: `swift scripts/make-icon.swift` redraws `Resources/AppIcon.icns`.

Files are in `~/Library/Application Support/SelfControlLimits`: `config.json` (limits, reread automatically), `decisions.log`, `usage.json`. Only time on limited sites and apps is saved, never other URLs.

## Rules
- Usage resets at 8 AM, so time after midnight counts toward the day before.
- During a day, limits can never be looser than they were when the day started. Raising or removing one, or turning blocking off, waits until 8 AM. Stricter changes apply at once. This also covers edits to `config.json`; the day's starting limits are in `day-start.json`.
- Test mode only logs. Turn it off in the window, or set `testMode` to `false`, to block for real.
- A small blocker runs as root and lists used-up sites in `/etc/hosts`. It keeps its own copy of the list, only adds to it, and puts it back if the file is edited. The list clears at 8 AM.
- The helper opens at login and reopens if it is quit.
- A notice shows the time left once half a limit is used, then at 5 minutes and 1 minute left. On short limits, the ones that would come before the halfway notice are skipped. Others appear when a limit runs out, and when you open a site blocked by a used-up limit. The menu bar hourglass becomes a lock while sites are blocked.
- Groups share one daily limit across sites and apps. A member's own limit still applies, so whichever runs out first counts. A used-up group blocks all its sites and quits its apps.
- App limits use the bundle ID: `{ "bundleID": "com.hnc.Discord", "minutes": 20 }`.

## Limits
- Firefox does not report its active tab, so site limits do not work there. An app limit does.
- Time is only counted in Safari and Chrome, but a block covers every browser that uses the system's hosts file. A VPN or proxy can get around it.
- `/etc/hosts` has no wildcards. Common subdomains are listed, and others are added when you open them.
- An administrator who sets out to remove the blocker still can.
