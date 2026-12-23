# Phone Mirror agent guide

## 1.7 · build 18 (prepared, not released)

Eleven additions, each in its own commit: phone apps in their own windows, reconnecting, shortcuts in every app, pinned apps, the toolbar, several phones with their own settings, the phone's camera, game controllers, sending with Quick Share, the phone's notifications, and Update Now. Release only when the owner says so.

Everything was checked on the Mac with pretend phones. Try these on a real phone before the release:

1. **Apps in windows**: open two apps, type in one, close it, pin one and open it from the panel. (Android 10+)
2. **Reconnect**: switch the phone's Wi-Fi off for ten seconds during a mirror, then on again. Then cancel one.
3. **Shortcuts**: ⌃⌥⌘M, ⌃⌥⌘S and ⌃⌥⌘R with another app in front.
4. **Toolbar**: every button, moving the mirror window, hiding the bar.
5. **Two phones**: choose one in the panel; check that each keeps its own quality and Pocket mode.
6. **Camera**: back and front, and a short recording with sound. (Android 12+)
7. **Controller**: connect one to the Mac, switch it on in Settings and play something.
8. **Send to Phone**: with the phone connected and in Pocket mode, click Send for a photo and open a link. Then Scan with My Phone: the screen lights up, the camera opens, scan, close the window, and the phone is dark again.
9. **Alerts**: switch it on, allow the macOS question, send yourself a message, click it, mute an app. (Android 11+)
10. **Picture**: Auto on Wi-Fi, Sharp on a 5 GHz Wi-Fi or hotspot, and Best on the cable. Is it sharp enough, and does it still feel quick?
11. **Support**: the button below Mirror Phone opens the payment page with an amount filled in. Mirror for more than 30 seconds, then stop: the card comes up in front of everything, once a week at most. Pay once for real and check that it arrives.
12. **Update Now**: can only be tried from 1.7 to the version after it. Until then "Download by Hand" is the way back.

## 1.6.2 · build 17

- Offer Connect Phone, Reconnect and Mirror, and Quick Share while disconnected. The connected phone name opens the connection menu. Keep the main action above the four shortcuts, labeled switches and inline choices.
- Keep urgent notices in the panel and put secondary information under Session details when space is limited.
- Use the dark menu screenshot and the light setup, Files and Quick Share screenshots from the picture tests on the website.

## 1.6 · build 15

- Keep the menu bar panel small. Lead with the active phone, battery and connection, then Mirror or Stop, Files, Screenshot, Record, apps, Pocket mode, quality, Quick Share and Connect. Keep wireless, mobile data, heat and recording warnings visible. Refresh status only while the panel is open.
- Put less frequent preferences, privacy, diagnostics and update controls in a native Settings window. Preserve existing preferences and shortcuts. Explain restarts, allow applying changes to the current phone and keep audio independent of quality. Protect an active recording from settings changes that would split it.
- Offer three first-run paths. Wi-Fi opens the Android 11+ QR or pairing code flow. USB shows live guidance through authorization. Quick Share can receive without debugging. Do not turn on a listener just because setup opened.
- Offer visibility for ten minutes, an hour, until quit, or persistently. Only persistent visibility may survive relaunch. End discovery at expiry, let accepted transfers finish and continue requiring explicit acceptance for each offer.
- Pin Phone Files to the mirrored device. If that device disappears, never fall through to another phone during the session. Keep identifiers in memory.
- Use the existing daily, opt-out update check. Bump both plist fields, write plain-language news in `website/whats-new.json`, rebuild the DMG, then regenerate the site and feed together. A normal feature release uses `important: false`. Verify the older client sees a newer build, the current one does not, and the hosted DMG matches its published SHA-256.

## Working in this repository

Read the safety and build notes in CLAUDE.md. Use Apple frameworks and SwiftPM. Keep subprocess arguments separate, preserve tool signature checks, validate LAN addresses, and keep personal data out of logs and fixtures. Use fake devices for tests. Ask the owner before changing a physical phone. No new telemetry, background discovery or installation without a click.

Run `swift test` and inspect light and dark snapshots using the picture tests. Check keyboard navigation, disconnected and unauthorized states, long phone names, recording, sleep and expiry. Run `./release.sh` before `Scripts/publish_site.sh`. Edit website sources under `website/`, then review generated `public/`. Pushing main publishes the website and the update feed. Verify the live download before announcing success. Keep separate GitHub releases and local installs distinct from the website deployment.

## Future candidates

These are proposals. Keep them out of current release claims.

- Mini mode with corner snapping, hover and keyboard controls, double-click restore and optional Pocket mode.
- Explicit clipboard actions, on-demand file previews, presentation mode with optional touch indicators, and recording controls for duration, destination and history. Scope privacy, cleanup and consent before implementation.
