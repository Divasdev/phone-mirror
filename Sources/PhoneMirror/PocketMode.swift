import Foundation

/// Pocket mode: the phone's own screen is dark while the phone is used from the Mac.
///
/// The mirror has nothing to do with it. This is a line of its own to the phone (a PhoneLink without a
/// picture), so Pocket mode comes and goes while the mirror carries on: same window, same app, nothing locked.
/// It used to be three options of the mirror's own scrcpy; switching Pocket mode off meant starting the mirror
/// again, and the old one locked the phone as it ended.
///
///  - Dark and lit: one message each. The phone keeps working behind the dark screen; no setting is changed.
///  - Awake: `keepActive` stops the phone from dozing off, also on battery.
///  - Never left lit and unlocked in a bag: see `PocketLock`.
@MainActor
final class PhoneScreen {
    private var link: PhoneLink?
    private var lock: PocketLock?
    /// The lock of the phone that was left last, while it is still at work.
    private var leaving: PocketLock?
    /// Goes up with every ending, so that a start that was still under way notices.
    private var round = 0
    private(set) var serial: String?
    /// The line or the lock has ended by itself: cable out, Wi-Fi gone, adb started again.
    var onEnd: (() -> Void)?
    /// The tests put their own here.
    var server: PhoneLink.Server?

    var isOpen: Bool { link?.isOpen == true && lock?.isArmed == true }

    enum Outcome: Equatable {
        case dark
        case ended           // Pocket mode was ended while this was under way
        case failed(String)  // the phone didn't go along with it, and what it said
    }

    /// Makes the phone's screen dark and arms the lock. A sleeping phone is woken first.
    func darken(serial: String, adb: ADB) async -> Outcome {
        if self.serial != serial { end() }
        self.serial = serial
        let round = self.round
        await settled()
        guard round == self.round else { return .ended }
        if lock?.isArmed != true {
            let lock = PocketLock(adb: adb, serial: serial)
            lock.onEnd = { [weak self, weak lock] in if let lock, self?.lock === lock { self?.onEnd?() } }
            let armed = await lock.arm()
            guard round == self.round else {
                lock.lockNow()
                return .ended
            }
            guard armed else { return .failed(lock.said) } // better lit and known than dark without the lock
            self.lock = lock
        }
        if link?.isOpen != true {
            var server = self.server
            if server == nil { server = await Task.detached { PhoneLink.Server.found }.value }
            let link = PhoneLink(adb: adb, serial: serial, options: .init(control: true, wake: true, keepActive: true), server: server)
            link.onEnd = { [weak self, weak link] _ in if let link, self?.link === link { self?.onEnd?() } }
            var problem: PhoneLink.Problem?
            do { try await link.open() } catch { problem = error as? PhoneLink.Problem ?? .lost("") }
            guard round == self.round else {
                link.close()
                return .ended
            }
            if let problem { return .failed(problem.details) }
            self.link = link
        }
        let dark = await link?.setScreenPower(false) == true
        guard round == self.round else { return .ended }
        return dark ? .dark : .failed("The phone didn’t say that its screen is off.")
    }

    /// Lights the screen for a while. The lock stays armed.
    func light() async -> Bool { await link?.setScreenPower(true) == true }

    /// Wakes a phone that was put to sleep with its power button; its screen stays dark. The second way is for
    /// phones that don't listen to the first.
    func wakeDark(secondWay: Bool) {
        for down in [true, false] { link?.send(secondWay ? .back(down: down) : .key(Self.wakeKey, down: down)) }
    }

    /// Pocket mode is over and the phone goes on being used: lit, not locked, everything as it was.
    func release() async {
        round += 1
        let (link, lock) = (self.link, self.lock)
        forget()
        await lock?.disarm()
        _ = await link?.setScreenPower(true)
        link?.close() // lights the screen, too, should the phone not have answered
    }

    /// The mirror has ended: the phone locks itself.
    func end() {
        round += 1
        let (link, lock) = (self.link, self.lock)
        forget()
        guard let lock else { link?.close(); return }
        leaving = lock
        Self.sleep(link)
        lock.lockNow()
        // The line keeps the screen dark until the phone sleeps: no flash of light in the pocket.
        Task {
            await lock.finished(within: 4)
            link?.close()
            if self.leaving === lock { self.leaving = nil }
        }
    }

    /// The same when the app quits: waits (briefly), because wireless debugging may be switched off next.
    func endAndWait() {
        round += 1
        let (link, lock) = (self.link, self.lock ?? leaving)
        forget()
        Self.sleep(link)
        lock?.lockNow()
        lock?.waitUntilFinished(1.5)
        link?.closeAndWait()
    }

    /// Waits until the phone that was left last has locked itself, so that this doesn't hit the next mirror.
    func settled() async { await leaving?.finished(within: 4) }

    private func forget() { (link, lock, serial) = (nil, nil, nil) }

    private static func sleep(_ link: PhoneLink?) {
        for down in [true, false] { link?.send(.key(sleepKey, down: down)) }
    }

    /// Android's key numbers for "go to sleep" and "wake up": unlike the power button they never do the opposite.
    static let sleepKey = 223, wakeKey = 224
}

/// Locks the phone when nobody is there any more to say that it shouldn't.
///
/// A small command waits on the phone for one line. "keep" means that Pocket mode was switched off: it ends and
/// does nothing. Everything else locks the phone, above all the end of the connection: the cable comes out,
/// the Wi-Fi drops, the mirror is closed, the app quits or crashes.
final class PocketLock: @unchecked Sendable {
    /// Fixed text; the phone's shell reads it. (223 = sleep. The power button, 26, is for phones that don't know it.)
    static let command = "trap '' HUP; echo ready; read -r answer; if [ \"$answer\" != keep ]; then input keyevent 223; "
        + "sleep 1; if dumpsys power | grep -q mWakefulness=Awake; then input keyevent 26; fi; fi"

    private let adb: ADB, serial: String
    private let process = Process()
    private let input = Pipe()
    private let output = OutputBuffer(limit: 4 * 1024)
    private let state = NSLock()
    private var started = false, answered = false
    /// It has ended without having been told anything. On the main thread.
    var onEnd: (() -> Void)?

    init(adb: ADB, serial: String) {
        self.adb = adb
        self.serial = serial
    }

    /// What the phone answered, for "Show Details".
    var said: String { output.text }
    var isArmed: Bool { state.withLock { started && !answered } && process.isRunning }

    /// Starts the command and waits until the phone says that it is listening.
    func arm(timeout: TimeInterval = 6) async -> Bool {
        guard Validation.isSafeSerial(serial) else { return false }
        process.executableURL = adb.executable
        process.arguments = ["-s", serial, "shell", Self.command]
        process.environment = adb.environment
        process.standardInput = input
        let out = Pipe(), output = self.output
        process.standardOutput = out
        process.standardError = out
        out.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { output.append(chunk) }
        }
        process.terminationHandler = { [weak self] _ in
            guard let self, !self.state.withLock({ self.answered }) else { return }
            DispatchQueue.main.async { self.onEnd?() }
        }
        // Writing to a command that is gone must be an error, not the end of the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try process.run() } catch { return false }
        state.withLock { started = true }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            if output.text.contains("ready") { return true }
            try? await Task.sleep(for: .milliseconds(30))
        }
        lockNow()
        return false
    }

    /// The phone stays as it is.
    func disarm() async {
        answer("keep\n")
        await finished(within: 2)
    }

    /// Without waiting; the phone needs about a second.
    func lockNow() { answer("lock\n") }

    /// For the tests: the connection is gone, without a word.
    func hangUp() { try? input.fileHandleForWriting.close() }

    private func answer(_ line: String) {
        let first = state.withLock { () -> Bool in
            defer { answered = true }
            return started && !answered
        }
        guard first else { return }
        try? input.fileHandleForWriting.write(contentsOf: Data(line.utf8))
        try? input.fileHandleForWriting.close()
        // It is done after a second or two. If the phone is gone, adb must not stay behind.
        let process = self.process
        DispatchQueue.global().asyncAfter(deadline: .now() + 6) { if process.isRunning { process.terminate() } }
    }

    func finished(within seconds: TimeInterval) async {
        let deadline = Date().addingTimeInterval(seconds)
        while process.isRunning, Date() < deadline { try? await Task.sleep(for: .milliseconds(30)) }
    }

    func waitUntilFinished(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while process.isRunning, Date() < deadline { usleep(30_000) }
    }
}

extension AppState {
    /// The phone that is being used from this Mac right now, in the mirror or in Mini Mirror on its own.
    var pocketPhone: String? { isMirroring ? mirroredSerial : mac.mini.phoneOnItsOwn }

    /// Makes the phone follow the Pocket switch. The mirror isn't touched. Does nothing when they agree already.
    func applyPocketMode() {
        guard pocketPhone != nil, !switchingScreen, pocketMode != mirroringInPocketMode else { return }
        Task {
            guard let serial = pocketPhone, !switchingScreen, pocketMode != mirroringInPocketMode else { return }
            if pocketMode {
                if let problem = await enterPocketMode(serial), pocketPhone != nil { show(problem) }
            } else { await leavePocketMode() }
            applyPocketMode() // switched once more meanwhile
        }
    }

    /// Into the pocket. Returns what to tell the person when the phone didn't go along; the switch is off then,
    /// because a phone that is lit must not look as if it were safely dark.
    func enterPocketMode(_ serial: String) async -> FriendlyError? {
        guard let adb else { return nil }
        if mirroringInPocketMode, phoneScreen.serial == serial, phoneScreen.isOpen { return nil }
        phoneScreen.onEnd = { [weak self] in self?.pocketLineEnded() }
        switchingScreen = true
        defer { switchingScreen = false }
        switch await phoneScreen.darken(serial: serial, adb: adb) {
        case .dark:
            (mirroringInPocketMode, phoneInHand) = (true, false)
            startPocketGuard(for: serial)
            return nil
        case .ended:
            return nil
        case .failed(let details):
            await leavePocketMode() // lit and not locked: the mirror goes on
            pocketMode = false
            return FriendlyError(title: "Your phone’s screen couldn’t be made dark.",
                                 advice: "Pocket mode is off now: the screen stays on, and the phone doesn’t lock itself when you stop. Try it once more, and if it keeps happening, connect the phone again.",
                                 details: details)
        }
    }

    /// Out of the pocket: everything is as it was before. The phone is lit and not locked, and the mirror carries on.
    private func leavePocketMode() async {
        switchingScreen = true
        defer { switchingScreen = false }
        pocketGuard?.cancel()
        await phoneScreen.release()
        (mirroringInPocketMode, phoneInHand) = (false, false)
    }

    /// The phone isn't used from this Mac any more: it locks itself.
    func endPocketMode() {
        pocketGuard?.cancel()
        pocketGuard = nil
        phoneScreen.end()
        if mirroringInPocketMode { mirroringInPocketMode = false }
        if phoneInHand { phoneInHand = false }
    }

    /// The Mac goes to sleep, for example because its lid was closed. A phone on the Wi-Fi can't tell that from a quiet
    /// line for about a quarter of an hour (adb on the phone never asks whether the Mac is still there), and all that
    /// time it would be awake and unlocked in the bag. So the mirror ends, and the phone locks itself.
    func macWillSleep() {
        guard mirroringInPocketMode else { return }
        if isMirroring { stopMirroring() }
        phoneScreen.endAndWait() // macOS waits for this
        endPocketMode()
    }

    /// Mini Mirror carries on by itself after a pause, and so does its Pocket mode.
    func macWokeUp() { if !isMirroring { applyPocketMode() } }

    /// The line that keeps the phone dark is gone. Mostly the whole connection is, and the mirror ends within a
    /// moment, too. If it doesn't, Pocket mode is put in place again, twice a minute at most.
    private func pocketLineEnded() {
        guard mirroringInPocketMode else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            guard mirroringInPocketMode, !switchingScreen, !phoneScreen.isOpen, let serial = pocketPhone else { return }
            let now = Date(), wasInHand = phoneInHand
            pocketRepairs = pocketRepairs.filter { now.timeIntervalSince($0) < 60 } + [now]
            guard pocketRepairs.count <= 2 else { return pocketMode = false }
            if let problem = await enterPocketMode(serial) {
                if pocketPhone != nil { show(problem) }
            } else if wasInHand { await takePhoneInHand() }
            applyPocketMode()
        }
    }

    // MARK: The phone's own power button

    /// In Pocket mode the phone's screen is dark but the phone is awake. Its power button really puts it to
    /// sleep: nothing is drawn any more, so the mirror stands still. That is how Android works and can't be
    /// switched off. So the app asks the phone every few seconds whether it is still awake (one short read-only
    /// question) and wakes it when it isn't, with its screen still dark. The mirror then shows the lock screen,
    /// ready for the PIN from the Mac's keyboard.
    private func startPocketGuard(for serial: String) {
        pocketGuard?.cancel()
        guard let adb else { return }
        pocketGuard = Task { [weak self] in
            var asleep = 0
            while true {
                try? await Task.sleep(for: .seconds(self?.pocketGuardWait ?? 3))
                guard let self, !Task.isCancelled, self.mirroringInPocketMode else { return }
                if self.phoneInHand || self.switchingScreen { continue } // somebody is using the phone itself
                let awake = await adb.isAwake(serial: serial)
                guard !Task.isCancelled, !self.phoneInHand, !self.switchingScreen else { continue }
                guard awake == false else {
                    asleep = 0
                    continue
                }
                asleep += 1
                if asleep == 1 {
                    // Three times in two minutes means that somebody wants this phone asleep: leave it alone.
                    let now = Date()
                    self.pocketWakeUps = self.pocketWakeUps.filter { now.timeIntervalSince($0) < 120 } + [now]
                    guard self.pocketWakeUps.count <= 3 else { return }
                }
                self.phoneScreen.wakeDark(secondWay: asleep > 1)
            }
        }
    }
}
