# Phone Mirror

**Your Android phone, on your Mac.** Mirror and control the phone from the menu bar, open its apps in their
own Mac windows or from the Dock, keep it in a corner with Mini Mirror, share files both ways with Quick Share (it works like AirDrop), and pair without a cable. Built on
[scrcpy](https://github.com/Genymobile/scrcpy): scrcpy for Mac, without the Terminal.

**[Download for Mac](https://www.phonemirror.in/download/)** · [Website](https://www.phonemirror.in) ·
[Releases](https://github.com/Divasdev/phone-mirror/releases) · Macs with Apple Silicon, macOS 14 or later ·
Android 5 or newer

<img src="website/static/assets/quick-share.png" width="440" alt="Phone Mirror's Quick Share card on a Mac: a phone wants to send 3 files, with Decline and Accept buttons."> <img src="website/static/assets/phone-files.png" width="380" alt="Phone Mirror's Phone Files window, listing a phone's Download folder.">

---

A tiny macOS menu bar app that mirrors your Android phone using **scrcpy** + **adb**, with no Terminal needed.
It also sends files to the phone and receives them with **Quick Share**, with no cable and no setup on the phone.
It uses only Apple frameworks: no third-party packages. By itself it goes online for two small things only, both of
which you can switch off in Settings: an anonymous usage count once a day (see "Usage count" below) and a daily look
at phonemirror.in for a newer version. That version is downloaded only when you click **Update Now** (see "Updating").

## New in 2.0

Not released yet: the download on the website is still 1.6.3. (1.7 was prepared and never published; all of it is in 2.0.)

- **[Mini Mirror](#mini-mirror)**: the phone in a small window that stays in a corner, above your other windows.
- **[Phone apps on the Mac](#phone-apps-on-the-mac)**: in their own windows, in the Dock with their real icons, pinned to the
  panel (up to ten), or several at once as a **workspace**.
- **[Recent Photos](#recent-photos-and-previews)**: the phone's newest pictures, to drag out, copy or save. **Previews** of files on the
  phone with the space bar.
- **[Send to Phone](#send-to-phone-mac--phone)**: files, a text or a link, with one click for a connected phone. Also from Finder's
  right-click menu.
- **[Copy and paste](#copy-and-paste-between-mac-and-phone)** between the Mac and the phone.
- **[Copy Text](#copy-text)**: picks up the words on the phone's screen, on this Mac.
- **[Present](#present)**: the phone in a clean window or on a whole display, with a pen, a highlighter and arrows.
- **[Recordings](#screenshots-and-recordings)** with a timer, a countdown and a pause; screenshots with a small preview; folders you choose.
- **[Pocket mode](#pocket-mode)** switches on and off without touching the mirror, and leaves the phone as it was. **Use Phone** lights
  its screen for a while.
- **[Alerts](#phone-notifications-alerts-android-11)**: the phone's notifications on the Mac. Off until you switch it on.
- A **much sharper picture**: 1280 px instead of 800 px over normal Wi-Fi with the same amount of data, and more on
  fast Wi-Fi and the cable.
- A **toolbar** next to the mirror and a panel whose tools you choose, and **shortcuts** that work from every app.
- The phone's **camera** in a window, and the Mac's **game controller** on the phone.
- A dropped connection **reconnects by itself**. With **several phones**, each keeps its own settings.
- **Update Now** installs a new version with one click.
- **Support Phone Mirror**: a button below Mirror Phone, and a small card, once a week at most, after the app has worked for you.
  Nothing in the app is locked; see [Supporting Phone Mirror](#supporting-phone-mirror).

Checked on the Mac with pretend phones. What still has to be tried on a real phone is in [ROADMAP.md](ROADMAP.md).
Two things macOS keeps for apps signed with a paid Apple developer account are **not** in it: using the phone as a webcam in
video call apps, and an entry in macOS's own Share menu.

## The basics

Open the menu bar panel and choose **Connect Phone** for guided setup or **Reconnect and Mirror** for a previously paired phone. Once connected, click **Mirror Phone**. You can also receive files through **Quick Share** without connecting.

<img src="website/static/assets/menu-panel.png" width="348" alt="Phone Mirror panel with a connected Pixel 8"> <img src="website/static/assets/getting-started.png" width="390" alt="Wi-Fi, USB and Quick Share setup choices">

Click the phone in the menu bar to mirror, open **Files**, take a **Screenshot**, **Record**, or open **Apps**. The small button next to
**Mirror Phone** is **Mini Mirror**. **More** has all the other tools; right-click one, or choose **Customize…**, to put it into the panel or the toolbar.
Click the phone name at the top of the panel for network details, pairing, wireless and hotspot controls. The round switches are **Audio**, **Pocket** mode, **On top**, **Toolbar** and **Alerts**.
**Settings** holds mirroring options, privacy, updates, diagnostics and help. See [the roadmap](ROADMAP.md) for release checks.

- Change **Video quality** without changing your audio preference. **Apply Now** restarts a running mirror on the same phone. You can also wait for your next session.
- During recording, sound, quality and On top are locked, because they would split the video. Pocket mode is not.
- **Files** follows the phone being mirrored even when a second phone is plugged in.
- Choose how long this Mac appears in **Quick Share**. A timer can end discovery while an accepted transfer finishes.

## Requirements
- macOS 14+ on Apple Silicon
- For cable mirroring, an Android phone with Developer options → **USB debugging** ON (Xiaomi/POCO: also **USB debugging
  (Security settings)**). The app's **Getting Started…** window walks through this. For Wi-Fi pairing use Wireless debugging on Android 11 or newer. Quick Share needs neither.
- Nothing else: the mirroring engine (scrcpy 5.0.1 + adb 37.0.3) is inside the app.
- To build it yourself you need the Command Line Tools (Xcode is **not** needed). `./build.sh` downloads the
  official scrcpy release and Google's adb, checks their fingerprints and puts them in the app. `ENGINE=homebrew ./build.sh` makes a
  build that uses Homebrew's copies instead (`brew install scrcpy` and
  `brew install --cask android-platform-tools`); that is also the way back if the built-in engine misbehaves.

## Features
- **Mirror Phone**: picks the phone automatically (USB preferred) and passes its exact serial, so there's never a
  "multiple devices" error. Reconnects to the last known Wi-Fi/hotspot address by itself.
- **Quality presets**:
  | Preset | Settings | Use it for |
  |---|---|---|
  | **Auto** (default) | USB → Best; fast Wi-Fi (5 GHz) → Sharp; other Wi-Fi → Smooth; weak Wi-Fi → 1024 px at 2 Mbps | Everyday use |
  | **Low latency (Wi-Fi)** | 800 px, 4 Mbps constant bitrate, 60 fps, hardware H.264 encoder, real-time encoder hints | Least lag over Wi-Fi |
  | **Smooth (Wi-Fi)** | 1280 px, otherwise the same | A clear picture on any normal Wi-Fi |
  | **Sharp (fast Wi-Fi)** | 1600 px, 8 Mbps, otherwise the same | 5 GHz Wi-Fi or a 5 GHz hotspot |
  | **Data saver (weak Wi-Fi)** | 1024 px, 2 Mbps constant bitrate, 30 fps | Very weak networks |
  | **Best (USB)** | 1920 px, 16 Mbps, 60 fps | Cable |
- **Pocket mode**: the phone's own screen goes dark while you use it from the Mac, so it can stay in a pocket
  or bag. See "Pocket mode" below.
- **Pair Without Cable (Android 11+)**: the Mac shows a QR code, the phone's Wireless debugging screen scans
  it, and the phone is connected over Wi-Fi without ever being plugged in. See "Pair without a cable" below.
- **Screenshot** (full size, straight from the phone, onto the Desktop) and **Record**
  (a video in the Movies folder), or into folders you choose. See "Screenshots and recordings" below.
- **Apps**: pick one of the phone's apps and it opens in its own Mac window (or in the mirror). Pins, Dock launchers and
  workspaces: see "Phone apps on the Mac" below.
- **Mini Mirror**, **Recent Photos**, **Copy Text**, **Present**, and copy and paste between Mac and phone: see below.
- **Settings → Mirroring → Always on top**, and the phone’s battery in the panel with a warning when it gets warm.
- **A Note from Divas**: a thank-you, shown once per Mac (to people who already used the app, the first time a
  new version starts; to new people, after their first mirror that ran for a while; never at the very first
  launch). Settings opens it again. Its buttons open an email to contactphonemirror@gmail.com and the Mac's share menu
  with the website's link; the app itself sends nothing.
- **Phone Files (drag & drop)**: a small window that shows the phone's folders. Drag files in to send them to
  the phone, drag files out to copy them to the Mac. See "Copying files" below.
- **Quick Share**: choose a visibility duration and the Mac shows up in the Quick Share list of Android
  phones on the same Wi-Fi. No cable, no USB debugging, no app on the phone. See "Quick Share" below.
- **Send to Phone**: files, a text or a link from the Mac to the phone, with the phone's own Quick Share.
- **Alerts**: the phone's notifications as Mac notifications. Off until you switch it on. See "Phone notifications" below.
- **Getting Started**: choose Wi-Fi, USB with live guidance or receiving files only. Opens at first launch and from Connect any time.
- **Go Wireless (home Wi-Fi)**, **Hotspot Mode (direct link)**, **Disconnect Wireless**.
- **Connection quality** in the menu (only measured while the menu is open): the Wi-Fi band of phone and Mac,
  ping and jitter to the phone, a Good / OK / Poor label, and a tip when 2.4 GHz or lag is detected.
- **Show frame rate in the menu bar** (Settings): the live frame rate (from scrcpy's `--print-fps`) next to the menu bar icon and in the menu.
- **Game controller**: Settings → Mirroring → *Use the Mac's game controller on the phone*. Connect the controller to the
  Mac (Bluetooth or cable) and Android sees it as its own, in the mirror and in app windows. Click the window first.
  Older Android versions may refuse it.
- **Several phones**: when more than one is connected, pick one at the top of the panel. Each phone model keeps its own
  video quality, audio, Pocket mode and Always on top. (They are saved under a scrambled key, not the phone's name.)
- **Toolbar**: Back, Home, Recent apps, volume and up to six tools you choose, in a slim bar that follows the mirror window.
  The **Toolbar** button in the panel (or the bar's own ×) hides it. On Xiaomi/POCO phones the buttons need "USB
  debugging (Security settings)", like the mouse does.
- **Shortcuts in every app**: ⌃⌥⌘ with **M** (mirror), **S** (screenshot), **R** (record), **I** (Mini Mirror), **C** and **V** (copy from
  and paste to the phone), **T** (Copy Text) and **P** (Present). Change them, or give keys to more tools, in Settings → Shortcuts. They use macOS's hot key service, so no Accessibility permission is needed and the app
  can't see anything else you type.
  While VoiceOver is on, these keys belong to it and ours pause; keys you chose yourself keep working.
- **Reconnects by itself**: when Wi-Fi drops or the cable slips out, the app looks for the same phone for about a
  minute (eight tries, with a Cancel button) and starts the mirror again. Settings → Mirroring switches it off.
- If a phone's encoder rejects the low-latency encoder options, mirroring automatically restarts without them.

## Pocket mode
Switch on **Pocket** in the panel, before you mirror or at any time while you do. For a
phone in your bag, connect wirelessly first (**Go Wireless** or **Hotspot Mode**) and unplug the cable.

- The phone's own screen goes dark. The mirror on the Mac keeps working.
- The phone is kept awake, also on battery, so the mirror doesn't go black after a minute. No phone setting
  is changed for this.
- **Switch Pocket off and everything is as it was before**: the phone's screen is lit, the phone isn't locked, the
  same app is open, and the mirror carries on in the same window. (Until 1.6 the mirror started again for this, and
  the phone locked itself.)
- When you **stop mirroring** in Pocket mode, or the connection drops, or the app quits, the phone **locks itself**.
  It is never left lit and unlocked in your bag. How: a small command waits on the phone for the word "keep", and
  locks the phone when the line ends without it.
- The phone's **power button** really puts the phone to sleep, and a sleeping phone draws nothing, so the
  mirror stands still. In Pocket mode the app asks the phone every three seconds whether it is still awake,
  and wakes it when it isn't: its screen stays dark, the mirror shows the lock screen, and you type your PIN on the
  Mac's keyboard. After three times in two minutes the phone is left asleep.
  (Without Pocket mode: right-click in the mirror window to wake the phone.)
- **Use Phone** (in the panel, and the sun button in the toolbar) lights the phone's screen for a while: to scan a
  code, take a photo or show somebody something. The mirror carries on, and the power button works as usual
  meanwhile. **Make It Dark** puts it back into Pocket mode.
- If the phone doesn't go along with it, the app says so and switches Pocket mode off, so that a lit phone never
  looks as if it were safely dark.
- Phone locked and still in the bag? If the wireless connection is still on, **Mirror Phone** wakes it; unlock
  with the PIN from the Mac. (Fingerprint and face unlock need the phone itself.)
- It uses the phone's battery (the phone is awake and sending video) and the phone can get warm in a closed
  bag. Keep the phone on the same Wi-Fi or hotspot as the Mac.
- Shortcuts in the mirror window: **⌘O** phone screen off, **⌘⇧O** phone screen on, **⌘P** power button.

## Copying files (drag and drop)
Menu bar icon → **Files** opens a window with the phone's shared storage (Downloads,
Camera, Screenshots, …). It works over the cable or Wi-Fi, with or without mirroring. The cable is much faster.

| You want to… | Do this |
|---|---|
| Send files or folders **to the phone** | Drag them from Finder into the window. They land in the folder you are looking at; drop them on a folder row to put them inside that folder. Or click **Send Files…** |
| Copy files or folders **to the Mac** | Drag rows out of the window to the Desktop, a Finder window or another app. Or select them and click **Save to Downloads** |
| Look around | Double-click a folder, **↑** goes up one level, the sidebar jumps to common places, **↻** (⌘R) reads the folder again |

- **This window never replaces or deletes a file.** If a name is already taken, the copy is called `photo (2).jpg`.
- **Stop** ends the running copy and removes the half-copied file.
- The first time you copy to or from the Desktop, Documents or Downloads, macOS may ask whether Phone Mirror
  may use that folder. Click **Allow**.
- **Icons or list**, sorting, kinds, search in the folder, and **Info** for what is selected. **Space** looks at a file without saving it.
- You can also drop files straight onto the **mirror window**: scrcpy copies them to the phone's Download
  folder. Careful: a file of the same name there is replaced, and an `.apk` file dropped there is *installed* on the phone. (Dropped on the Phone Files
  window, an `.apk` is only copied.)
- Files can't be dragged out of the mirror picture itself: it is a live video of the screen, so the Mac
  doesn't know which file is under the pointer. Use the Phone Files window for that.

## Recent Photos and previews
Panel → **More → Recent Photos** shows the phone's newest photos and screenshots, newest first. Drag them into Finder or
another app, copy them, or click **Save to Downloads**: you always get the original file. Several at once work too.
Web browsers and apps built like one (Chrome, Slack, Discord) don't take a picture dragged straight from the phone: save or copy
it first. Photos on a memory card aren't shown.

- **Space** (or a double-click) opens the Mac's own Quick Look, here and in **Files**: photos, videos, sound, PDFs, documents.
  Quick Look needs the file on this Mac, so a temporary copy is fetched first, into a folder only you can open. It is
  removed when the preview is closed. For a big file the app asks before it fetches it.
- The phone is only asked while the window is in use, and only read. For the small pictures mostly the first 80 KB of each photo are read.

## Mini Mirror
The small button next to **Mirror Phone** (or ⌃⌥⌘I) shows the phone in a small window that stays in a corner, above your other
windows and on every Space. Drag it by its bar and it snaps to the nearest corner; drag an edge to change its size.
The bar has Back, Home, Pocket mode, "stay in front" and the way back to the big mirror; **double-click the bar** for the same.

- It works with or without the mirror. With one, the mirror window is only hidden meanwhile and comes back at once.
- Clicks, scrolling and typing go to the phone. It has no sound of its own: the sound comes from the mirror, if there is one.
- It uses a smaller picture (1024 px, 2 Mbps, 30 fps). Next to a running mirror the phone sends two videos, so it gets warmer.

## Quick Share (phone → Mac, no cable)
Choose **10 minutes**, **1 hour**, **Until quit** or **Always** under Quick Share. The line under it shows the name the Mac is visible under.
On the phone: **Share → Quick Share →** your Mac. A small card appears in the top-right corner of the Mac's
screen; click **Accept** and the file is saved in Downloads.

- Phone and Mac must be on the **same Wi-Fi**. The phone's own hotspot is not enough (a first user tried,
  2026-10-13: the Mac did not show up). A guest network keeps
  devices apart, so it won't work there.
- It needs nothing on the phone: no USB debugging, no cable, and it works with a phone that has never been
  plugged in.
- It starts **Off**. Only **Always** survives relaunch, including an existing enabled preference from 1.5. Timed expiry closes pending requests and lets accepted transfers finish. Choosing Off manually also stops active transfers.
- **Nothing is saved until you click Accept**, for every share. The card shows who is sending, what, and a
  4-digit code; if the phone shows a code too, the two should match. The card never takes the keyboard away
  from the app you are typing in, and Return never accepts.
- Files go to Downloads. A file that is already there is never replaced ("photo (2).jpg"), and a transfer that
  breaks off, is stopped or is cancelled leaves no half file behind.
- Shared text and links are put on the clipboard; web links get an **Open Link** button.
- Received files are marked as downloads, so macOS checks an app or script before its first run.
- The other way round, Mac → phone, is **Send to Phone** (next section).
- Not taken: Wi-Fi passwords and apps shared with Quick Share.

How it works, in one paragraph: the Mac announces itself with Bonjour (service `_FC9F5ED42C8A._tcp`) and
listens on a port macOS picks. The phone connects, both sides do Google's UKEY2 key exchange (P-256), and
everything after that is encrypted (AES-256-CBC) and signed (HMAC-SHA256). The code is in the
`QuickShare*.swift` files; the protocol is described in the notes of the open-source NearDrop project
(https://github.com/grishka/NearDrop, public domain), which this was written from.

## Send to Phone (Mac → phone)
Panel → **Send to Phone** (⌘D). The panel closes and the window stays in front of the mirror. Drop files in, or
switch to **Text or link** and paste something.

**The phone is connected** (its name is in the window): click **Send**. Nothing to scan or to tap on the phone, so it
can stay in your pocket. Files go into its Downloads folder through the same connection the mirror uses, and nothing
there is replaced. A link opens in the phone's browser. A text goes on the phone's clipboard: touch and hold a text field there and tap Paste.

**From Finder and other apps:** right-click one or more files → **Send to Android** (it may be under Quick Actions or Services). In other
apps, select a text or a link, right-click → **Send Text to Android**. The window opens with everything in it, and nothing is
sent before you click there. (macOS's own Share menu can't have an entry: that needs a paid Apple developer account.)

**Any other phone**, with its own Quick Share. Either:

- **Scan the QR code** in the window with the phone's camera. The phone opens its own Quick Share and the
  transfer starts by itself. This needs a recent Quick Share (Google added the QR code to it in 2024); or
- pick the phone under **Nearby**. A phone only shows up there while its Quick Share is open and set to share
  with everyone: phones normally wait for a Bluetooth signal that macOS doesn't let apps send.

To scan with a phone that is in Pocket mode, click **Scan with My Phone**: its screen lights up and its camera opens,
while the mirror carries on. It goes dark again when you close the window.

Quick Share needs the same Wi-Fi, but no cable and no USB debugging. The window shows a 4-digit code; if the phone shows one too, they should
match. Files land in the phone's Downloads folder. Folders have to be compressed first, and one share holds up
to 500 files.

- The Mac only looks for phones while this window is open, and only connects to addresses on the local network.
- The phone sees this Mac's name (System Settings → General → Sharing) and the names and sizes of the files.
- The QR code holds a key that is made fresh each time the window opens. With it the phone checks that the
  Mac talking to it is the one whose screen it scanned. If two devices claim to have scanned the code, nothing
  is sent until you choose one.

## Copy and paste between Mac and phone
- In the mirror window, **⌘C** and **⌘V** work as you know them.
- The other ⌘ keys there are scrcpy's: ⌘B Back, ⌘F full screen, ⌘R turns the phone's screen, ⌘P is its power button. **⌘Z pauses
  the picture** and ⇧⌘Z brings it back; to undo something on the phone press Control-Z. Letters that don't arrive (€, Hindi and others)
  need **Real keyboard mode** (Settings → Mirroring).
- **Copy from Phone** (⌃⌥⌘C) copies what is selected on the phone to this Mac. **Paste to Phone** (⌃⌥⌘V) puts the Mac's text on the phone
  and, while it is mirrored, in where the cursor is. Both only when you ask, and only texts.
- **Share the clipboard while mirroring** (Settings → Tools) does it by itself, both ways. It is **off** until you switch it on:
  until 1.6 the mirror always did this, which could carry a password along. While it is on, the panel says so. What password managers
  mark as secret stays on the Mac; Android doesn't say when a text is secret, so switch it off before copying passwords there.
- macOS may ask whether Phone Mirror may paste from other apps. Nothing that was copied is kept or written down.

## Phone notifications (Alerts, Android 11+)
Panel → **Alerts**. The first time, the app says what it does and asks; then macOS asks whether Phone Mirror may
show notifications. From then on, new notifications on the connected phone show up on the Mac.

- Click one to open that app of the phone on the Mac. **Mute This App** is on the notification itself; Settings →
  General unmutes, and can hide the text of messages (you then only see which app it was).
- Read or swipe one away on the phone and it leaves the Mac too. Switching Alerts off, or quitting, clears them.
- Not shown: silent notifications, music and downloads, and anything that arrives while the phone is on Do Not
  Disturb. What was already on the phone when you switch it on isn't replayed.
- Privacy: messages and bank codes can appear on this Mac's screen, so think about who can see it. How it works: every
  5 seconds the app runs one fixed, read-only command on the phone (`dumpsys notification`) over the same USB or
  Wi-Fi connection as mirroring. It keeps the result in memory only and sends it nowhere. macOS itself keeps the ones it
  shows in Notification Center until they are cleared.
- A message can't pretend to be from another app: every entry has to match the phone's own list of notifications.

## Pair without a cable (Android 11+)
Menu bar icon → **Connect Phone → Pair over Wi-Fi** opens a window with a QR code. On the phone:
Settings → Developer options → turn on **Wireless debugging** (tap Allow) → **Pair device with QR code**, and
point the camera at the Mac's screen. A few seconds later the phone is connected, with no cable at all.

- Phone and Mac must be on the same Wi-Fi (not a guest network). Developer options must be on (see Getting Started). Xiaomi, POCO and Redmi keep them under Settings → Additional settings.
- No camera, or the code won't scan? Choose **Pairing code** in the window, tap **Pair device
  with pairing code** on the phone, and type the six digits. The Mac finds the phone by itself; if it
  doesn't, type the "IP address & Port" the phone shows as well.
- The pairing is remembered on both sides. Next time: turn on Wireless debugging on the phone and click
  **Mirror Phone**; the Mac finds the phone by itself.
- **Disconnect Wireless** (and "Turn off wireless debugging on quit" in Settings) switches the phone's Wireless debugging
  off again.
- How it works: the QR code holds a name and a password the app makes up each time the window opens. The
  phone announces itself on the Wi-Fi under that name; adb sees it (`adb mdns services`), the app runs `adb pair`
  with the password, and adb connects to the phone by itself. This is Android's own encrypted wireless
  debugging, the same as Android Studio uses. (Built on 2026-11-26 with adb 37.0.3; checked with a pretend
  phone, not yet with a real one.)

## Screenshots and recordings
- **Screenshot** saves a full-size picture of the phone's screen on the Mac's Desktop, named like the
  Mac's own screenshots ("Phone Screenshot 2026-11-26 at 14.03.12.png"). It works with or without mirroring
  and saves nothing on the phone. The first time, macOS may ask whether Phone Mirror may use the Desktop.
  **Copy Screenshot** puts it on the clipboard instead, without a file.
- **Record** records the mirror into the Movies folder ("Phone Recording … .mp4"), with
  the phone's sound when **Audio** is on. If the mirror is already running it closes and comes back in about
  two seconds with recording on. While it records, the menu bar icon is a red-dot circle, and the panel and the toolbar show the time.
  **Stop** saves the video and the mirror carries on; closing the mirror window also ends the recording.
- **Pause** ends the running video file and going on begins another one, so the mirror restarts for a moment both times.
  At the end the parts become one video, picture for picture, without encoding anything again. If they don't fit together (the phone was
  turned in between), all parts stay as videos of their own, and the card says so. Turning the phone while it records also begins another video.
- A small **preview** comes up in the corner afterwards: drag it into another app, copy, share or open it. It goes away by itself.
- **Captures** lists the newest 50. The list keeps the kind, the date and a link to each file, never the picture; clearing it never deletes a file.
- Settings → Tools: other **folders**, a **countdown** of 3, 5 or 10 seconds, no preview, no list.
- Apps that hide their screen (banking apps, some video apps) come out black, as in the mirror itself.

## Copy Text
Panel → **More → Copy Text** (⌃⌥⌘T) takes a still of the phone's screen and reads the words in it, also in apps that don't let you
select anything. Copy all of it or a part; drag over the picture to read only that area. Phone numbers, links and email addresses
can be copied one by one. macOS's own text recognition does the reading, on this Mac; the still is forgotten when the window closes.
The very first time after installing, macOS may need up to a minute to get it ready.

## Present
Panel → **More → Present** (⌃⌥⌘P) shows the phone in a clean window, or on a whole display, for a lesson, a talk or a
screen share: a frame around the phone if you like, a background you choose, and controls that hide by themselves.

- **Pen, highlighter, arrows, eraser**: they are drawn on the Mac only, and stay in place when the window changes its size.
- **Show where I touch** and **Highlight the pointer** help people follow. The mirror window hides meanwhile and comes back.
- The **eye** button lists what other people can see during a screen share, and what they can't.
- Quick Share questions still come up during a presentation. Choose **Off** first if nobody should see them.

## The phone's camera
Panel → **More → Camera** shows the phone's back or front camera in a Mac window, or records it into your Movies folder
(with the phone's microphone). Android 12 or newer. The phone shows its green camera dot the whole time. Settings → Tools has the
picture size, 60 pictures a second where the phone can do it, how the phone is held, and swapping left and right.
It is a window, not a webcam: Zoom, FaceTime and other apps can't pick it as a camera. That part is built
(`CameraExtension/`), but macOS only accepts it from apps signed with a paid Apple developer account; see `Scripts/build_camera_extension.sh`.

## Phone apps on the Mac
Panel → **Apps** → **Load Phone Apps** reads the phone's app list (a few seconds; it's kept until you quit).
Search the list and pick an app: it opens in **its own Mac window** while the phone's own screen carries on with something
else. Up to four at once. Closing the window closes the app's display.

- **Pin** up to ten apps (the pin next to each name) and they stay in the panel, one click away. Drag them into another order, or
  use ⌥← and ⌥→.
- **In the Dock**: **⋯ → Add to Mac…** makes a small launcher with the app's name and icon in `~/Applications/Phone Mirror Apps`. Drag it to the Dock
  or find it with Spotlight; a click opens the app in its window, and starts Phone Mirror if needed. **Dock Apps** under More lists and removes them.
  While the window is open, the Dock shows a second icon: the window belongs to scrcpy.
- **Workspaces** (under More): up to four apps that belong together, each window at its place. One click opens them all, and they
  stand in the panel. **New → From the Open Windows** saves what is open right now.
- **In the mirror** (at the top of the list) goes back to the old way: the app opens on the phone's own screen, in the mirror.
- **Shape** (below the list): *Phone* (like a phone screen) or *Tablet* (wide enough for large-screen layouts).
- After a lost connection the panel offers to open the same windows again.
- Needs Android 10 or newer. Some apps refuse to run on a second display, or show themselves on the phone's
  screen instead: that is up to the app and the phone. Open those in the mirror.
- The phone's sound plays through the first window only, and only if nothing is being mirrored.
- **Icons** are read from the apps on the phone, in small pieces and only for what is on the screen. The names of pinned apps, and the icons of pinned
  and added ones, are kept on this Mac; the list itself is not.

Each window is a scrcpy process of its own (`--new-display`, `--start-app`); see `PhoneWindows.swift`.

## Why these settings? (measured)
Measured on a POCO X4 Pro (Snapdragon 695, Android 13) with `Tools/latency_bench.py`, over a 2.4 GHz home router:
- The phone's **hardware encoder** (`c2.qti.avc.encoder`) is used. It can encode at most 1920×1088, so scrcpy's
  full-size default (1080×2400) fails once and scrcpy falls back to a smaller size by itself.
- The biggest lag cause was the **network**: phone → router → Mac is two wireless trips on the same crowded 2.4 GHz
  channel. Usable speed was only ~15–18 Mbps, and ping to the phone jumped between 5 ms and 190 ms.
- **Constant bitrate** made the most difference: in variable mode, "6 Mbps" actually sent ~9.7 Mbps while
  scrolling and caused lag spikes (37 late frames vs 4 at 4 Mbps constant).
- **Smaller is faster**, but only by a little (and much less sharp, see the test of 2026-12-22 below): at 4 Mbps, frames arrived ~5 ms after capture at 800 px vs ~14 ms at 1024 px and
  ~20–27 ms at 1280 px (typical scrolling frame, relative to the fastest frame).
- **Keep the 60 fps cap**: without it the phone tries ~100 fps, the encoder falls behind, and latency grows by ~130 ms.
- The encoder hints (`priority=0`, `latency=1`, Qualcomm's low-latency mode) made no measurable difference on this
  phone (its encoder already sends each frame immediately); they're kept because they help on other phones.

Added later, following from the same measurements (not yet re-measured on the phone):
- **Best (USB)** is capped at 60 fps too, for the same reason as above.
- Over Wi-Fi, mouse movement above the window without a click is no longer sent to the phone
  (`--no-mouse-hover`): those messages used the same crowded air as the video. Clicks, drags and scrolling are
  unchanged.

### Measured again on 2026-10-13 (same phone, the app's own scrcpy 5.0 for the last line)
Three runs each, the numbers are medians. "Tap" is the time from sending a tap until the frame that shows it
arrives on the Mac; the tool's own way of sending a tap is slow, so real use is quicker than this number.
"Video" is how much later than the fastest frame a typical frame arrives while scrolling.

| Connection and setting | Tap | Video | Frame rate |
|---|---|---|---|
| USB, as the app does it (H.264, 488×1088) | 98 ms | 10 ms | 59.5 fps |
| USB, H.265 at the same size | 98 ms | 10 ms | 59.5 fps |
| USB, larger picture (576×1280) | 104 ms | 15 ms | 58.8 fps |
| USB, 1600 px or 1920 px | 108–115 ms | 52 ms | 58–59 fps |
| Wi-Fi (2.4 GHz router), "Low latency" as the app does it | 93 ms | 5 ms, 27 ms when the network is busy | 58.9 fps |
| Wi-Fi, H.265 at the same bitrate | 95 ms | 6 ms, 37 ms when busy | 58.1 fps |
| Wi-Fi, 2 Mbit/s (H.264 or H.265) | 108–129 ms | 5–35 ms | 56–58 fps |

What follows from it:
- **Nothing was faster than the settings the app already uses**, on the cable or on Wi-Fi. H.265, lower
  bitrates and bigger pictures were all equal or slower, so the presets are unchanged.
- Over Wi-Fi the picture is as quick as over the cable while the network is calm. The lag that remains comes
  and goes with the network (the same setting gave 5 ms in one run and 27 ms in the next).
- The app's own scrcpy 5.0 decodes on the Mac's hardware (VideoToolbox) and held 51–61 fps while scrolling.
- **Connecting from the Mac (`--force-adb-forward`) is now always used.** scrcpy's default direction failed
  with "Server connection failed" in 7 of 10 starts over the cable while wireless debugging was also on (the
  state right after Go Wireless, before the cable is unplugged). The other direction worked every time: on
  the cable, on Wi-Fi, and with both.

### Measured on 2026-12-22: how sharp is the picture? (same phone, 2.4 GHz router, 48 runs)
"Sharpness" compares the video with an exact screenshot of the phone (SSIM, 1.0 = identical), after scaling both to
the phone's own size. "Extra delay" is for the quickest frames, compared with 800 px at 4 Mbps.

| Setting (constant bitrate, 60 fps) | Runs | Sharpness, still | Sharpness, scrolling | Extra delay |
|---|---|---|---|---|
| 800 px, 4 Mbps (Auto until 1.6.2) | 14 | 0.77 | 0.79 | 0 |
| 1024 px, 2 Mbps | 1 | 0.88 | 0.85 | −1 ms |
| **1280 px, 4 Mbps (Auto on normal Wi-Fi)** | 3 | 0.93 | 0.91 | +8 ms |
| **1600 px, 8 Mbps (Sharp)** | 4 | 0.95 | 0.95 | +14 ms |
| 1920 px, 12 Mbps | 1 | 0.97 | 0.96 | +20 ms |

- **The size of the picture decides how sharp it is.** 1280 px needs no more data than the old 800 px.
- H.265 and the encoder hint `operating-rate` made no useful difference. Variable bitrate made the frames bigger.
- The Wi-Fi stalled for every setting (265 pauses of more than 150 ms in 48 runs), and frame rates ranged from 25 to
  55. No picture setting cures that; 5 GHz, Hotspot Mode or the cable does.
- Limits of this test: a second mirror was running the whole time, the screen showed the phone's dark Settings list,
  and the cable wasn't tested. scrcpy left to itself sends only 488×1088 over the cable on this phone, because the
  encoder refuses the full 1080×2400; that is why every preset now names a size.

## Getting the lowest lag
1. **USB cable** is always best.
2. **Hotspot Mode** is the best wireless option: the phone talks to the Mac directly (one wireless trip, no
   router). Set the phone's hotspot band to **5 GHz** (Settings → Connection & sharing → Portable hotspot →
   Set up portable hotspot → AP band). Note: the Mac uses the phone's mobile data while on its hotspot.
3. On a home router, use a **5 GHz** network for both phone and Mac.
4. Macs pause Wi-Fi briefly and regularly for AirDrop/Handoff (small periodic spikes). If you see regular
   stutters, setting AirDrop to "Receiving Off" in Control Center may help.

## Rebuild / reinstall
```bash
cd ~/PhoneMirror
./build.sh
```
This compiles (`swift build -c release`), makes `build/Phone Mirror.app` with its icon and the engine inside,
signs it ad-hoc with the hardened runtime, and copies it to `/Applications` (or `~/Applications`).

## The download and the website
```bash
./release.sh               # → dist/Phone-Mirror.dmg, the file other people download
Scripts/serve_site.sh      # builds the website and shows it at http://localhost:8080 (this Mac only)
```
- `release.sh` builds the app with the engine inside: it downloads the official scrcpy release and Google's
  own adb (Android SDK Platform-Tools, newer than the adb inside the scrcpy release), checks both SHA-256
  fingerprints and adb's Google signature, and puts them in `Contents/Helpers`. To move to newer versions,
  change the versions and fingerprints at the top of `Scripts/fetch_engine.sh` (it says where to find them).
  `ADB_SOURCE=scrcpy ./build.sh` uses the adb that comes inside the scrcpy release instead, if a new adb
  ever misbehaves.
- The website is made for **phonemirror.in**. Its pages are in `website/pages/` (home, download, setup guide,
  privacy and security), the shared top and bottom in `website/layout.html`, the look in
  `website/static/assets/site.css`. `website/build.py` puts them together, fills in the version, size and
  fingerprint of the current download, and writes the finished site, download included, to `dist/site/`.
  That folder is what gets uploaded to a web host. No trackers, no outside files. The look is off-white
  paper with frosted-glass panels; the colours and the glass are the variables at the top of `site.css`.
  Headings use the Instrument Serif typeface, hosted with the site (`assets/fonts/`, with its open licence).
- After changing the app: `./release.sh`, then `Scripts/serve_site.sh` (or `python3 website/build.py`), so the
  site shows the new version and fingerprint.
- The video at the top of the home page is two files in `website/static/assets/video/`: `hero-loop` (short,
  silent, plays by itself) and `film-720p.mp4` (the full film with music, loaded only when someone presses
  "Play with sound"). Replace a file and rebuild to change it.
- The download is **not notarized by Apple** (that needs the paid Apple Developer Program). People who
  download it approve it once in System Settings → Privacy & Security → Open Anyway; the site's download page
  shows the steps and the security page explains how to check the file. If a Developer ID is ever added:
  `SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE="phone-mirror" ./release.sh`
  signs it and sends it to Apple, and the approval steps can come off the site.
- The link-preview picture is `website/static/assets/og.png`, made from `website/_og.html` with:
  `"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --hide-scrollbars
  --window-size=1200,630 --screenshot=website/static/assets/og.png "file://$PWD/website/_og.html"`
- What search engines and AI assistants read: each page's title and description are the first lines of
  its file in `website/pages/`. `build.py` also writes, at the end of every page, a description of it in
  schema.org form (the app, the questions and answers, the guide's steps), and it takes the questions and
  the steps from the page's own words, so the two cannot drift apart. The same block at the top of a page
  switches these on (`schema:`, `crumb:`, `howto:`, `robots:`; explained in `build.py`). The build writes
  `sitemap.xml`, `robots.txt` and `llms.txt` (the app in plain words for AI assistants, from
  `website/llms.txt`). There is no price and there are no ratings anywhere in it, on purpose.

To check the code without a phone, run `swift test`. The tests use a pretend phone (a small script that answers
adb's file commands from a temporary folder), so they never touch a real one.

### Putting the website online
The site is plain files, so any static host works. This repository is set up for Vercel:

1. `Scripts/publish_site.sh` builds the site and copies the finished result into `public/`.
2. Commit and push. Vercel serves the `public/` folder as it is (`vercel.json` says so: no framework,
   no build step), and updates about a minute after every push.
3. `Scripts/tell_search_engines.sh` tells Bing and the other IndexNow search engines that the pages
   changed. Google is not part of that: add the sitemap once in Google Search Console.

The pages load Vercel Web Analytics (`/_vercel/insights/script.js`, in `website/layout.html`), which counts
visits anonymously once it is switched on in the Vercel dashboard (Analytics → Enable). The app's own
anonymous usage count is described under "Usage count" below.

The download (`public/download/Phone-Mirror.dmg`) is part of that folder, because it can only be built
on a Mac. After a new version of the app: `./release.sh`, then `Scripts/publish_site.sh`, then commit
and push.

## Usage count
Since version 1.4 the app tells [TelemetryDeck](https://telemetrydeck.com) how many copies are in use, so the
maker knows whether anyone uses it. At most once a day for each kind of event, one HTTPS request
(`Sources/PhoneMirror/UsageCount.swift`, Apple frameworks only, no SDK):

- **opened** (`TelemetryDeck.Session.started`): a copy ran that day;
- **mirrored** / **Quick Share received**: that feature was used that day (no count, no file names or sizes);
- **new install** (`TelemetryDeck.Acquisition.newInstallDetected`): once per Mac.

Each carries only the app version and build, the macOS version and the chip type, under a random number made
on the Mac and hashed with SHA-256 before it is sent. Nothing about the person, phone, network, screen or files.
A request that fails is tried again later (at the next launch, or within an hour), never in a loop.
"Send anonymous usage counts" in Settings switches it off and deletes the random number.

- The app ID goes in `Resources/Info.plist` (`PMUsageCountAppID`). Empty: nothing is ever sent.
- `./build.sh` marks the copy it installs on this Mac as test data (`PMUsageCountTestMode`), so the owner's own
  use stays out of the real numbers. `./release.sh` builds the public download without that mark.
- The numbers: sign in at [dashboard.telemetrydeck.com](https://dashboard.telemetrydeck.com) and open the app.
  To see the owner's own copy, switch the dashboard to Test Mode.

## Supporting Phone Mirror
Once Phone Mirror has worked for you, there is a **Support Phone Mirror** button right below **Mirror Phone**. It opens
the payment page (at Razorpay, `pages.razorpay.com/phonemirror`) in your browser. The app itself sends nothing there
and never sees a payment.

At most once every seven days a small card asks for support, too. It comes when something has just worked: a mirror or an app window
that ran for half a minute or longer has been closed, or a transfer has finished and its window is gone. It never comes
while you mirror, connect or transfer something, right after an error, or on the day of the thank-you note. It stays in
front of other apps until you answer, and it does not take the keyboard. **Remind Me Later** closes it for a week. The app
can't see whether a payment went through, so after the page was opened, the next card asks. **Already Supported** and
**Don't Show Again** both end the cards on this Mac. Everything in the app works the same with or without support.

On the Mac the app keeps four things about this: the day of the last card, whether the page was opened, whether you said
that you have supported, and whether you said not to ask again. None of it is sent anywhere. (`SupportCard.swift`)

## Updating
The app never downloads or installs anything by itself. Since 1.5 it **tells** people about a new version
(`Sources/PhoneMirror/UpdateCheck.swift`), and from 2.0 on it can install it after a click on **Update Now**
(`Sources/PhoneMirror/Updater.swift`, below):

- At most once a day (15 seconds after launch, then on the hourly timer) it reads
  `https://www.phonemirror.in/version.json`: a plain GET with the User-Agent "PhoneMirror", no cookies, no
  cache, redirects not followed, at most 16 KB. Nothing about the person or the Mac is sent.
- The file is checked strictly (version format, build number, at most 8 news lines of 140 characters, plain
  text only). No address is ever taken from it: the download's address and its page are fixed in the app.
- When its `build` is higher than the app's own `CFBundleVersion`, the app shows the **update window**: what is
  new, with **Update Now** and **Download by Hand** (the page, then the steps to quit, replace and reopen). It never opens in the
  middle of a mirror (it waits until the mirror ends) or over another of the app's windows. **Later** keeps it
  quiet for 3 days, for that version only. A version marked `"important": true` (a security fix) gets a firmer
  orange note and **Remind Me Tomorrow** instead.
- Until the update is installed, the menu bar icon carries a small arrow and the panel shows
  "Update to Phone Mirror …". **Settings → General → Check for Updates…** looks right away (and opens the download page if the
  site can't be reached). **Notify me about updates** in Settings switches the daily look off.
- Copies older than 1.5 have no check: their **Check for Updates…** opens the download page, which shows
  "New in …" near the top.

**What Update Now does.** It downloads `https://www.phonemirror.in/download/Phone-Mirror.dmg` (no redirects, no
cookies, never more bytes than announced) into a private temporary folder and installs it only if all of this holds:
- `version.json` carries a signature (Ed25519) made with the **update key**, over the version, the build, the size
  and the SHA-256 of the download. The app has the public half built in. A break-in at the website is not enough to
  get another program installed.
- The file has exactly that size and that SHA-256.
- The app inside has Phone Mirror's bundle ID, the announced version and build, an unbroken code seal, and runs on
  this macOS.
- Nothing is going on: no mirror, no phone window, no copy, no share.

Then the new app takes the old one's place in one step (`renamex_np`), starts, waits until the old one has quit and
says that it is ready. Wireless debugging is left as it is for this one quit. If anything goes wrong, the installed app
stays as it was and the window says why and offers the page. macOS itself doesn't look at the new version again
the way it does with a download from the browser; the app's own signature check takes that place. A copy in a folder
this account can't change (or one that still runs from the disk image) only offers the page.

**The update key** is in `~/Library/Application Support/Phone Mirror Release/update-key` on the maker's Mac, made
once with `swift Scripts/release_key.swift make`. It is never in this repository. **Keep a copy in a safe place.**
If it is lost, people update by hand once more (to a version with a new key); if somebody else gets it, make a
new one and publish a new version. `./release.sh` signs the download into `dist/update.json`, and
`website/build.py` copies that into `version.json`. The copy `./build.sh` installs is marked as test data for the
usage count; after Update Now it is the public build, without that mark.

**Releasing a new version:** raise `CFBundleShortVersionString` and `CFBundleVersion` in
`Resources/Info.plist`, write what is new in `website/whats-new.json` (the site build refuses to run if its
version doesn't match; set `"important": true` only for a security fix), then `./release.sh`,
`Scripts/publish_site.sh`, commit and push, then `Scripts/github_release.sh` (the same download and its
fingerprint on GitHub Releases) and `Scripts/tell_search_engines.sh`. `version.json` and the download page's "New in …" are made from
that file, so the app, the page and the download always agree. People see the update window within a day.

## Uninstall
1. In **Settings → General**, turn off **Launch at login**, then choose **Quit** in the panel.
2. Delete the app, the phone apps it put on your Mac, and its settings:
```bash
rm -rf "/Applications/Phone Mirror.app"
rm -rf ~/Applications/"Phone Mirror Apps" ~/Library/Caches/in.phonemirror.app
defaults delete in.phonemirror.app
```

## Project layout
| File | What it does |
|---|---|
| `Sources/PhoneMirror/PhoneMirrorApp.swift` | Menu bar icon and panel visibility |
| `Sources/PhoneMirror/ControlGlass.swift` | Native glass surfaces, accessibility and fallback materials |
| `Sources/PhoneMirror/MenuContent.swift` | Panel actions, connection controls, Quick Share and quality |
| `Sources/PhoneMirror/PreferencesWindow.swift` | Settings and diagnostics |
| `Sources/PhoneMirror/AppState.swift` | Status, saved settings, Mirror action, Auto preset, encoder fallback |
| `Sources/PhoneMirror/AppState+Wireless.swift` | Go Wireless, Hotspot Mode, Disconnect Wireless |
| `Sources/PhoneMirror/AppState+Quality.swift` | When and how the connection quality is measured |
| `Sources/PhoneMirror/AppState+Phone.swift` | Take Screenshot, the battery line, Open an App |
| `Sources/PhoneMirror/WirelessPairing.swift` | Pair Without Cable: the QR code, the pairing steps and its window |
| `Sources/PhoneMirror/ThankYouWindow.swift` | "A Note from Divas": the thank-you, when it is shown, its window |
| `Sources/PhoneMirror/SupportCard.swift` | Support Phone Mirror: the button, the card, and when it may come up |
| `Sources/PhoneMirror/UpdateCheck.swift` | The daily look for a new version, and the update window |
| `Sources/PhoneMirror/Updater.swift` | Update Now: the download, its signature and checks, the swap and the restart |
| `Scripts/release_key.swift` | The update key: makes it, and signs a download with it |
| `website/whats-new.json` | What is new in the current version: the update window and the download page read it |
| `Sources/PhoneMirror/StreamSettings.swift` | Presets → scrcpy options; parsing encoder lists and FPS lines |
| `Sources/PhoneMirror/ConnectionQuality.swift` | Good/OK/Poor rules, ping parsing, safe `/sbin/ping` runner |
| `Sources/PhoneMirror/MacNetwork.swift` | The Mac's Wi-Fi band and router address (read locally from macOS) |
| `Sources/PhoneMirror/ADB.swift` | Safe wrappers around adb commands and output parsing |
| `Sources/PhoneMirror/ScrcpyRunner.swift` | Starts/stops scrcpy; reads its log live (for FPS) |
| `Sources/PhoneMirror/FilesWindow.swift` | The Phone Files window: the file list and its drag and drop |
| `Sources/PhoneMirror/FileBrowser.swift` | What that window shows: the current folder, the copy status |
| `Sources/PhoneMirror/FileTransfers.swift` | Copies files one at a time; never replaces a file; Stop |
| `Sources/PhoneMirror/PhoneFiles.swift` | Phone folders and files; the adb file commands (list, push, pull) |
| `Sources/PhoneMirror/ProcessRunner.swift` | Runs programs without a shell, with timeouts |
| `Sources/PhoneMirror/ToolLocator.swift` | Finds adb/scrcpy: inside the app (if its code seal is intact), else Homebrew; ping from `/sbin` |
| `Sources/PhoneMirror/SetupWindow.swift` | The Getting Started window |
| `Sources/PhoneMirror/QuickShareReceiver.swift` | Quick Share: the listener, the Bonjour announcement, who is let in |
| `Sources/PhoneMirror/QuickShareConnection.swift` | Quick Share: one phone's share from connecting to the saved files; cleaning of names |
| `Sources/PhoneMirror/QuickShareCrypto.swift` | Quick Share: the key exchange and the encrypted channel (CryptoKit, CommonCrypto) |
| `Sources/PhoneMirror/QuickShareMessages.swift` | Quick Share: the messages that are read and written |
| `Sources/PhoneMirror/QuickShareWire.swift` | Quick Share: the small Protocol Buffers reader and writer |
| `Sources/PhoneMirror/QuickShareWindow.swift` | Quick Share: the accept / progress / result card |
| `Sources/PhoneMirror/QuickShareSender.swift` | Send to Phone: one transfer from connecting to the last byte; the QR code's key |
| `Sources/PhoneMirror/PocketMode.swift` | Pocket mode: the line that keeps the phone dark and awake, and the lock for when that line ends |
| `Sources/PhoneMirror/PhoneInHand.swift` | Use Phone and Make It Dark; opening the phone's camera, its Downloads or a link |
| `Sources/PhoneMirror/SendWindow.swift` | Send to Phone: its window, and finding phones nearby |
| `Sources/PhoneMirror/PhoneAlerts.swift` | Alerts: reading the phone's notifications and showing the new ones |
| `Sources/PhoneMirror/PanelTools.swift` | Where each tool appears: panel, toolbar, the More page, and the coloured warnings |
| `Sources/PhoneMirror/Tools.swift` | The list of tools: every area of the app adds its own, and the panel, toolbar and shortcuts read it |
| `Sources/PhoneMirror/MacTools.swift` | Your phone on this Mac: Mini Mirror, workspaces, Dock apps and icons, put together |
| `Sources/PhoneMirror/MiniMirror.swift` | Mini Mirror: its window, its bar, corners and sizes (`MiniMotion.swift`: how it moves) |
| `Sources/PhoneMirror/PhoneLink.swift` | The app's own line to the phone: picture, touches, keys, clipboard (`SteadyLink.swift` opens it again after a drop) |
| `Sources/PhoneMirror/PhoneScreenView.swift` | Shows the picture of such a line and turns clicks, scrolling and typing into touches and keys |
| `Sources/PhoneMirror/PhoneWindows.swift` | Phone apps in their own windows (`WindowPlaces.swift`: where each one goes) |
| `Sources/PhoneMirror/Workspaces.swift` | Workspaces: saving, arranging and opening several app windows |
| `Sources/PhoneMirror/DockApps.swift` | Dock Apps: makes, lists and removes the launchers; `Launcher/main.m` is the launcher itself |
| `Sources/PhoneMirror/AppIcons.swift` | The real icons of the phone's apps: reads, keeps and forgets them (`ApkIcon.swift`, `ApkResources.swift`: the formats) |
| `Sources/PhoneMirror/AppsPage.swift` | The panel's list of apps and the pinned ones |
| `Sources/PhoneMirror/PhonePicker.swift` | Several phones: choosing one, and the settings of each model |
| `Sources/PhoneMirror/ShareTools.swift` | Files and sharing: Recent Photos, the clipboard and Finder, put together |
| `Sources/PhoneMirror/RecentPhotos.swift` | Recent Photos (`PhoneThumbnails.swift`: the small pictures, `PhoneGrid.swift`: the grid) |
| `Sources/PhoneMirror/FilePreviews.swift` | Previews with Quick Look, from temporary copies (`PrivateFolder.swift`) |
| `Sources/PhoneMirror/SmartClipboard.swift` | Copy from Phone, Paste to Phone, and sharing the clipboard while mirroring |
| `Sources/PhoneMirror/FinderShare.swift` | "Send to Android" in Finder and other apps |
| `Sources/PhoneMirror/PhoneSending.swift` | Send to Phone: what is sent, to whom, and its steps |
| `Sources/PhoneMirror/ActionNotice.swift` | The few words low on the screen that say what a shortcut just did |
| `Sources/PhoneMirror/CaptureTools.swift` | Capture: screenshots, recordings, Copy Text, Present and the camera, put together |
| `Sources/PhoneMirror/Recording.swift` | A recording while it runs: time, pause, countdown (`VideoJoiner.swift`: its parts become one video; `VideoSplitter.swift`: a turned phone becomes several) |
| `Sources/PhoneMirror/Captures.swift` | The list of the newest screenshots and recordings (`CaptureCard.swift`, `CapturesWindow.swift`) |
| `Sources/PhoneMirror/CopyText.swift` | Copy Text (`TextReader.swift`: macOS's text recognition, `AreaPicker.swift`: marking a part) |
| `Sources/PhoneMirror/Presentation.swift` | Present (`PresentationStage.swift`, `PresentationViews.swift`, `Annotations.swift`: the drawings) |
| `Sources/PhoneMirror/PhoneCamera.swift` | The phone's camera in a window (`CameraChoices.swift`: its settings) |
| `Sources/PhoneMirror/Webcam.swift` | The phone as a webcam. Not offered in the download: macOS needs a paid developer signature (`Webcam*.swift`, `CameraExtension/`) |
| `Sources/PhoneMirror/MirrorToolbar.swift` | The toolbar next to the mirror |
| `Sources/PhoneMirror/Shortcuts.swift` | Keyboard shortcuts that work in every app |
| `Sources/PhoneMirror/AppState+Reconnect.swift` | Finding a lost phone again |
| `Sources/PhoneMirror/PanelNotices.swift` | The short status lines at the bottom of the panel |
| `Sources/PhoneMirror/AppState+QuickShare.swift` | Quick Share: the switch in the menu |
| `Sources/PhoneMirror/Validation.swift` | Private-LAN IP, port, serial, encoder-name, phone-path, app-name and pairing-code checks |
| `Sources/PhoneMirror/UsageCount.swift` | The anonymous usage count (once a day, can be switched off) |
| `Sources/PhoneMirror/FriendlyError.swift` | Plain-English error alerts and "Show Details" |
| `Scripts/make_icon.swift` | Draws the app icon |
| `Scripts/build_camera_extension.sh` | Builds the webcam part, for a build with a paid developer signature (`WEBCAM=1`) |
| `Scripts/fetch_engine.sh` | Downloads the official scrcpy release and Google's adb, and checks their fingerprints |
| `release.sh` | Builds the download for other people (`dist/Phone-Mirror.dmg`) |
| `website/` | The website for phonemirror.in: pages, layout, styles, and `build.py` that assembles them |
| `Scripts/serve_site.sh` | Builds the website and serves it on localhost |
| `Scripts/github_release.sh` | After a release: the download and its fingerprint on GitHub Releases too |
| `Scripts/tell_search_engines.sh` | After a push: tells Bing and the other IndexNow search engines that the pages changed |
| `Resources/Licences` | Licence texts of the libraries inside scrcpy, shipped inside the download |
| `Scripts/fetch_library_sources.sh` | Gets the source code of those libraries for the GitHub release |
| `Resources/THIRD-PARTY-NOTICES.txt` | Credits and licences for scrcpy and adb, shipped inside the download |
| `Tests/PhoneMirrorTests/` | Checks that run on the Mac without a phone (`swift test`); `SecurityTests.swift` is the fuzzing |
| `SECURITY.md` | How to report a security problem, and how the app is built to be safe |
| `Tools/latency_bench.py` | Developer tool: measures latency/jitter of scrcpy settings on a real phone |
| `Tools/quickshare_fake_phone.py` | Developer tool: a pretend Android phone that sends or receives with Quick Share, written separately from the app (Python, Google's own message definitions) |
| `website/make_images.py` | Makes the small and WebP copies of the site's pictures (needs Pillow) |

## Troubleshooting

**"Phone not found"**
- Plug in the cable, unlock the phone, and check for an "Allow USB debugging?" popup.
- For Wi-Fi: Mac and phone must be on the *same* network (not a guest network). After the phone restarts,
  wireless mode is off, so plug in once and click **Go Wireless** (or **Connect via Hotspot**) again. A phone
  paired without a cable: turn on **Wireless debugging** on the phone again.
- Try a different cable/port. Some cables are charge-only.

**Hotspot Mode won't connect**
- The Mac must be joined to the phone's hotspot (Wi-Fi icon in the Mac's menu bar), not your home Wi-Fi.
- Wireless debugging must be on: plug in the cable, then click **Connect via Hotspot**.

**The mirror shows, but clicks/typing don't work (Xiaomi / POCO / HyperOS)**
- Developer options → turn ON **USB debugging (Security settings)**. Xiaomi requires a SIM card and a Mi account
  sign-in for this switch. Then stop and start mirroring again.
- If it turns itself off, toggle it again after a reboot.

**Lag or stutter**
- Click the phone name. "Poor" or a 5 GHz tip means the network is the problem.
- Use the cable, or Hotspot Mode on 5 GHz, or a 5 GHz router network (see "Getting the lowest lag").
- Choose the **Low latency** or **Data saver** preset. Turn Audio off.
- Turn on **Show frame rate in the menu bar** in Settings to compare settings: steady ~60 fps with few "skipped" frames is smooth.

**The Mac doesn't show up in the phone's Quick Share list**
- Check that **Quick Share** visibility is still on and that the Mac’s name appears below it.
- Phone and Mac on the same Wi-Fi, and not a guest network.
- System Settings → Privacy & Security → **Local Network**: Phone Mirror must be switched on.
- If the Mac's firewall is on, allow incoming connections for Phone Mirror when macOS asks.

**Send to Phone doesn't find the phone**
- A phone that is connected to Phone Mirror doesn't have to be found: click **Send** next to its name.
- Use the QR code. If the camera only opens a web page, the phone's Quick Share is too old for it: update Google
  Play services, or open Quick Share on the phone, let everyone share with you, and keep that screen open.
- Phone and Mac on the same Wi-Fi, and not a guest network.
- With USB debugging set up, **Files** copies to the phone without Quick Share.

**Alerts stays quiet**
- System Settings → Notifications → Phone Mirror must be allowed, and a Focus on the Mac must not hold them back.
- The phone must be connected (its name is at the top of the panel) and have Android 11 or later.

**Pair Without Cable doesn't find the phone**
- Phone and Mac on the same Wi-Fi, not a guest network. Some routers block the announcements phones use to
  be found: then use the pairing code and type the "IP address & Port" the phone shows.
- System Settings → Privacy & Security → **Local Network**: Phone Mirror must be switched on.
- Android 10 or older has no Wireless debugging: use the cable once and **Go Wireless**.

**A file won't copy**
- The bottom of the Phone Files window says why; **Details…** lists every file that failed.
- "macOS blocked that folder": System Settings → Privacy & Security → Files and Folders → allow Phone Mirror.
- The phone's `Android/data` and `Android/obb` folders are closed to adb on Android 11 and newer.

**"Launch at login" won't stay on**
- Check System Settings → General → Login Items and allow Phone Mirror.

**See the raw error**
- Settings → Help → **Last error details** or **Show scrcpy output** (kept in memory only).

## Measuring latency yourself (developer tool)
`Tools/latency_bench.py` (Python standard library only) runs scrcpy's phone-side server with different settings,
times every video frame, and measures tap-to-frame latency and frame-delay jitter. During a run it opens the
phone's Settings app, scrolls it, taps the status bar, and turns on "Pointer location" (restored afterwards).
```bash
python3 Tools/latency_bench.py --list                         # available settings
python3 Tools/latency_bench.py -s <serial or ip:5555> --only cbr4,cbr4_800 --repeat 2
```

## Security notes
To report a security problem, see `SECURITY.md` (privately, by email or GitHub's "Report a vulnerability").

- adb, scrcpy and ping are started with `Process` + an arguments array (no shell), from verified paths only:
  for adb/scrcpy the app's own `Contents/Helpers` or Homebrew, for ping the SIP-protected `/sbin`.
- The copies inside the app are only used while the app is exactly as it was signed. At launch macOS checks
  the whole app against its code signature; if any file in it was swapped, added or edited, the built-in tools
  are refused. The built-in adb keeps Google's own signature.
- Every IP (saved address, hotspot router, ping target) must be a private LAN address (10.x, 172.16–31.x,
  192.168.x); port 5555 or 1024–65535.
- Its only internet requests are the anonymous usage count and the daily look for a new version (both
  described above, both can be switched off), and the download after a click on **Update Now**, which is installed only
  if the maker's signature on it is right (see "Updating"). Other than that, the only network traffic it starts itself is a
  short ping to the phone while the menu is open. Wi-Fi band and router address are read locally from macOS; network names are never
  read.
- It opens a network port in one case only: while **Quick Share** visibility is on (off by default).
  Then it announces the Mac's name on the local network and listens on one port. Only devices on the same
  local network are let in (private IPv4 ranges, link-local and private IPv6, or the Mac's own IPv6 network);
  everything else is dropped before a single message is read. What a device sends is treated as untrusted:
  message sizes are capped, file names are cleaned (no "../", no hidden or control characters), nothing is
  written before Accept, a file is created only under a free name (never opened if it exists), and at most
  six devices are served at a time.
- Settings (phone IP, UI choices, the names of pinned and muted apps, workspaces, which phone app each Dock launcher opens, links to the
  newest 50 screenshots and recordings, when the app last asked for support) live in UserDefaults. The icons of pinned and added apps are in
  `~/Library/Caches/in.phonemirror.app`, under scrambled names, and the launchers in `~/Applications/Phone Mirror Apps`. Previews are
  temporary copies in a folder only this Mac's user can open; they are removed when the preview closes, and leftovers at the next start.
  Nothing else is written to disk, apart from the
  files you copy yourself or accept from Quick Share, which go only where you drop them or to your Downloads
  folder, and the screenshots and recordings you ask for (Desktop, Movies, or the folders you chose). A screenshot or recording never
  replaces a file: it gets a free name. The phone's app list and battery are kept in memory only.
- Pair Without Cable: the QR code's name and password are made up fresh (system random numbers) each time
  the window opens and are never saved. Only phones at a private home-network address are paired or connected
  to, and the 6-digit code is checked before adb gets it. The pairing itself is adb's own (its key stays in
  `~/.android`, as always).
- Pair Without Cable never connects to a phone just because something on the Wi-Fi announced one (any
  device can announce): adb connects to paired phones by itself and checks that this Mac paired with them,
  and after a pairing the app only helps at the address that proved it knew the pairing secret.
- Quick Share lets in at most 5 connections a minute from one device (a phone uses one per share) and 6 at
  a time, and a share that is called off before anyone answered leaves no card behind, so nobody can flood the
  Mac with "wants to send you…" cards. There is no shared limit for all devices together, on purpose: a
  device with many addresses could use it up and lock your own phone out.
- Everything that reads another device's bytes or text is fuzz-tested (`Tests/PhoneMirrorTests/SecurityTests.swift`):
  tens of thousands of random and damaged Quick Share messages, encrypted messages, key exchanges, file
  names, and adb and scrcpy outputs, with fixed seeds so every run is the same. Nothing may crash, and
  nothing odd may get through.
- The website sends security headers (`vercel.json`): a Content-Security-Policy that allows only the site's
  own scripts, no framing by other sites, `nosniff`, a strict referrer policy and no access to camera,
  microphone or location. `website/serve.py` sends the same headers, so a page the policy would break shows
  up locally first. `/.well-known/security.txt` says where to report problems.
- Opening an app sends the phone one fixed command with the app's package name, which must look exactly like
  one (letters, digits, "_" and dots), so nothing else can be slipped in. Screenshots use `screencap`, which
  sends the picture to the Mac and saves nothing on the phone.
- Mini Mirror, Present, the clipboard, Paste to Phone and Pocket mode use a line of the app's own (`PhoneLink.swift`): scrcpy's phone-side part,
  copied from the app, started with `adb shell` and reached through `adb forward`. For the moment of connecting that is a port on this Mac only
  (127.0.0.1), and it is closed right after. A line belongs to one phone's serial number and never moves to another phone.
- Dock launchers hand Phone Mirror a document with a random number. Only numbers this app gave out are accepted, and only this Mac knows which app
  each one means. There is no web address (URL scheme) that could open an app or start a mirror.
- App icons come from the phone's apps, so their files are untrusted: every length and offset is checked, amounts and depths are limited, and
  a damaged file ends in the letter tile. The clipboard is only read for Paste to Phone, or while sharing it is switched on.
- Pocket mode locks the phone with a fixed command that waits on the phone: if the connection ends without the word "keep", the phone locks itself.
- Phone Files stays inside the phone's shared storage (`/sdcard`): every path is checked before adb gets it.
  It lists and copies through adb's file service, so no shell runs on the phone and a strange file name can't
  act as a command. It never replaces or deletes a file, on either side. (Files dropped on the mirror window are
  scrcpy's own feature: they replace a file of the same name in the phone's Download folder.)
- **Wireless debugging lets anyone on the same network try to connect to your phone.** Use it only on your
  home Wi-Fi or your own hotspot and click **Disconnect Wireless** when done (or keep "Turn off wireless
  debugging on quit" on). If connecting fails, the app switches wireless debugging back off. (Android 11's paired Wireless
  debugging is safer, because a computer needs the pairing first, but the same advice holds.)

## Licence
Phone Mirror's own code and its website are released under the MIT License: see `LICENSE`.
Copyright (c) 2026 Divas Sharma.

That licence does not cover the things in this repository that other people made. They keep their own:
- **scrcpy** and **adb**, which are inside the download (`public/download/Phone-Mirror.dmg`): Apache License
  2.0. Their notices are in `Resources/THIRD-PARTY-NOTICES.txt` and inside the app (with Google's own
  notices for adb, `NOTICE-adb.txt`).
- The **Instrument Serif** font used by the website: SIL Open Font License
  (`website/static/assets/fonts/OFL.txt`).
- The **music and sound effect in the launch film** (`film-720p.mp4`): from Mixkit, under Mixkit's free
  licences, which allow using them in a video but not sharing them on their own.
- Android and Quick Share are trademarks of Google LLC; Mac and macOS are trademarks of Apple Inc.

