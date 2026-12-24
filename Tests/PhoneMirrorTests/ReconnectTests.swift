import Foundation
import Testing
@testable import PhoneMirror

@Test func onlyADroppedMirrorIsReconnected() {
    let now = Date()
    func due(_ code: Int32, byUser: Bool = false, ran: TimeInterval = 60, recent: [Date] = []) -> Bool {
        Reconnect.isDue(exitCode: code, stoppedByUser: byUser, ranFor: ran, recent: recent, now: now)
    }
    #expect(due(2))
    #expect(!due(0) && !due(1))            // closed by the person, or never started
    #expect(!due(2, byUser: true))         // Stop, or Disconnect Wireless
    #expect(!due(2, ran: 1))               // it never really worked
    // The line broke in the middle of a picture, or of a click.
    func lost(_ code: Int32, _ output: String) -> Bool { Reconnect.isDue(exitCode: code, output: output, stoppedByUser: false, ranFor: 60, recent: [], now: now) }
    #expect(lost(1, "INFO: Renderer: metal\nERROR: Demuxer error") && lost(SIGPIPE, "INFO: Renderer: metal"))
    #expect(!lost(1, "ERROR: Recording failed to /a.mp4\nERROR: Demuxer error") && !lost(1, "ERROR: Controller error") && !lost(SIGSEGV, ""))
    #expect(!lost(1, "ERROR: Demuxer 'video': stream configuration error on the device\nERROR: Demuxer error"))
    #expect(FriendlyError.fromScrcpy(exitCode: 1, output: "ERROR: Demuxer error").title.contains("connection to your phone was lost"))
    #expect(FriendlyError.fromScrcpy(exitCode: 1, output: "ERROR: Recording failed to /a.mp4\nERROR: Demuxer error").title.contains("recording"))
    let recent = Array(repeating: now.addingTimeInterval(-60), count: Reconnect.mostPerTenMinutes)
    #expect(!due(2, recent: recent))       // a link that keeps breaking
    #expect(due(2, recent: recent.map { $0.addingTimeInterval(-900) }))
    #expect(Reconnect.waits.reduce(0, +) < 75)
}

@MainActor
@Test func thePhoneThatCameBackIsFoundAndNoOther() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("no-usb", "")
    var seen: [Int] = []
    let missing = await Reconnect.waitForPhone(phone.serial, adb: phone.adb, waits: [0.01, 0.01]) { seen.append($0.attempt) }
    #expect(missing == nil && seen == [1, 2])

    try FileManager.default.removeItem(at: phone.root.appendingPathComponent("no-usb"))
    let back = await Reconnect.waitForPhone(phone.serial, adb: phone.adb, waits: [0.01, 0.01]) { _ in }
    #expect(back?.serial == phone.serial)
    // Another phone being there is not an answer.
    #expect(await Reconnect.waitForPhone("OTHER", adb: phone.adb, waits: [0.01]) { _ in } == nil)
    #expect(!phone.calls.contains { $0.hasPrefix("connect") })
}

@MainActor
@Test func aPhoneOnClassicWiFiIsAskedAgainAtItsOwnAddressOnly() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    _ = await Reconnect.waitForPhone("192.168.1.23:5555", adb: phone.adb, waits: [0.01]) { _ in }
    #expect(phone.calls.filter { $0.hasPrefix("connect") } == ["connect 192.168.1.23:5555"])
    // A public address is never contacted.
    _ = await Reconnect.waitForPhone("8.8.8.8:5555", adb: phone.adb, waits: [0.01]) { _ in }
    #expect(phone.calls.filter { $0.hasPrefix("connect") }.count == 1)
}

@MainActor
@Test func cancellingStopsTheSearch() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("no-usb", "")
    let adb = phone.adb, serial = phone.serial
    let search = Task { await Reconnect.waitForPhone(serial, adb: adb, waits: [30, 30]) { _ in } }
    try await Task.sleep(for: .milliseconds(100))
    search.cancel()
    let start = Date()
    #expect(await search.value == nil)
    #expect(Date().timeIntervalSince(start) < 5)
}

/// Xiaomi phones have a second switch for clicks and keys. Without it the mirror runs, every click is refused, and
/// nobody was told why.
@MainActor
@Test(.timeLimit(.minutes(1))) func aPhoneThatRefusesClicksIsExplainedOnce() async throws {
    let phone = try AppsPhone(apps: ["com.example.chat"])
    let (state, end) = try phone.app()
    defer { end() }
    var problems: [FriendlyError] = []
    state.presentError = { problems.append($0) }
    state.showToolbar = false
    try phone.set("blocks-clicks")
    for _ in 1...2 {
        state.mirror()
        #expect(await waitFor { state.isMirroring && !state.isBusy && !problems.isEmpty })
        try await Task.sleep(for: .milliseconds(300)) // it is said again and again
        #expect(state.isMirroring && problems.count == 1)
        state.stopMirroring()
        #expect(await waitFor { !state.isMirroring })
    }
    #expect(problems.first?.advice.contains("USB debugging (Security settings)") == true && problems.first?.advice.contains("Restart the phone") == true)
}
