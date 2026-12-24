import Foundation
import Testing
@testable import PhoneMirror

// "Send to Phone" for the phone that is connected to the app. ("Use Phone": PocketModeTests.swift.)

@Test func onlyPlainWebAddressesReachThePhonesShell() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let good = "https://example.com/a?b=c&d=$(e);f#g"
    #expect(await phone.adb.openLink(good, serial: phone.serial))
    let look = "dumpsys power | grep -m 1 mWakefulness=", open = "am start -a android.intent.action.VIEW -d '\(good)'"
    #expect(phone.shellLog == look + "\n" + open + "\n")
    for bad in ["https://example.com/'; reboot; '", "https://example.com/a b", "https://example.com/\n", "file:///sdcard/x",
                "intent://x#Intent;end", "https://example.com/ü", "https://example.com/\\", "tel:123", "",
                "https://example.com/" + String(repeating: "a", count: 2000)] {
        #expect(!Validation.isSafeLink(bad), "\(bad)")
        #expect(await !phone.adb.openLink(bad, serial: phone.serial))
    }
    #expect(phone.shellLog.split(separator: "\n").count == 2)

    // On a sleeping phone the page would open in the dark.
    try phone.set("wakefulness.txt", "Asleep")
    #expect(await phone.adb.openLink(good, serial: phone.serial))
    #expect(phone.shellLog.hasSuffix([look, "input keyevent KEYCODE_WAKEUP", open].joined(separator: "\n") + "\n"))
}

@Test func theCameraOpensAndASleepingPhoneIsWokenFirst() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    #expect(await phone.adb.openCameraApp(serial: phone.serial))
    try phone.set("wakefulness.txt", "Asleep")
    #expect(await phone.adb.openCameraApp(serial: phone.serial))
    let ask = "dumpsys power | grep -m 1 mWakefulness="
    let which = "cmd package resolve-activity --brief -a android.media.action.STILL_IMAGE_CAMERA"
    let camera = "am start -a android.media.action.STILL_IMAGE_CAMERA"
    #expect(phone.shellLog.split(separator: "\n").map(String.init)
            == [ask, which, camera, ask, "input keyevent KEYCODE_WAKEUP", which, camera])

    // The phone says which app its camera is: that one is opened, like from its icon.
    try phone.set("wakefulness.txt", "Awake")
    try phone.set("camera.txt", "priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=true\ncom.example.notes/.AssistantCamera")
    #expect(await phone.adb.openCameraApp(serial: phone.serial))
    #expect(phone.shellLog.hasSuffix("\(which)\nmonkey -p com.example.notes -c android.intent.category.LAUNCHER 1\n"))

    #expect(ADB.resolvedPackage("priority=0\ncom.android.camera/.AssistantCamera") == "com.android.camera")
    for none in ["", "No activity found", "android/com.android.internal.app.ResolverActivity", "x;reboot/.A"] {
        #expect(ADB.resolvedPackage(none) == nil)
    }
}

@MainActor
private func wait(_ condition: () -> Bool) async throws {
    let start = Date()
    while !condition(), Date().timeIntervalSince(start) < 15 { try await Task.sleep(for: .milliseconds(20)) }
}

@MainActor
@Test(.timeLimit(.minutes(1))) func filesGoStraightToTheConnectedPhone() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.add("Download/photo.jpg", "already there")
    let folder = try phone.macFolder("mac")
    let photo = folder.appendingPathComponent("photo.jpg"), song = folder.appendingPathComponent("song.m4a")
    try "new".write(to: photo, atomically: true, encoding: .utf8)
    try "music".write(to: song, atomically: true, encoding: .utf8)

    let connected = ConnectedPhone(name: "Pixel 8", serial: phone.serial)
    let sending = PhoneSending(link: .init(adb: phone.adb), connected: connected)
    sending.sendToConnectedPhone()
    #expect(sending.step == .choosing) // nothing chosen, nothing sent
    sending.add([photo, song])
    #expect(sending.direct == .copy)
    sending.sendToConnectedPhone()
    #expect(sending.step == .copying("Pixel 8", "2 files"))
    try await wait { !sending.step.isBusy }
    #expect(sending.step == .done("Pixel 8", .sent))
    #expect(phone.names(in: "Download") == ["photo (2).jpg", "photo.jpg", "song.m4a"])
    #expect(phone.read("Download/photo.jpg") == "already there")
    #expect(phone.read("Download/photo (2).jpg") == "new")

    // A link opens in the browser. A text goes on the phone's clipboard.
    sending.again(keepingFiles: false)
    sending.kind = .text
    sending.text = " https://example.com/page \n"
    #expect(sending.direct == .openLink)
    sending.sendToConnectedPhone()
    try await wait { !sending.step.isBusy }
    #expect(sending.step == .done("Pixel 8", .opened))
    #expect(phone.shellLog.contains("-d 'https://example.com/page'"))
    sending.again(keepingFiles: false)
    sending.text = "Buy milk"
    #expect(sending.direct == .copyText && sending.share != nil)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func stoppingACopyGoesBackToChoosing() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    phone.setSlow(true)
    let file = try phone.macFolder("mac").appendingPathComponent("film.mp4")
    try "x".write(to: file, atomically: true, encoding: .utf8)
    let sending = PhoneSending(link: .init(adb: phone.adb), files: [file], connected: ConnectedPhone(name: "Pixel 8", serial: phone.serial))
    sending.sendToConnectedPhone()
    try await wait { phone.calls.contains { $0.hasPrefix("push") } }
    sending.stop()
    try await wait { !sending.step.isBusy }
    #expect(sending.step == .choosing && sending.files == [file])
}

@Test func whatWentWrongWithACopyIsSaid() {
    var summary = FileTransfers.Summary(copied: 2)
    #expect(PhoneSending.result(of: summary) == .sent)
    summary.failures = ["a.txt: there isn’t enough free space", "b.txt: the phone was disconnected"]
    #expect(PhoneSending.result(of: summary) == .failed("2 copied, but a.txt: there isn’t enough free space (and 1 more)"))
    summary.cancelled = true
    #expect(PhoneSending.result(of: summary) == .stopped)
}

/// Scanning with a phone that Pocket mode keeps dark: it is lit, its camera opens, and it goes dark
/// again when the window closes.
@MainActor
@Test(.timeLimit(.minutes(1))) func scanningWithAPocketedPhoneLightsItAndPutsItAwayAgain() async throws {
    final class Log { var items: [String] = [] }
    let phone = try FakePhone(), log = Log()
    defer { phone.remove() }
    func sending(dark: Bool, lights: Bool = true) -> PhoneSending {
        let connected = ConnectedPhone(name: "Pixel 8", serial: phone.serial, isMirrored: true, isDark: dark)
        return PhoneSending(link: .init(adb: phone.adb, look: { connected },
                                        light: { log.items.append("light"); return lights },
                                        putAway: { log.items.append("away") }), connected: connected)
    }
    let dark = sending(dark: true)
    dark.windowOpened()
    dark.scanWithConnectedPhone()
    try await wait { !dark.preparingPhone }
    #expect(dark.phoneIsScanning && dark.note == nil)
    #expect(phone.shellLog.contains("STILL_IMAGE_CAMERA"))
    dark.windowClosed()
    try await wait { log.items.count == 2 }
    #expect(log.items == ["light", "away"] && !dark.phoneIsScanning)

    // A phone that wasn't dark is left as it is.
    log.items = []
    let lit = sending(dark: false)
    lit.windowOpened()
    lit.scanWithConnectedPhone()
    try await wait { !lit.preparingPhone }
    lit.windowClosed()
    try await Task.sleep(for: .milliseconds(100))
    #expect(log.items == ["light"])

    // It can't be lit: say so, and don't claim that the camera is open.
    let stuck = sending(dark: true, lights: false)
    stuck.windowOpened()
    stuck.scanWithConnectedPhone()
    try await wait { !stuck.preparingPhone }
    #expect(!stuck.phoneIsScanning && stuck.note?.contains("power button") == true)
    stuck.windowClosed()
}
