import Foundation

/// "Reconnect automatically": when Wi-Fi drops or the cable slips out in the middle of a mirror, the
/// app looks for that same phone again for about a minute and starts the mirror as soon as it is back.
///
/// It is bounded on purpose. It only starts after a mirror that was really running, it only ever goes
/// back to the phone that was being mirrored, it stops after a fixed number of tries, and Cancel ends it.
enum Reconnect {
    struct Progress: Equatable {
        let attempt: Int
        let of: Int
    }

    /// Seconds to wait before each try. Quick at first (most Wi-Fi drops last a moment), then slower.
    static let waits: [Double] = [1, 2, 3, 5, 8, 12, 15, 15]
    /// A mirror that ended sooner than this never really worked: trying again would only repeat it.
    static let shortestMirror: TimeInterval = 5
    /// A connection that keeps breaking: after this many times in ten minutes the person is told instead.
    static let mostPerTenMinutes = 5

    /// Only when the phone disappeared while the mirror was running (`ScrcpyOutput.lostConnection`).
    static func isDue(exitCode: Int32, output: String = "", stoppedByUser: Bool, ranFor seconds: TimeInterval, recent: [Date],
                      now: Date = Date()) -> Bool {
        guard ScrcpyOutput.lostConnection(exitCode: exitCode, output: output), !stoppedByUser, seconds >= shortestMirror else { return false }
        return recent.filter { now.timeIntervalSince($0) < 600 }.count < mostPerTenMinutes
    }

    /// Waits for exactly this phone to come back. Returns nil when it didn't, or when cancelled.
    static func waitForPhone(_ serial: String, adb: ADB, waits: [Double] = waits,
                             onAttempt: @MainActor (Progress) -> Void) async -> Device? {
        for (index, seconds) in waits.enumerated() {
            await onAttempt(Progress(attempt: index + 1, of: waits.count))
            try? await Task.sleep(for: .seconds(seconds))
            if Task.isCancelled { return nil }
            var found = await adb.devices().first { $0.serial == serial }
            // A phone in the classic wireless mode ("192.168.1.23:5555") has to be asked again. One that
            // was paired without a cable is reconnected by adb itself, and a cable by plugging it in.
            if found?.isReady != true, let address = Validation.privateHostPort(serial) {
                if found != nil { _ = await adb.run(["disconnect", serial], timeout: 5) } // a dead leftover
                if Task.isCancelled { return nil }
                _ = await adb.connect(ip: address.ip, port: address.port)
                found = await adb.devices().first { $0.serial == serial }
            }
            if Task.isCancelled { return nil }
            if let found, found.isReady { return found }
        }
        return nil
    }
}

extension AppState {
    /// Called when a mirror has ended by itself. Returns false when reconnecting isn't the answer.
    func reconnectIfPossible(to target: Device, ranFor seconds: TimeInterval, exitCode: Int32,
                             stoppedByUser: Bool, output: String) -> Bool {
        guard autoReconnect, !isBusy, let adb,
              Reconnect.isDue(exitCode: exitCode, output: output, stoppedByUser: stoppedByUser, ranFor: seconds, recent: reconnects) else {
            return false
        }
        reconnects = reconnects.filter { Date().timeIntervalSince($0) < 600 } + [Date()]
        mirroredSerial = target.serial // Files and screenshots don't jump to another phone meanwhile
        busyMessage = "Reconnecting to your phone…"
        reconnectTask = Task {
            let phone = await Reconnect.waitForPhone(target.serial, adb: adb) { progress in
                guard !Task.isCancelled else { return }
                self.reconnecting = progress
                self.busyMessage = "Connection lost. Reconnecting (\(progress.attempt) of \(progress.of))…"
            }
            guard !Task.isCancelled else { return }
            reconnectEnded()
            guard let phone else {
                mirroredSerial = nil
                return show(.fromScrcpy(exitCode: exitCode, output: output))
            }
            await launchAgain(on: phone)
        }
        return true
    }

    func cancelReconnect() {
        guard reconnecting != nil || reconnectTask != nil else { return }
        reconnectTask?.cancel()
        reconnectEnded()
        mirroredSerial = nil
        Task { await refresh() }
    }

    private func reconnectEnded() {
        reconnectTask = nil
        reconnecting = nil
        busyMessage = nil
    }
}
