import Combine
import Foundation
import Testing
@testable import PhoneMirror

/// Runs `work` on threads of its own, so that programs that are waited for don't take the ones other tests need.
private func onThreads(_ count: Int, _ work: @escaping @Sendable (Int) -> Void) async {
    await withTaskGroup(of: Void.self) { group in
        for index in 0..<count {
            group.addTask {
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    Thread { work(index); done.resume() }.start()
                }
            }
        }
    }
}

private final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var words: [String] = []
    func add(_ word: String) { lock.withLock { words.append(word) } }
    var all: [String] { lock.withLock { words } }
}

/// The app asks adb hundreds of questions an hour. Every answer has to arrive whole and in order, also when the
/// program ends in the very moment its last words are being read, and when it leaves a helper behind that keeps
/// its output open, as adb does when it starts its server. That used to be able to end the whole app.
@Test(.timeLimit(.minutes(3))) func everyAnswerArrivesWholeAndInOrder() async throws {
    let script = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-tests-\(UUID().uuidString).sh")
    try "#!/bin/sh\nsleep 0.3 &\nexec /usr/bin/seq 1 4000\n".write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    defer { try? FileManager.default.removeItem(at: script) }
    let wrong = Tally(), expected = (1...4000).map(String.init).joined(separator: "\n")
    await onThreads(6) { _ in
        for _ in 0..<250 {
            for (program, arguments) in [(script, []), (URL(fileURLWithPath: "/usr/bin/seq"), ["1", "4000"])] {
                let result = ProcessRunner.runBlocking(program, arguments, environment: [:], timeout: 20)
                if result.stdout != expected { wrong.add("\(result.stdout.utf8.count) bytes, \(result.stderr)") }
            }
        }
    }
    let failed = wrong.all.count
    #expect(failed == 0, "\(Set(wrong.all).sorted().prefix(5).joined(separator: " · "))")
}

@Test func theNewestOutputIsKept() {
    let buffer = OutputBuffer(limit: 1000)
    for number in 1...2000 {
        buffer.append(Data("\(number)\n".utf8))
        if number % 97 == 0 {
            let all = (1...number).map { "\($0)\n" }.joined()
            #expect(buffer.text == String(all.suffix(1000)))
        }
    }
    buffer.append(Data(repeating: 65, count: 5000))
    #expect(buffer.text == String(repeating: "A", count: 1000))
}

/// While the panel is open the app looks at its phones every three seconds. When nothing has changed, nothing may be
/// announced: every announcement draws the whole panel again.
@MainActor
@Test(.timeLimit(.minutes(1))) func lookingAgainWithoutNewsDrawsNothing() async throws {
    let phone = try FakePhone(), suite = "speed-tests-\(UUID())"
    let state = AppState(defaults: try #require(UserDefaults(suiteName: suite)), shareOptions: { nil }, tools: (phone.adb, phone.root.appendingPathComponent("scrcpy")))
    defer {
        state.mac.quit(state)
        UserDefaults.standard.removePersistentDomain(forName: suite)
        phone.remove()
    }
    await state.refresh()
    await state.readBatteryIfNeeded()
    #expect(state.devices.map(\.serial) == [phone.serial] && state.battery != nil)
    var announcements = 0
    let watching = state.objectWillChange.sink { announcements += 1 }
    defer { watching.cancel() }
    for _ in 1...3 {
        await state.refresh()
        await state.readBatteryIfNeeded()
    }
    #expect(announcements == 0)
    // News is still announced.
    try phone.set("no-usb", "")
    await state.refresh()
    state.checkQualityIfNeeded()
    await state.readBatteryIfNeeded()
    #expect(announcements > 0 && state.devices.isEmpty && state.battery == nil)
    // The same without a phone.
    announcements = 0
    for _ in 1...3 {
        await state.refresh()
        state.checkQualityIfNeeded()
        await state.readBatteryIfNeeded()
    }
    #expect(announcements == 0)
}

/// macOS keeps about twenty copies of the icon in the menu bar and draws them all for every change, a tenth of a second
/// of work each time. With the frame rate shown that used to be 15 % of a processor core for as long as a mirror was open.
@MainActor
@Test(.timeLimit(.minutes(1))) func theMenuBarIconIsOnlyDrawnForItsOwnNews() async throws {
    let phone = try FakePhone(), suite = "speed-tests-\(UUID())"
    let state = AppState(defaults: try #require(UserDefaults(suiteName: suite)), shareOptions: { nil }, tools: (phone.adb, phone.root.appendingPathComponent("scrcpy")))
    defer {
        state.mac.quit(state)
        UserDefaults.standard.removePersistentDomain(forName: suite)
        phone.remove()
    }
    let icon = MenuBarIconModel(state)
    var drawings = 0, windows = 0
    let watching = [icon.objectWillChange.sink { drawings += 1 }, state.objectWillChange.sink { windows += 1 }]
    defer { watching.forEach { $0.cancel() } }
    let idle = icon.look
    #expect(idle.rate == nil && !idle.hasUpdate)

    // Things the icon doesn't show.
    state.mirroringLabel = "Smooth"
    state.isCheckingQuality = true
    state.isCheckingQuality = false
    state.frameRate.reading = FPSReading(fps: 60, skipped: 0)
    try await Task.sleep(for: .milliseconds(100))
    #expect(drawings == 0 && icon.look == idle)

    // A mirror starts: one new icon. The number only comes when it is asked for.
    state.isMirroring = true
    #expect(await waitFor { icon.look.symbol != idle.symbol })
    #expect(drawings == 1 && icon.look.rate == nil)
    state.showFPS = true
    #expect(await waitFor { icon.look.rate == 60 })

    // A new number every second is too much for the menu bar, and no news at all for the app's windows.
    (drawings, windows) = (0, 0)
    for rate in 30...50 { state.frameRate.reading = FPSReading(fps: rate, skipped: 1) }
    try await Task.sleep(for: .milliseconds(100))
    #expect(drawings == 0 && windows == 0 && icon.look.rate == 60)
    var next = icon.look
    next.rate = 50
    icon.update(next, now: Date().addingTimeInterval(1))
    #expect(icon.look.rate == 60)
    icon.update(next, now: Date().addingTimeInterval(2))
    #expect(icon.look.rate == 50 && drawings == 1)

    // The end is shown at once.
    state.isMirroring = false
    #expect(await waitFor { icon.look == idle })
}

/// Quitting (or logging out) with a mirror and app windows open: scrcpy needs a moment to end, and five of them
/// may not need five times as long.
@MainActor
@Test(.timeLimit(.minutes(1))) func quittingStopsAllWindowsAtTheSameTime() async throws {
    let phone = try AppsPhone(apps: ["com.example.a", "com.example.b", "com.example.c"])
    // This pretend scrcpy takes a second to say goodbye.
    let script = AppsPhone.scrcpyScript.replacingOccurrences(of: "lambda *_: os._exit(0)", with: "lambda *_: (time.sleep(1), os._exit(0))")
    try script.write(to: phone.scrcpy, atomically: true, encoding: .utf8)
    let (state, end) = try phone.app()
    defer { end() }
    state.showToolbar = false
    state.mirror()
    #expect(await waitFor { state.isMirroring && !state.isBusy })
    for name in ["a", "b", "c"] {
        state.openInWindow(PhoneApp(name: name, package: "com.example.\(name)", builtIn: false))
        #expect(await waitFor { !state.isBusy })
    }
    #expect(state.phoneWindows.count == 3)
    let runners = [state.scrcpy] + state.phoneWindowRunners.values
    let start = Date()
    state.stopScrcpyForQuit()
    let seconds = Date().timeIntervalSince(start)
    #expect(runners.allSatisfy { !$0.isRunning })
    #expect(seconds > 0.8 && seconds < 2.2, "\(seconds) s")
}

/// adb's server outlives the app, so at nearly every start there is one from the last time, and it is started again.
/// A phone app in the Dock starts Phone Mirror and wants its window in the same moment: it has to wait until that is
/// done. A window that opens over the old server loses its phone at once.
@MainActor
@Test(.timeLimit(.minutes(1)), arguments: ["mirror", "window", "dock"]) func nothingOpensOverAServerThatIsBeingReplaced(_ way: String) async throws {
    let phone = try FakePhone(), suite = "speed-tests-\(UUID())"
    let scrcpy = phone.root.appendingPathComponent("scrcpy")
    try AppsPhone.scrcpyScript.write(to: scrcpy, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scrcpy.path)
    try phone.set("server-running", "")
    try phone.set("server-path.txt", phone.adb.executable.path)
    let state = AppState(defaults: try #require(UserDefaults(suiteName: suite)), shareOptions: { nil }, tools: (phone.adb, scrcpy))
    defer {
        state.closeAllPhoneWindows()
        state.stopMirroring()
        state.mac.quit(state)
        UserDefaults.standard.removePersistentDomain(forName: suite)
        phone.remove()
    }
    state.showToolbar = false
    state.presentError = { _ in }
    state.mac.dock.opening.showsCard = false
    let app = PhoneApp(name: "Notes", package: "com.example.notes", builtIn: false)

    state.prepareADB() // what the start of the app does first
    switch way {
    case "mirror": state.mirror()
    case "window": state.openInWindow(app)
    default:       state.mac.dock.opening.open(PhoneLauncher(id: PhoneLauncher.newID(), app: app, phone: ""), state)
    }
    #expect(await waitFor { (state.isMirroring || state.phoneWindows.count == 1) && !state.isBusy })
    let calls = phone.calls
    let restarted = try #require(calls.firstIndex(of: "start-server")), asked = try #require(calls.firstIndex { $0.hasPrefix("devices") })
    #expect(calls.first == "server-status" && restarted < asked, "\(calls.prefix(6))")
}

// MARK: - Joining the parts of a recording

/// Every part is read while a thread waits for it. Those may not be the threads that all tasks share: as soon as
/// as many joinings as the Mac has cores ran at once, none of them ever ended.
@Test(.timeLimit(.minutes(1))) func manyJoiningsAtOnceAllEnd() async throws {
    let folder = try FakePhone()
    defer { folder.remove() }
    let one = folder.root.appendingPathComponent("one.mp4"), two = folder.root.appendingPathComponent("two.mp4")
    try await TestVideo.make(one, seconds: 1, sound: true)
    try await TestVideo.make(two, seconds: 1, shade: 90, sound: true)
    try await withThrowingTaskGroup(of: Void.self) { group in
        for number in 0..<ProcessInfo.processInfo.activeProcessorCount * 2 {
            let whole = folder.root.appendingPathComponent("whole \(number).mp4")
            group.addTask { try await VideoJoiner.join([one, two], into: whole) }
        }
        try await group.waitForAll()
    }
}

/// A disk that doesn't answer any more: the app says so after a while, and every part stays a video of its own,
/// also when the joining comes to its end much later.
@MainActor
@Test(.timeLimit(.minutes(1))) func aJoiningThatNeverEndsKeepsTheParts() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let parts = ["one.mp4", "two.mp4"].map(folder.appendingPathComponent)
    for part in parts { try Data(part.lastPathComponent.utf8).write(to: part) }

    let answers = folder.appendingPathComponent("the disk answers"), ended = folder.appendingPathComponent("ended")
    let recording = PhoneRecording(join: { _, whole in
        try Data("whole".utf8).write(to: whole)
        while !FileManager.default.fileExists(atPath: answers.path) { usleep(20_000); await Task.yield() } // doesn't listen
        try Data().write(to: ended)
    }, timeLimit: { _ in 0.2 })
    var outcome: PhoneRecording.Outcome?
    recording.onDone = { outcome = $0 }
    for part in parts { recording.partEnded(part) }
    recording.finish()
    #expect(recording.isJoining)
    #expect(await waitFor { outcome != nil })
    #expect(outcome == .parts(parts, turned: false) && recording.isIdle)

    try Data().write(to: answers)
    let left = ["ended", "one.mp4", "the disk answers", "two.mp4"]
    #expect(await waitFor { (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.sorted() == left })
    #expect(try parts.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) } == ["one.mp4", "two.mp4"])
}
