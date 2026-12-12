# Phone Mirror agent guide

## 1.6.1 · build 16

- Keep the Control Center layout in MenuContent.swift and its materials in ControlGlass.swift. Use native Liquid Glass on macOS 26+, with the material fallback on 14 and 15. Respect Reduce Motion, Reduce Transparency and Increase Contrast.
- The connection tile changes its label with the active link. Audio and pin share the Settings preferences and recording lock. Keep all five presets available and let long notices scroll.
- For release screenshots, use the dark menu.png from the pictureOfMenuAndSettings test as website/static/assets/menu-panel.png and regenerate its WebP copy.

## 1.6 · build 15

- Keep the menu bar panel small. Lead with the active phone, battery and connection, then Mirror or Stop, Files, Screenshot, Record, apps, Pocket mode, quality, Quick Share and Connect. Keep wireless, mobile data, heat and recording warnings visible. Refresh status only while the panel is open.
- Put less frequent preferences, privacy, diagnostics and update controls in a native Settings window. Preserve existing preferences and shortcuts. Explain restarts, allow applying changes to the current phone and keep audio independent of quality. Protect an active recording from settings changes that would split it.
- Offer three first-run paths. Wi-Fi opens the Android 11+ QR or pairing code flow. USB shows live guidance through authorization. Quick Share can receive without debugging. Do not turn on a listener just because setup opened.
- Offer visibility for ten minutes, an hour, until quit, or persistently. Only persistent visibility may survive relaunch. End discovery at expiry, let accepted transfers finish and continue requiring explicit acceptance for each offer.
- Pin Phone Files to the mirrored device. If that device disappears, never fall through to another phone during the session. Keep identifiers in memory.
- Use the existing daily, opt-out update check. Bump both plist fields, write plain-language news in `website/whats-new.json`, rebuild the DMG, then regenerate the site and feed together. A normal feature release uses `important: false`. Verify the older client sees a newer build, the current one does not, and the hosted DMG matches its published SHA-256.

## Working in this repository

Read the safety and build notes in CLAUDE.md. Use Apple frameworks and SwiftPM. Keep subprocess arguments separate, preserve tool signature checks, validate LAN addresses, and keep personal data out of logs and fixtures. Use fake devices for tests. Ask the owner before changing a physical phone. No new telemetry, background discovery or automatic installation.

Run `swift test` and inspect light and dark snapshots using the picture tests. Check keyboard navigation, disconnected and unauthorized states, long phone names, recording, sleep and expiry. Run `./release.sh` before `Scripts/publish_site.sh`. Edit website sources under `website/`, then review generated `public/`. Pushing main publishes the website and the update feed. Verify the live download before announcing success. Keep separate GitHub releases and local installs distinct from the website deployment.

## Future candidates

These are proposals. Keep them out of current release claims.

- **1.7** · Recover from a dropped Wi-Fi session with bounded retries and Cancel. Add a phone picker with per-device preferences, plus configurable global shortcuts for mirror, screenshot and recording.
- **1.8** · Add a floating toolbar for Home, Back, Recents, volume and capture. Explore Mini mode with corner snapping, hover and keyboard controls, double-click restore and optional Pocket mode. Add favorite Android apps.
- **2.0** · Explore sending with Quick Share, explicit clipboard actions, on-demand file previews, presentation mode with optional touch indicators, and recording controls for duration, destination and history. Scope protocol, privacy, cleanup and consent before implementation. Quick Share currently receives only.
