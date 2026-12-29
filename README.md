# SelfControl Limits

A menu-bar helper that adds daily time limits on top of [SelfControl](https://selfcontrolapp.com).

It checks the front app, and the active Safari or Chrome tab, every 10 seconds. When a site's minutes run out it starts a SelfControl block. SelfControl only blocks sites, so apps over their limit are asked to quit.

Click the hourglass and choose **Limits…** (or open the app again) to add, change or remove limits.

Needs macOS 14 or later, Xcode's command line tools, and SelfControl in `/Applications`, which does the actual blocking.

Build and install to `/Applications`: `./scripts/build-app.sh --install`. Tests: `swift test`. Icon: `swift scripts/make-icon.swift` redraws `Resources/AppIcon.icns`.

Files are in `~/Library/Application Support/SelfControlLimits`: `config.json` (limits, reread automatically), `decisions.log`, `usage.json`. Only time on limited sites and apps is saved, never other URLs.

## Rules
- Usage resets at midnight.
- During a day, limits can never be looser than they were when the day started. Raising or removing one, or turning blocking off, waits until midnight. Stricter changes apply at once. This also covers edits to `config.json`; the day's starting limits are in `day-start.json`.
- Test mode only logs. Turn it off in the window, or set `testMode` to `false`, to block for real.
- Blocks end at the earliest of `maxBlockMinutes` (never over 240), midnight, and the next `endBlocksBefore` time. Those times match the existing SelfControl schedule, so a limit block does not delay it.
- If another block is already running, SelfControl's command line cannot add sites to it, so the tab is changed to `about:blank` instead.
- If the password prompt is cancelled, the next one comes at least 5 minutes later.
- A notice appears at 1 minute left (also at 5 for limits of 20 minutes or more), when a limit runs out, and when you open a site blocked by a used-up limit. The menu bar hourglass becomes a lock while that block runs.
- Groups share one daily limit across sites and apps. A member's own limit still applies, so whichever runs out first counts. A used-up group blocks all its sites and quits its apps.
- App limits use the bundle ID: `{ "bundleID": "com.hnc.Discord", "minutes": 20 }`.

## Limits
- Firefox does not report its active tab, so site limits do not work there. An app limit does.
- Quitting the helper stops the counting.

## Start at login
Add **SelfControl Limits** in System Settings > General > Login Items, or use a launch agent that runs `open -g "/Applications/SelfControl Limits.app"`.
