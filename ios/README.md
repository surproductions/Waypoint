# Waypoint for iPhone

A native SwiftUI app (iOS 26+) that uses the same Waypoint server and accounts as the website.

- **Native:** sign-in, Home (trips), Flights (lookup + flight details), Apple Maps (MapKit) route map,
  Live Activities (Lock Screen + Dynamic Island, `WaypointWidgets`), the Next flight widget (Home Screen and Lock
  Screen, also `WaypointWidgets`), iPhone notifications with buttons and the unread number on the app icon.
- **Apple Watch (`WaypointWatch`):** trips on Home with live times, gates and status. It has no sign-in
  of its own: the iPhone app hands over its sign-in (`WatchLink.swift`). It installs with the iPhone app.
  Live Activities also show in the watch's Smart Stack.
- **Web inside the app:** Routes, Map, Requests and Settings load the website in a WKWebView
  (`WebTab.swift`); the site hides its own tab bar when it sees `WaypointApp/` in the user agent.
- **Liquid Glass:** the system tab bar, toolbars and `.glassEffect` / `.glass` buttons (iOS 26 SDK).

## Building
GitHub builds it on a Mac (`.github/workflows/ios.yml`): every push that touches `ios/` makes
`Waypoint-unsigned.ipa` (Actions → iOS app → the run → Artifacts). XcodeGen makes the Xcode project
from `project.yml`; to open it on a Mac: `brew install xcodegen && cd ios && xcodegen && open Waypoint.xcodeproj`.

## Signing and push (needs the Apple Developer account, $99/year)
1. Register the bundle ids `app.waypoint.standby`, `app.waypoint.standby.widgets` and
   `app.waypoint.standby.watchkitapp` (or change them in
   `project.yml` and `APNS_BUNDLE_ID`), with Push Notifications on the app id. Register the App Group
   `group.app.waypoint.standby` and turn it on for both `app.waypoint.standby` and `app.waypoint.standby.widgets`:
   the Next flight widget reads the flights the app saves there (`Shared/NextFlight.swift`). Without it the widget
   tries a shared keychain group, and otherwise says it can't share flights yet.
2. Make an APNs key (.p8) and set on Render: `APNS_KEY` (the file's text), `APNS_KEY_ID`, `APNS_TEAM_ID`,
   `APNS_BUNDLE_ID`. Then bell notifications reach iPhones and Live Activities update from the server.
3. Add signing (certificate + profiles, or App Store Connect API key) to the workflow to upload to TestFlight.
4. Optional: the **Time Sensitive Notifications** capability (entitlement
   `com.apple.developer.usernotifications.time-sensitive`) on the app id and in `project.yml`'s entitlements. Waypoint
   already marks the urgent ones (a flight leaving within the hour, a cancellation, the last call) as time-sensitive;
   without the entitlement iPhone delivers them as normal notifications, so they don't break through a Focus. It is
   left out of `project.yml` because an unsigned build with an entitlement it can't have may not install.

## What works without the developer account
The unsigned build (sideloaded) still gets: local reminders (Look again, Leave by), the Lock Screen card that starts by
itself (scheduled with iOS 26's `Activity.request(…startDate:)`, no push needed), updates to it whenever Waypoint is
open plus background refreshes now and then (`BackgroundRefresh.swift`, BGAppRefreshTask, iPhone decides when), Siri
and Shortcuts (App Intents; App Shortcuts may not register inside LiveContainer), Control Center buttons and Spotlight.
Without push, a card nobody updated for 45 minutes says "As of 2:10 PM".
