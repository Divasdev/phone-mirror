import AppKit

/// Things done with the phone itself, apart from mirroring: a screenshot, its battery, opening
/// one of its apps. (Recording is part of mirroring, in AppState.swift.)
extension AppState {

    /// The phone these act on: the one being mirrored, otherwise the one "Mirror Phone" would pick.
    var currentPhone: Device? {
        if let serial = mirroredSerial {
            if reconnecting != nil { return devices.first { $0.serial == serial && $0.isReady } }
            return devices.first { $0.serial == serial }
                ?? Device(serial: serial, state: "device", model: nil, connection: ADB.connectionType(for: serial))
        }
        return pickDevice(from: devices)
    }

    // MARK: Screenshot

    /// "Take Screenshot": a full-size picture of the phone's screen, saved on the Desktop (or in the folder that
    /// was chosen) like the Mac's own screenshots ("Phone Screenshot 2026-11-26 at 14.03.12.png"), or put on the
    /// clipboard without a file. Asked again during the countdown, it is called off.
    func takeScreenshot(toClipboard: Bool = false) {
        if capture.countdown.isRunning { return capture.countdown.cancel() }
        guard !isBusy else { return }
        Task { await takeScreenshotNow(toClipboard: toClipboard) }
    }

    private func takeScreenshotNow(toClipboard: Bool) async {
        guard let adb else { return show(.toolsMissing) }
        busyMessage = "Taking a screenshot…"
        devices = await adb.devices()
        guard let phone = currentPhone else {
            busyMessage = nil
            if devices.contains(where: { $0.state == "unauthorized" }) { return show(.unauthorized()) }
            return show(.phoneNotFound())
        }
        if capture.screenshotDelay > 0 {
            busyMessage = nil // the button stays usable: it cancels
            guard await capture.countdown.run(capture.screenshotDelay, for: "Screenshot") else { return }
        }
        let isElsewhereBusy = capture.screenshotDelay > 0 && isBusy // something else began during the countdown
        if !isElsewhereBusy { busyMessage = "Taking a screenshot…" }
        // It is this phone, also if another one was plugged in during the countdown.
        let problem = await capture.takeScreenshot(adb: adb, serial: phone.serial, toClipboard: toClipboard)
        if !isElsewhereBusy { busyMessage = nil }
        if let problem { show(problem) }
    }

    /// Writes the phone's screen into `file`. The file must not exist yet: it is created here, so
    /// nothing is ever replaced. If anything goes wrong, the file is removed again.
    /// Returns nil when the picture was saved.
    static func saveScreenshot(adb: ADB, serial: String, to file: URL) async -> FriendlyError? {
        let fd = open(file.path, O_RDWR | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { return couldNotSave(errno: errno) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let failure = await adb.screenshot(serial: serial, into: handle)

        // A real picture starts with the PNG signature. Anything else is a message from the phone.
        try? handle.seek(toOffset: 0)
        let start = (try? handle.read(upToCount: 300)) ?? Data()
        if failure == nil {
            if start.starts(with: ADB.pngSignature) { return nil }
            try? handle.seek(toOffset: 0)
            if let picture = ADB.picture(in: (try? handle.readToEnd()) ?? Data()) {
                do {
                    try handle.truncate(atOffset: 0)
                    try handle.write(contentsOf: picture)
                    return nil
                } catch {
                    try? FileManager.default.removeItem(at: file)
                    return couldNotSave(errno: errno, details: error.localizedDescription)
                }
            }
        }

        try? FileManager.default.removeItem(at: file)
        return noPicture(failure: failure, start: start)
    }

    static func couldNotSave(errno problem: Int32, details: String? = nil) -> FriendlyError {
        let blocked = problem == EPERM || problem == EACCES
        return FriendlyError(
            title: "Couldn’t save the screenshot.",
            advice: blocked
                ? "macOS didn’t let Phone Mirror use that folder. Allow it in System Settings → Privacy & Security → Files and Folders, then try again."
                : "Nothing was saved. Try again.",
            details: details ?? String(cString: strerror(problem)))
    }

    static func noPicture(failure: String?, start: Data) -> FriendlyError {
        let phoneSaid = String(decoding: start, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return FriendlyError(
            title: "Couldn’t take a screenshot.",
            advice: "Unlock the phone and try again. Some apps (banking apps, for example) don’t allow screenshots of their screen.",
            details: failure ?? (phoneSaid.isEmpty ? "The phone didn’t send a picture." : phoneSaid))
    }

    /// "Show … in Finder" for the newest screenshot or recording.
    func showLastCapture() {
        guard let lastCapture else { return }
        guard FileManager.default.fileExists(atPath: lastCapture.path) else {
            self.lastCapture = nil // moved or deleted in the meantime
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([lastCapture])
    }

    // MARK: Battery

    /// Reads the phone's battery for the menu, at most every 10 seconds, only while the menu
    /// is open (called from there). Read-only.
    func readBatteryIfNeeded() async {
        guard let adb, let phone = currentPhone else {
            if battery != nil { battery = nil }
            batterySerial = nil
            return
        }
        if batterySerial != phone.serial {
            battery = nil
            batteryReadAt = nil
            batterySerial = phone.serial
        }
        if let batteryReadAt, Date().timeIntervalSince(batteryReadAt) < 10 { return }
        batteryReadAt = Date()
        let reading = await adb.battery(serial: phone.serial)
        if currentPhone?.serial == phone.serial, battery != reading { battery = reading }
    }

    // MARK: Apps

    /// Keep different phones of the same model separate.
    private func appListKey(_ phone: Device) -> String { phone.serial }

    /// The loaded app list, if it belongs to the phone that is connected now.
    var appsForCurrentPhone: [PhoneApp]? {
        guard let phone = currentPhone, let list = phoneApps, list.phone == appListKey(phone) else { return nil }
        return list.apps
    }

    /// "Load the Phone’s Apps": asks the phone for its apps (`scrcpy --list-apps`, read-only).
    /// The list is kept in memory only, for as long as the app runs.
    func loadApps() {
        guard !isLoadingApps else { return }
        Task { await loadAppsNow() }
    }

    private func loadAppsNow() async {
        guard let adb, let scrcpyURL else { return show(.toolsMissing) }
        devices = await adb.devices()
        guard let phone = currentPhone else { return show(.phoneNotFound()) }
        isLoadingApps = true
        defer { isLoadingApps = false }

        // Reading every app's name takes the phone a few seconds.
        let result = await ProcessRunner.run(scrcpyURL, ["-s", phone.serial, "--list-apps"],
                                             environment: adb.environment, timeout: 90, outputLimit: 512 * 1024)
        let apps = ScrcpyOutput.apps(in: result.combinedOutput)
        guard !apps.isEmpty else {
            return show(FriendlyError(title: "Couldn’t read the phone’s apps.",
                                      advice: "Unlock the phone and try again.",
                                      details: result.combinedOutput))
        }
        phoneApps = (appListKey(phone), apps)
        mac.icons.listRead(self)
    }

    /// A click on an app: its own Mac window or the mirror, whichever is chosen in the menu.
    func launchApp(_ app: PhoneApp) {
        if appsInOwnWindow { openInWindow(app) } else { openApp(app) }
    }

    /// Opens one of the phone's apps in the mirror. While mirroring it opens right away on the phone; otherwise
    /// the mirror starts with that app on the screen.
    func openApp(_ app: PhoneApp) {
        guard Validation.isSafePackageName(app.package) else { return }
        guard isMirroring, let serial = mirroredSerial, let adb else {
            return mirror(startApp: app.package)
        }
        Task {
            // If the phone won't take it that way, start the mirror again with the app on screen
            // (scrcpy's own way of opening an app).
            if await adb.openApp(app.package, serial: serial) != nil {
                guard mirroredSerial == serial else { return }
                guard !recordingActive else {
                    return show(FriendlyError(title: "Couldn’t open this app.", advice: "Try again after recording to avoid splitting your video."))
                }
                restartMirror(startApp: app.package)
            }
        }
    }
}
