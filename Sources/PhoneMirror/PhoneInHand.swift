import Foundation

/// "Use Phone": in Pocket mode the phone's own screen is dark, so nobody can scan a code with it or look
/// something up on it. This lights the screen for a while and makes it dark again afterwards. The mirror
/// carries on the whole time and the phone isn't locked in between.
///
/// How: scrcpy can run without a window, only to switch the phone's screen off (`--no-window
/// --turn-screen-off`), and when it ends, its own clean-up switches the screen on again. So
///  - making it dark means starting such a helper and leaving it running;
///  - lighting it means ending that helper, or, when the mirror itself made the screen dark, starting
///    one and ending it straight away.
/// Only the screen's power changes: no setting on the phone is touched.
@MainActor
final class PhoneScreen {
    /// While this runs, it is what keeps the phone's screen dark.
    private var keeper: ScrcpyRunner?

    static func arguments(serial: String) -> [String] {
        MirrorOptions.connection(serial: serial)
            + ["--no-window", "--no-video", "--no-audio", "--turn-screen-off"]
    }

    /// Switches the phone's screen on. False when the phone didn't go along with it.
    func light(serial: String, scrcpy: URL, environment: [String: String], timeout: TimeInterval = 10) async -> Bool {
        if let keeper, keeper.isRunning {
            self.keeper = nil
            await Self.end(keeper)
            return true
        }
        guard let helper = await start(serial: serial, scrcpy: scrcpy, environment: environment, timeout: timeout) else { return false }
        await Self.end(helper)
        return true
    }

    /// Makes the phone's screen dark again, until `light`, `stop` or the end of the connection.
    func darken(serial: String, scrcpy: URL, environment: [String: String], timeout: TimeInterval = 10) async -> Bool {
        if let keeper, keeper.isRunning { return true }
        keeper = await start(serial: serial, scrcpy: scrcpy, environment: environment, timeout: timeout)
        return keeper != nil
    }

    /// The mirror has ended: nothing has to be kept dark any more.
    func stop() {
        keeper?.stop()
        keeper = nil
    }

    func stopAndWait() {
        keeper?.stopAndWait()
        keeper = nil
    }

    /// Starts a helper and waits until the phone says that its screen is off.
    private func start(serial: String, scrcpy: URL, environment: [String: String], timeout: TimeInterval) async -> ScrcpyRunner? {
        guard Validation.isSafeSerial(serial) else { return nil }
        let runner = ScrcpyRunner()
        do {
            try runner.start(executable: scrcpy, arguments: Self.arguments(serial: serial), environment: environment,
                             onLine: { _ in }, onExit: { _, _, _ in })
        } catch { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while runner.isRunning, Date() < deadline {
            if runner.recentOutput.contains("display turned off") { return runner }
            try? await Task.sleep(for: .milliseconds(40))
        }
        await Self.end(runner)
        return nil
    }

    private static func end(_ runner: ScrcpyRunner) async {
        runner.stop(grace: 3)
        let deadline = Date().addingTimeInterval(4)
        while runner.isRunning, Date() < deadline { try? await Task.sleep(for: .milliseconds(40)) }
    }
}

extension ADB {
    /// Opens the phone's own camera app, which reads QR codes on current phones. A sleeping phone is
    /// woken first. The phone is asked which app its camera is, and that app is opened like from its icon:
    /// asking Android for "a camera" directly opened a special screen for the voice assistant on a POCO.
    func openCameraApp(serial: String) async -> Bool {
        guard Validation.isSafeSerial(serial) else { return false }
        if await isAwake(serial: serial) == false {
            _ = await run(["-s", serial, "shell", "input", "keyevent", "KEYCODE_WAKEUP"], timeout: 6)
        }
        let action = "android.media.action.STILL_IMAGE_CAMERA"
        let answer = await run(["-s", serial, "shell", "cmd", "package", "resolve-activity", "--brief", "-a", action], timeout: 8)
        if let package = ADB.resolvedPackage(answer.stdout), await openApp(package, serial: serial) == nil { return true }
        let result = await run(["-s", serial, "shell", "am", "start", "-a", action], timeout: 8)
        return result.succeeded && !result.combinedOutput.contains("Error")
    }

    /// The app in the last line of `cmd package resolve-activity --brief`, e.g. "com.android.camera/.Camera".
    /// nil when there is none, or when Android would ask which one to use ("android/…ResolverActivity").
    static func resolvedPackage(_ output: String) -> String? {
        guard let line = output.split(separator: "\n").last, line.contains("/") else { return nil }
        let package = line.prefix { $0 != "/" }.trimmingCharacters(in: .whitespaces)
        return Validation.isSafePackageName(package) ? package : nil
    }

    /// Shows the phone's Downloads folder on the phone, in whatever app the phone uses for it. False when it
    /// has none. A sleeping phone is woken first.
    func showDownloads(serial: String) async -> Bool {
        guard Validation.isSafeSerial(serial) else { return false }
        if await isAwake(serial: serial) == false {
            _ = await run(["-s", serial, "shell", "input", "keyevent", "KEYCODE_WAKEUP"], timeout: 6)
        }
        let result = await run(["-s", serial, "shell", "am", "start", "-a", "android.intent.action.VIEW_DOWNLOADS"], timeout: 8)
        return result.succeeded && !result.combinedOutput.contains("Error")
    }

    /// Opens a web address in the phone's browser. The phone's shell reads this command, so only
    /// addresses made of harmless characters get through, inside single quotes.
    func openLink(_ link: String, serial: String) async -> Bool {
        guard Validation.isSafeSerial(serial), Validation.isSafeLink(link) else { return false }
        let result = await run(["-s", serial, "shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", "'\(link)'"], timeout: 8)
        return result.succeeded && !result.combinedOutput.contains("Error")
    }
}

extension AppState {
    /// The phone "Send to Phone" can reach without any scanning.
    var phoneToSendTo: ConnectedPhone? { currentPhone.flatMap { $0.isReady ? connected($0) : nil } }
    /// All of them, when several are connected.
    var phonesToSendTo: [ConnectedPhone] { readyPhones.map(connected) }

    private func connected(_ phone: Device) -> ConnectedPhone {
        let mirrored = isMirroring && mirroredSerial == phone.serial
        return ConnectedPhone(name: phone.shownName, serial: phone.serial, isMirrored: mirrored, isDark: mirrored && phoneIsDark,
                              isWireless: phone.connection == .wifi)
    }

    /// The running mirror keeps the phone's screen dark right now.
    var phoneIsDark: Bool { isMirroring && mirroringInPocketMode && !phoneInHand }

    /// "Use Phone": lights the phone's screen while the mirror carries on.
    @discardableResult
    func takePhoneInHand() async -> Bool {
        guard phoneIsDark, let adb, let scrcpyURL, let serial = mirroredSerial, !switchingScreen else { return phoneInHand }
        switchingScreen = true
        defer { switchingScreen = false }
        phoneInHand = true // from now on its power button is the person's business (see startPocketGuard)
        let lit = await phoneScreen.light(serial: serial, scrcpy: scrcpyURL, environment: adb.environment)
        if !lit { phoneInHand = false }
        return lit
    }

    /// Back into the pocket: dark again. If the phone was put to sleep meanwhile, the Pocket mode guard
    /// starts the mirror again, as it does whenever that happens.
    func putPhoneAway() async {
        guard phoneInHand, let adb, let scrcpyURL, let serial = mirroredSerial, !switchingScreen else { return }
        switchingScreen = true
        defer { switchingScreen = false }
        if await adb.isAwake(serial: serial) != false {
            _ = await phoneScreen.darken(serial: serial, scrcpy: scrcpyURL, environment: adb.environment)
        }
        phoneInHand = false
    }
}
