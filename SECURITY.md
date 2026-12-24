# Security

Phone Mirror can see and control a phone, so I take reports about its security seriously.

## Reporting a problem

Please don't open a public issue for a security problem. Instead, either:

- use **Report a vulnerability** on this repository's **Security** tab (only I can see it), or
- email **contactphonemirror@gmail.com**.

Say what you found, which version (menu bar icon → Settings → version), and how to see it happen.
I build Phone Mirror on my own, so I can't promise a team's response times, but I read every report
and will tell you what I'm doing about it. When it's fixed I'll credit you, if you want that.

Problems inside scrcpy or adb themselves belong with their projects:
[scrcpy](https://github.com/Genymobile/scrcpy/security) and the
[Android Open Source Project](https://source.android.com/docs/security/overview/updates-resources#report-issues).

## Supported versions

Only the newest version on [phonemirror.in/download](https://www.phonemirror.in/download/) gets fixes.
Nothing is installed by itself, on purpose: **Settings → Check for Updates…** checks the feed and offers a newer
build when there is one. From 2.0 on, **Update Now** in that window can install it.

## In scope

- The Mac app (this repository's `Sources/`), including the Quick Share receiver, which is the only part
  that listens on the network (only while Quick Share visibility is on).
- The download (`Phone-Mirror.dmg`) and the website, phonemirror.in.

## How it is built to be safe

- adb, scrcpy and ping are started as programs with a list of arguments, never through a shell on the Mac, and only
  from trusted places: the app's own `Contents/Helpers` (used only while the app's code signature is
  intact, checked at launch) or Homebrew, and `/sbin/ping`.
- Every phone address it connects to must be a private home-network address. Wireless pairing only completes with
  a phone that knows the secret in the QR code or the code it shows; the app never connects to a phone just
  because something on the network announced one.
- What another device sends (Quick Share messages, file names, adb and scrcpy output) is treated as
  untrusted: sizes are capped, names are cleaned, connections are limited per device and per minute, and
  nothing is saved before the person clicks Accept. These readers are fuzz-tested
  (`Tests/PhoneMirrorTests/SecurityTests.swift`).
- The app never replaces or deletes a file; received files get macOS's quarantine mark. (A file dropped on the mirror
  window is copied by scrcpy itself, which replaces one of the same name in the phone's Download folder.) Previews are
  temporary copies in a folder only this Mac's user can open.
- App icons, pictures and texts from the phone are untrusted input too: lengths, sizes and depths are limited and checked.
- A phone app's launcher in the Dock can't be opened from a web page, and a launcher this app didn't make is refused.
- The clipboard is shared with the phone only on request, or while a switch that is off by default is on.
- In Pocket mode the phone locks itself when the connection ends.
- Hardened runtime, no entitlements, no URL schemes. By itself the app makes only two internet requests: the anonymous
  usage count and a daily read of phonemirror.in/version.json (no cookies, no redirects, size-capped, checked
  strictly, no address taken from it); both can be switched off. The download of Update Now is the third.
- Update Now (from 2.0 on) runs only after a click. It installs a download only if an Ed25519 signature, checked
  against the public key inside the installed app, covers its version, size and SHA-256, and if the app in it
  has the right identity and an intact code seal. The signing key is not on the website, on GitHub or on any server.
- The engine is downloaded from GitHub (scrcpy) and Google (adb) and checked against pinned SHA-256
  fingerprints before it goes into the app; adb keeps Google's own signature.

## Checking your download

The download page shows the file's SHA-256 fingerprint. In Terminal:

```
shasum -a 256 ~/Downloads/Phone-Mirror.dmg
```

It must match the page exactly. The app is not notarized by Apple (see the download page for why and how
to open it); never install a copy of Phone Mirror from anywhere other than phonemirror.in or this repository.
