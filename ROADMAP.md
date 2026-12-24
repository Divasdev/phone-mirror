# Phone Mirror agent guide

## 2.0 · build 21

Everything that was prepared as 1.7, improved, and ten larger additions: Mini Mirror, phone apps in the Dock with their real icons, workspaces, Recent Photos with previews, sending from Finder, copy and paste, Copy Text, Present, recording controls, and a panel and toolbar whose tools can be chosen. Pocket mode no longer touches the mirror. 1.7 was never released on its own.

Everything was checked on the Mac with pretend phones. On a real phone, only Pocket mode (switching it on and off) and sending a file with Quick Share have been tried so far. Still to try there, the first five before anything else:

1. **Pocket mode**: mirror, switch Pocket on, then off. The mirror stays in the same window, the phone lights up unlocked in the same app. Then stop the mirror while Pocket is on: the phone locks. Pull the cable (or switch the phone's Wi-Fi off) while Pocket is on: it locks as well. Press its power button in Pocket mode: within a few seconds the mirror shows the lock screen and the phone stays dark. Use Phone and Make It Dark.
2. **Picture**: Auto on Wi-Fi, Sharp on a 5 GHz Wi-Fi or hotspot, Best on the cable. Sharp enough, and does it still feel quick?
3. **Mini Mirror**: open it with and without a mirror, click and type in it, drag it to another corner, double-click its bar.
4. **⌘C and ⌘V in the mirror**, then Copy from Phone and Paste to Phone. Switch "Share the clipboard while mirroring" on and off.
5. **Recording** with a pause in the middle: one video, with picture and sound in step.
6. **Apps**: open two in their own windows, type in one, pin one, check the icons. Add one to the Mac, drag it to the Dock, quit Phone Mirror and click it. (Android 10+)
7. **Workspaces**: save two open windows as one, close them, open the workspace.
8. **Recent Photos**: drag one to the Desktop, copy one into a chat, look at a video with Space.
9. **Send to Phone**: a photo from the window, one from Finder's right-click menu, a link, a text. Then Scan with My Phone.
10. **Copy Text**: a page with a phone number, and an app that doesn't let you select text. (The first time takes up to a minute.)
11. **Present**: in a window and on a whole display, draw, turn the phone sideways, end it: the mirror is back.
12. **Reconnect**: switch the phone's Wi-Fi off for ten seconds during a mirror, then on again. Then cancel one.
13. **Shortcuts and toolbar**: ⌃⌥⌘M, S and R with another app in front; every button of the toolbar; put another tool into it.
14. **Two phones**: choose one in the panel; each keeps its own quality and Pocket mode.
15. **Camera**: back and front, and a short recording with sound. (Android 12+)
16. **Controller**: connect one to the Mac, switch it on in Settings and play something.
17. **Alerts**: switch it on, allow the macOS question, send yourself a message, click it, mute an app. (Android 11+)
18. **Support**: the button below Mirror Phone opens the payment page with an amount filled in. Mirror for more than 30 seconds, then stop: the card comes up, once a week at most. Pay once for real and check that it arrives.
19. **After the last review**: close the Mac's lid in Pocket mode on Wi-Fi (the phone locks). Pull the cable while scrolling (it reconnects). Turn the
    phone while recording (two videos, both play). Send a photo and look in the phone's gallery. Send a file with é in its name. Type @ with the
    Option key. On a Xiaomi phone without "USB debugging (Security settings)": the first click brings an explanation.
20. **Update**: install 1.6.2, change some settings, then replace it with 2.0: the settings are still there. **Update Now** can only be tried from 2.0 to the version after it.

Not possible without a paid Apple developer account: the phone as a webcam in video call apps (built, see `CameraExtension/`), an entry in macOS's Share menu, and an app that opens without the "could not verify" message.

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

- Sending to a phone from macOS's own Share menu, and the phone as a webcam: both wait for a paid developer signature.
- Saving the drawings of a presentation together with a screenshot.
