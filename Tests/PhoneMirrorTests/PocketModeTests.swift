import Foundation
import Testing
@testable import PhoneMirror

// Pocket mode, with a pretend phone that writes down what happens to its screen (`FakePhone.events`).

/// The app with a pretend phone and a pretend mirror program.
@MainActor
private final class PocketTest {
    let phone: FakePhone, state: AppState
    private let suite = "pocket-tests-\(UUID())"
    var problems: [FriendlyError] = []

    init(pocket: Bool = false) throws {
        phone = try FakePhone()
        let scrcpy = phone.root.appendingPathComponent("scrcpy")
        try AppsPhone.scrcpyScript.write(to: scrcpy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scrcpy.path)
        state = AppState(defaults: try #require(UserDefaults(suiteName: suite)), shareOptions: { nil }, tools: (phone.adb, scrcpy))
        state.showToolbar = false
        state.pocketMode = pocket
        state.pocketGuardWait = 0.1
        state.phoneScreen.server = PhoneLink.Server(file: URL(fileURLWithPath: "/dev/null"), version: "5.0.1")
        state.presentError = { [weak self] in self?.problems.append($0) }
    }

    func end() {
        state.stopMirroring()
        state.endPocketMode()
        state.scrcpy.stopAndWait()
        UserDefaults.standard.removePersistentDomain(forName: suite)
        phone.remove()
    }

    func mirror() async -> Bool {
        state.mirror()
        return await waitFor { self.state.isMirroring && !self.state.isBusy }
    }
    var mirrorArguments: String { (try? String(contentsOf: phone.root.appendingPathComponent("windows.txt"), encoding: .utf8)) ?? "" }
    /// How often the app has asked whether the phone is awake.
    var looks: Int { phone.calls.filter { $0.contains("mWakefulness") }.count }
    var isLocked: Bool { phone.events.contains("locked") || phone.events.contains("asleep") }
}

/// The owner's report: "after we come from pocket mode also the same as before".
@MainActor
@Test(.timeLimit(.minutes(2))) func pocketModeComesAndGoesWhileTheMirrorCarriesOn() async throws {
    let test = try PocketTest()
    defer { test.end() }
    let state = test.state
    #expect(await test.mirror())
    let mirror = try #require(state.scrcpy.processID)
    #expect(test.phone.events.isEmpty)

    for round in 1...2 {
        state.pocketMode = true
        #expect(await waitFor { state.phoneIsDark && !state.switchingScreen })
        #expect(test.phone.events.suffix(2) == ["armed", "dark"])
        state.pocketMode = false
        #expect(await waitFor { !state.mirroringInPocketMode && !state.switchingScreen })
        // Lit, not locked, and it is the same mirror in the same window.
        #expect(test.phone.events.suffix(2).sorted() == ["kept", "lit"], "round \(round): \(test.phone.events)")
        #expect(state.scrcpy.processID == mirror && state.isMirroring && !test.isLocked)
    }
    // Back and forth quickly: what the switch says at the end is what counts.
    for on in [true, false, true, false, true] { state.pocketMode = on }
    #expect(await waitFor { state.phoneIsDark && !state.switchingScreen })
    state.pocketMode = false
    state.pocketMode = true
    state.pocketMode = false
    #expect(await waitFor { !state.mirroringInPocketMode && !state.switchingScreen })
    #expect(state.scrcpy.processID == mirror && !test.isLocked && test.problems.isEmpty)
    #expect(test.phone.events.last == "lit" || test.phone.events.last == "kept")

    // Out of Pocket mode, stopping the mirror leaves the phone alone.
    state.stopMirroring()
    #expect(await waitFor { !state.isMirroring })
    try await Task.sleep(for: .milliseconds(300))
    #expect(!test.isLocked)
}

@MainActor
@Test(.timeLimit(.minutes(2))) func aMirrorThatStartsInPocketModeIsDarkAndLocksAtTheEnd() async throws {
    let test = try PocketTest(pocket: true)
    defer { test.end() }
    let state = test.state
    #expect(await test.mirror())
    #expect(state.phoneIsDark && test.phone.events == ["armed", "dark"], "\(test.phone.events) \(test.problems.map(\.details))")
    #expect(try String(contentsOf: test.phone.root.appendingPathComponent("link-options.txt"), encoding: .utf8).contains("keep_active=true"))
    #expect(!["--turn-screen-off", "--keep-active", "--power-off-on-close"].contains { test.mirrorArguments.contains($0) })

    // Another setting starts the mirror again. The phone stays dark, and isn't locked in between.
    let first = state.scrcpy.processID
    state.alwaysOnTop = true
    #expect(await waitFor { state.isMirroring && (state.scrcpy.processID ?? first) != first && !state.isBusy })
    #expect(state.phoneIsDark && test.phone.events == ["armed", "dark"])

    state.stopMirroring()
    #expect(await waitFor { test.phone.events.contains("locked") })
    #expect(!state.mirroringInPocketMode && state.pocketMode && !test.phone.events.contains("lit"))
}

@MainActor
@Test(.timeLimit(.minutes(2))) func usePhoneLightsTheScreenAndTheLockStaysArmed() async throws {
    let test = try PocketTest(pocket: true)
    defer { test.end() }
    let state = test.state
    #expect(await test.mirror())
    #expect(await state.takePhoneInHand())
    #expect(state.phoneInHand && !state.phoneIsDark && test.phone.events == ["armed", "dark", "lit"])
    await state.putPhoneAway()
    #expect(state.phoneIsDark && test.phone.events == ["armed", "dark", "lit", "dark"])

    // In the hand, and then Pocket mode is switched off: nothing but the lock changes.
    #expect(await state.takePhoneInHand())
    state.pocketMode = false
    #expect(await waitFor { !state.mirroringInPocketMode && !state.switchingScreen })
    #expect(!state.phoneInHand && !test.isLocked && test.phone.events.contains("kept"))
}

@MainActor
@Test(.timeLimit(.minutes(2))) func aSleepingPhoneInPocketModeIsWokenDarkAndNotForEver() async throws {
    let test = try PocketTest(pocket: true)
    defer { test.end() }
    try test.phone.set("wakefulness.txt", "Asleep") // before the start, too
    #expect(await test.mirror())
    #expect(test.phone.events == ["armed", "woken", "dark"])
    let mirror = test.state.scrcpy.processID

    // Its power button.
    for time in 1...3 {
        try test.phone.set("wakefulness.txt", "Asleep")
        #expect(await waitFor { test.phone.events.filter { $0 == "woken" }.count == 1 + time })
        // The app has seen that it is awake: only then is the next time a new one. (It asks again after that answer.)
        let asked = test.looks
        #expect(await waitFor { test.looks >= asked + 2 })
    }
    // Somebody wants it asleep: it is left alone, and the mirror was never started again.
    try test.phone.set("wakefulness.txt", "Asleep")
    try await Task.sleep(for: .seconds(1))
    #expect(test.phone.events.filter { $0 == "woken" }.count == 4)
    #expect(test.state.scrcpy.processID == mirror && test.state.isMirroring)
}

@MainActor
@Test(.timeLimit(.minutes(2))) func aPhoneThatIgnoresTheWakeKeyIsWokenTheOtherWay() async throws {
    let test = try PocketTest(pocket: true)
    defer { test.end() }
    #expect(await test.mirror())
    try test.phone.set("deaf", "")
    try test.phone.set("wakefulness.txt", "Asleep")
    #expect(await waitFor { test.phone.events.last == "woken" })
}

/// The cable is pulled, or the app is killed: nobody is left to say "keep".
@Test(.timeLimit(.minutes(1))) func theLockWorksByItselfWhenTheLineBreaks() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    var lock: PocketLock? = PocketLock(adb: phone.adb, serial: phone.serial)
    #expect(await lock?.arm() == true && lock?.isArmed == true)
    #expect(phone.events == ["armed"])
    lock?.hangUp()
    #expect(await waitFor { phone.events == ["armed", "locked"] })
    lock = nil

    let kept = PocketLock(adb: phone.adb, serial: phone.serial)
    #expect(await kept.arm())
    await kept.disarm()
    kept.lockNow() // too late: it has been told already
    #expect(phone.events == ["armed", "locked", "armed", "kept"] && !kept.isArmed)
    #expect(await !PocketLock(adb: phone.adb, serial: "bad;serial").arm())

    // The phone's shell reads this. It is one fixed text, and only two keys are pressed in it.
    #expect(PocketLock.command.hasPrefix("trap '' HUP; echo ready; read -r answer; if [ \"$answer\" != keep ]; then input keyevent 223;"))
    #expect(phone.calls.filter { $0.contains("trap") }.allSatisfy { $0 == "shell " + PocketLock.command })
}

@MainActor
@Test(.timeLimit(.minutes(2))) func whenPocketModeCannotStartItSaysSoAndTheMirrorGoesOn() async throws {
    let test = try PocketTest()
    defer { test.end() }
    let state = test.state
    #expect(await test.mirror())
    let mirror = state.scrcpy.processID
    // Without the lock the screen isn't made dark at all; without the line the lock is taken back.
    for flag in ["no-lock", "link-refuses"] {
        test.problems = []
        try test.phone.set(flag, "")
        state.pocketMode = true
        #expect(await waitFor { !test.problems.isEmpty })
        #expect(!state.pocketMode && !state.mirroringInPocketMode && !state.phoneIsDark)
        #expect(test.problems.count == 1 && test.problems[0].title.contains("couldn’t be made dark"))
        #expect(state.scrcpy.processID == mirror && !test.isLocked && !test.phone.events.contains("dark"))
        try FileManager.default.removeItem(at: test.phone.root.appendingPathComponent(flag))
        #expect(await waitFor { !state.switchingScreen })
    }
    // And after that it works.
    state.pocketMode = true
    #expect(await waitFor { state.phoneIsDark })
}

@MainActor
@Test(.timeLimit(.minutes(2))) func aBrokenLineIsRepairedWithoutLockingThePhone() async throws {
    let test = try PocketTest(pocket: true)
    defer { test.end() }
    let state = test.state
    #expect(await test.mirror())
    let mirror = state.scrcpy.processID
    try test.phone.set("link-breaks", "") // the next message is its last
    state.phoneScreen.wakeDark(secondWay: false)
    #expect(await waitFor { test.phone.events.filter { $0 == "dark" }.count == 2 && !state.switchingScreen })
    #expect(state.phoneIsDark && state.scrcpy.processID == mirror)
    #expect(!test.isLocked && test.phone.events.filter { $0 == "armed" }.count == 1)
}

@MainActor
@Test(.timeLimit(.minutes(2))) func quittingLocksAPhoneInPocketMode() async throws {
    let test = try PocketTest(pocket: true)
    defer { test.end() }
    #expect(await test.mirror())
    // What `cleanupForQuit` does with it. (All of that would close the lines of the tests next to this one, too.)
    let start = Date()
    test.state.phoneScreen.endAndWait()
    #expect(test.phone.events.contains("locked") && Date().timeIntervalSince(start) < 6)
}

/// The lid is closed, and the phone is in the bag: on the Wi-Fi it wouldn't notice for a long time.
@MainActor
@Test(.timeLimit(.minutes(2))) func aMacThatGoesToSleepLocksAPhoneInPocketMode() async throws {
    let test = try PocketTest(pocket: true)
    defer { test.end() }
    #expect(await test.mirror())
    #expect(await waitFor { test.state.mirroringInPocketMode })
    test.state.macWillSleep()
    #expect(test.phone.events.contains("locked") && !test.state.mirroringInPocketMode) // before the Mac sleeps, not afterwards
    test.state.macWokeUp()
    // Ended like with Stop: no message, and nothing connects to the phone again.
    #expect(await waitFor { !test.state.isMirroring })
    #expect(test.state.reconnecting == nil && !test.state.isBusy && test.problems.isEmpty && test.state.pocketMode)
}

/// Without Pocket mode the phone is lit and in sight: a sleeping Mac changes nothing.
@MainActor
@Test(.timeLimit(.minutes(2))) func aMacThatGoesToSleepLeavesAnOrdinaryMirrorAlone() async throws {
    let test = try PocketTest()
    defer { test.end() }
    #expect(await test.mirror())
    test.state.macWillSleep()
    test.state.macWokeUp()
    #expect(test.state.isMirroring && !test.isLocked)
}

@MainActor
@Test(.timeLimit(.minutes(2))) func recordingAndPocketModeDoNotDisturbEachOther() async throws {
    let test = try PocketTest()
    defer { test.end() }
    let state = test.state
    #expect(await test.mirror())
    let mirror = state.scrcpy.processID
    state.recordingWanted = true // as if this mirror were recording
    #expect(!state.canChangeStream)
    state.pocketMode = true
    #expect(await waitFor { state.phoneIsDark })
    state.pocketMode = false
    #expect(await waitFor { !state.mirroringInPocketMode })
    #expect(state.scrcpy.processID == mirror && !test.isLocked)
    state.recordingWanted = false
}
