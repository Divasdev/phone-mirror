import Foundation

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
    /// addresses made of harmless characters get through, inside single quotes. A sleeping phone is woken first.
    func openLink(_ link: String, serial: String) async -> Bool {
        guard Validation.isSafeSerial(serial), Validation.isSafeLink(link) else { return false }
        if await isAwake(serial: serial) == false {
            _ = await run(["-s", serial, "shell", "input", "keyevent", "KEYCODE_WAKEUP"], timeout: 6)
        }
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

    /// Pocket mode keeps the phone's screen dark right now.
    var phoneIsDark: Bool { mirroringInPocketMode && !phoneInHand }

    /// "Use Phone": lights the phone's screen while everything carries on.
    @discardableResult
    func takePhoneInHand() async -> Bool {
        guard phoneIsDark, !switchingScreen else { return phoneInHand }
        switchingScreen = true
        phoneInHand = true // from now on its power button is the person's business (see startPocketGuard)
        let lit = await phoneScreen.light()
        if !lit { phoneInHand = false }
        switchingScreen = false
        applyPocketMode()
        return lit
    }

    /// Back into the pocket: dark again. A phone that was put to sleep meanwhile is woken by the guard.
    func putPhoneAway() async {
        guard phoneInHand, !switchingScreen, let adb, let serial = phoneScreen.serial else { return }
        switchingScreen = true
        if await adb.isAwake(serial: serial) != false { _ = await phoneScreen.darken(serial: serial, adb: adb) }
        phoneInHand = false
        switchingScreen = false
        applyPocketMode()
    }
}
