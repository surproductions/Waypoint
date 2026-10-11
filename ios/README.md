# Waypoint for iPhone

A native SwiftUI app (iOS 26+) that uses the same Waypoint server and accounts as the website.

- **Native:** sign-in, Home (trips), Flights (lookup + flight details), Apple Maps (MapKit) route map,
  Live Activities (Lock Screen + Dynamic Island, `WaypointWidgets`), iPhone notifications with buttons.
- **Web inside the app:** Routes, Map, Requests and Settings load the website in a WKWebView
  (`WebTab.swift`); the site hides its own tab bar when it sees `WaypointApp/` in the user agent.
- **Liquid Glass:** the system tab bar, toolbars and `.glassEffect` / `.glass` buttons (iOS 26 SDK).

## Building
GitHub builds it on a Mac (`.github/workflows/ios.yml`): every push that touches `ios/` makes
`Waypoint-unsigned.ipa` (Actions → iOS app → the run → Artifacts). XcodeGen makes the Xcode project
from `project.yml`; to open it on a Mac: `brew install xcodegen && cd ios && xcodegen && open Waypoint.xcodeproj`.

## Signing and push (needs the Apple Developer account, $99/year)
1. Register the bundle ids `app.waypoint.standby` and `app.waypoint.standby.widgets` (or change them in
   `project.yml` and `APNS_BUNDLE_ID`), with Push Notifications on the app id.
2. Make an APNs key (.p8) and set on Render: `APNS_KEY` (the file's text), `APNS_KEY_ID`, `APNS_TEAM_ID`,
   `APNS_BUNDLE_ID`. Then bell notifications reach iPhones and Live Activities update from the server.
3. Add signing (certificate + profiles, or App Store Connect API key) to the workflow to upload to TestFlight.
