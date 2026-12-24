import Foundation
import Testing
@testable import PhoneMirror

// "Alerts": the phone's notifications on the Mac. The pretend phone's answers are written the way
// Android's source code prints them (NotificationRecord.dump, Android 11 to 15).

/// One notification, as the phone prints it.
struct PhoneNote {
    var package = "com.whatsapp"
    var tag = "chat"
    var title = "String (Mom)"
    var text = "String (Dinner at 8?)"
    var importance = 4
    var flags = "0x10"
    /// How many messages the chat holds, as Android's MessagingStyle counts them.
    var messages: Int?
    /// New each time an app shows the same notification again, also when nothing changed (NotificationRecord's constructor).
    var interrupted = 1000
    var silenced = false

    var key: String { "0|\(package)|1|\(tag)|10123" }

    var record: String {
        """
            NotificationRecord(0x0a1b2c3d: pkg=\(package) user=UserHandle{0} id=1 tag=\(tag) importance=\(importance) key=\(key): Notification(channel=c shortcut=null))
              flags=\(flags)
              key=\(key)
                      android.title=\(title)
                      android.text=\(text)
        \(messages.map { "              android.messages=Parcelable[] (\($0))\n                [0] Bundle[mParcelledData.dataSize=212]" } ?? "")
              publicNotification=
                      android.title=String (WhatsApp)
                      android.text=String (Contents hidden)
              mIntercept=\(silenced)
              mInterruptionTimeMs=\(interrupted)

        """
    }

    /// The whole answer to the app's question.
    static func output(_ notes: [PhoneNote], extra: String = "", phone: String = "R58N1234", list: String? = nil) -> String {
        "\(phone)\n--- names\n" + (list ?? notes.map(\.key).joined(separator: "\n")) + "\n--- records\n" + notes.map(\.record).joined() + extra + "--- end\n"
    }
}

private func alerts(_ notes: [PhoneNote], extra: String = "") -> [PhoneAlert] {
    guard case .alerts(let list) = PhoneAlert.parse(PhoneNote.output(notes, extra: extra)) else { return [] }
    return list
}

@Test func notificationsAreReadTheWayAndroidPrintsThem() {
    let plain = alerts([PhoneNote()])
    #expect(plain == [PhoneAlert(key: "0|com.whatsapp|1|chat|10123", package: "com.whatsapp", title: "Mom",
                                 text: "Dinner at 8?", stamp: "Mom\nDinner at 8?\n")])
    let odd = alerts([PhoneNote(title: "SpannableString (Mom (home))", text: "null", flags: "SHOW_LIGHTS|AUTO_CANCEL")])
    #expect(odd.first?.title == "Mom (home)" && odd.first?.text == "")
    #expect(alerts([PhoneNote(text: "String (Two lines:\nthe second)")]).first?.text == "Two lines:…")
    #expect(alerts([PhoneNote(messages: 3)]).first?.stamp == "Mom\nDinner at 8?\nParcelable[] (3)")

    // Not worth a banner.
    for note in [PhoneNote(flags: "0x2"), PhoneNote(flags: "0x40"), PhoneNote(flags: "0x218"),
                 PhoneNote(flags: "ONGOING_EVENT|NO_CLEAR"), PhoneNote(flags: "GROUP_SUMMARY"),
                 PhoneNote(importance: 2), PhoneNote(title: "null", text: "null")] {
        #expect(alerts([note]).isEmpty)
    }

    #expect(PhoneAlert.parse("") == .nothing)
    #expect(PhoneAlert.parse("error: device offline\n") == .nothing)
    #expect(PhoneAlert.parse(PhoneNote.output([])) == .alerts([]))
    for old in ["Unknown command: list", "/system/bin/sh: cmd: not found", "No shell command implementation."] {
        #expect(PhoneAlert.parse(PhoneNote.output([PhoneNote()], list: old)) == .notSupported)
    }
    // It came between the two questions: the next look shows it.
    #expect(PhoneAlert.parse(PhoneNote.output([PhoneNote()], list: "")) == .alerts([]))
    // The link broke off in the middle, wherever that was: no answer, not an empty one.
    let whole = PhoneNote.output([PhoneNote(), PhoneNote(tag: "b")])
    for length in stride(from: 0, to: whole.count - 2, by: 7) { #expect(PhoneAlert.parse(String(whole.prefix(length))) == .nothing) }
    #expect(PhoneAlert.phone(in: whole) == "R58N1234" && PhoneAlert.phone(in: "--- names\n") == nil)
}

@Test func aMessageCantPoseAsAnotherApp() {
    let bank = PhoneNote(package: "com.bank.app", tag: "x", title: "String (Your bank)", text: "String (Call this number)")
    // Someone sends a message whose text looks like a second notification.
    let sneaky = PhoneNote(text: "String (hi\n" + bank.record + ")")
    let list = alerts([sneaky])
    #expect(!list.contains { $0.package == "com.bank.app" })
    #expect(alerts([PhoneNote()], extra: bank.record).map(\.package) == ["com.whatsapp"])
    // Even with a real name from the list, it can't claim to be from a different app, or come twice.
    var mixed = PhoneNote(package: "com.bank.app")
    mixed.tag = "chat"
    let stolen = mixed.record.replacingOccurrences(of: "key=" + mixed.key, with: "key=" + PhoneNote().key)
    #expect(alerts([PhoneNote()], extra: stolen).map(\.package) == ["com.whatsapp"])
    // No invisible characters and no endless text in a banner.
    let long = alerts([PhoneNote(title: "String (Mom\u{202E})", text: "String (\(String(repeating: "a", count: 5000)))")])
    #expect(long.first?.title == "Mom" && long.first?.text.count == 300)
}

@Test func theCommandIsFixedAndReadOnly() {
    let command = PhoneAlert.command
    #expect(command.hasPrefix("getprop ro.serialno; echo '--- names'; cmd notification list 2>&1; echo '--- records'; dumpsys notification --noredact | grep -E '"))
    #expect(!command.contains("$") && !command.contains("`") && command.filter { $0 == "'" }.count == 8)
}

@MainActor
final class FakePoster: AlertPoster {
    var allowed = true
    var posted: [(id: String, title: String, subtitle: String, body: String)] = []
    var removed: [String] = []
    var cleared = 0
    func prepare() async -> Bool { allowed }
    func post(id: String, title: String, subtitle: String, body: String, package: String) {
        posted.append((id, title, subtitle, body))
    }
    func remove(_ ids: [String]) { removed += ids }
    func removeAll() { cleared += 1 }
}

@MainActor
@Test func onlyWhatIsNewIsShownAndReadOnesDisappear() {
    let poster = FakePoster()
    var showText = true
    var muted: Set<String> = []
    let watcher = PhoneAlerts(poster: poster, source: { nil }, settings: { (showText, muted, []) })

    // What was already on the phone isn't replayed.
    watcher.take(alerts([PhoneNote()]), from: "A")
    #expect(poster.posted.isEmpty)
    watcher.take(alerts([PhoneNote()]), from: "A")
    #expect(poster.posted.isEmpty)

    // A new one, then a second message in the same chat: the same banner, updated.
    let mail = PhoneNote(package: "com.google.android.gm", title: "String (Invoice)", text: "String (See attachment)")
    watcher.take(alerts([PhoneNote(), mail]), from: "A")
    #expect(poster.posted.map(\.title) == ["Gmail"] && poster.posted[0].subtitle == "Invoice" && poster.posted[0].body == "See attachment")
    var again = mail
    again.text = "String (Second reminder)"
    watcher.take(alerts([PhoneNote(), again]), from: "A")
    #expect(poster.posted.count == 2 && poster.posted[0].id == poster.posted[1].id)

    // Read on the phone: gone from the Mac.
    watcher.take(alerts([PhoneNote()]), from: "A")
    #expect(poster.removed == [poster.posted[0].id])

    // Without text, and muted.
    showText = false
    watcher.take(alerts([PhoneNote(), mail]), from: "A")
    #expect(poster.posted.last?.subtitle == "" && poster.posted.last?.body == "New notification on your phone")
    muted = ["com.google.android.gm"]
    again.text = "String (Third reminder)"
    watcher.take(alerts([PhoneNote(), again]), from: "A")
    #expect(poster.posted.count == 3)

    // Many at once: a few, then a count. Another phone starts with its own first look.
    showText = true
    let many = (0..<9).map { PhoneNote(tag: "t\($0)") }
    watcher.take(alerts(many), from: "A")
    #expect(poster.posted.count == 3 + PhoneAlerts.atOnce + 1)
    #expect(poster.posted.last?.body == "5 more notifications")
    watcher.take(alerts(many), from: "B")
    #expect(poster.posted.count == 3 + PhoneAlerts.atOnce + 1)
    watcher.stop()
    #expect(poster.cleared == 1)
}

@MainActor
@Test func theSameMessageAlertsOnceAndDoNotDisturbStaysQuiet() {
    let poster = FakePoster()
    let watcher = PhoneAlerts(poster: poster, source: { nil }, settings: { (true, [], []) })
    func look(_ notes: [PhoneNote]) { watcher.take(alerts(notes), from: "A") }
    look([])
    var chat = PhoneNote(text: "String (ok)", messages: 1)
    look([chat])
    #expect(poster.posted.count == 1)
    // The app shows the same notification again: every time is new, nothing else is.
    chat.interrupted = 9000
    look([chat])
    #expect(poster.posted.count == 1)
    // Another "ok" is another message.
    chat.messages = 2
    look([chat])
    #expect(poster.posted.count == 2)

    // Do Not Disturb starts: the banner stays, and what comes now is quiet, also when it ends.
    chat.silenced = true
    var night = PhoneNote(tag: "night", silenced: true)
    look([chat, night])
    #expect(poster.posted.count == 2 && poster.removed.isEmpty)
    chat.silenced = false
    night.silenced = false
    look([chat, night])
    #expect(poster.posted.count == 2 && poster.removed.isEmpty)
    night.text = "String (Good morning)"
    look([chat, night])
    #expect(poster.posted.count == 3)

    // "Only alert once": a timer that counts down comes once.
    for (minute, flags) in [(5, "0x8"), (4, "0x8"), (3, "AUTO_CANCEL|ONLY_ALERT_ONCE")] {
        look([chat, night, PhoneNote(package: "com.timer.app", text: "String (\(minute) minutes left)", flags: flags)])
    }
    #expect(poster.posted.count == 4 && poster.posted.last?.body == "5 minutes left")
}

@MainActor
@Test(.timeLimit(.minutes(1))) func theCableAndTheWiFiAreTheSamePhone() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let poster = FakePoster()
    var serial = phone.serial
    let watcher = PhoneAlerts(poster: poster, source: { (phone.adb, serial) }, settings: { (true, [], []) })
    try phone.set("notifications.txt", PhoneNote.output([]))
    await watcher.look()
    try phone.set("notifications.txt", PhoneNote.output([PhoneNote()]))
    await watcher.look()
    #expect(poster.posted.count == 1)
    // The cable is pulled, and it carries on over Wi-Fi: nothing twice, and what is read there leaves the Mac.
    serial = "192.168.1.23:5555"
    await watcher.look()
    #expect(poster.posted.count == 1)
    // An answer that breaks off changes nothing.
    try phone.set("notifications.txt", String(PhoneNote.output([PhoneNote()]).prefix(60)))
    await watcher.look()
    #expect(poster.removed.isEmpty)
    try phone.set("notifications.txt", PhoneNote.output([]))
    await watcher.look()
    #expect(poster.removed == [poster.posted[0].id])
    // Another phone at the same address starts with its own first look.
    try phone.set("notifications.txt", PhoneNote.output([PhoneNote()], phone: "OTHER"))
    await watcher.look()
    #expect(poster.posted.count == 1)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func alertsFollowTheSwitch() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let suite = "alert-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(defaults: defaults, shareOptions: { nil })
    #expect(!state.phoneAlertsOn && state.alertsShowText && state.mutedAlertApps.isEmpty) // off until asked for

    let poster = FakePoster()
    let watcher = PhoneAlerts(poster: poster, source: { (phone.adb, phone.serial) }, settings: { (true, [], []) })
    watcher.interval = .milliseconds(20)
    watcher.onProblem = { state.alertsProblem = $0 }
    state.alerts = watcher
    func wait(_ condition: () -> Bool) async throws {
        let start = Date()
        while !condition(), Date().timeIntervalSince(start) < 15 { try await Task.sleep(for: .milliseconds(20)) }
    }

    try phone.set("notifications.txt", PhoneNote.output([PhoneNote()]))
    state.phoneAlertsOn = true
    #expect(defaults.bool(forKey: "phoneAlerts"))
    try await wait { phone.calls.count >= 2 }
    #expect(poster.posted.isEmpty)
    try phone.set("notifications.txt", PhoneNote.output([PhoneNote(), PhoneNote(tag: "new", text: "String (Where are you?)")]))
    try await wait { !poster.posted.isEmpty }
    #expect(poster.posted.first?.title == "WhatsApp" && poster.posted.first?.body == "Where are you?")

    try phone.set("notifications.txt", PhoneNote.output([PhoneNote()], list: "Unknown command: list"))
    try await wait { state.alertsProblem != nil }
    #expect(state.alertsProblem == .oldAndroid)
    #expect(state.panelNotices(connected: true).contains { $0.id == "alerts" })

    state.phoneAlertsOn = false
    #expect(poster.cleared == 1 && state.alertsProblem == nil)
    try await Task.sleep(for: .milliseconds(300))
    let calls = phone.calls.count
    try await Task.sleep(for: .milliseconds(300))
    #expect(phone.calls.count == calls) // off means the phone isn't asked any more

    poster.allowed = false
    state.phoneAlertsOn = true
    try await wait { state.alertsProblem != nil }
    #expect(state.alertsProblem == .notAllowed)
    poster.allowed = true // in System Settings, with the switch still on
    try await wait { state.alertsProblem != .notAllowed }
    #expect(state.alertsProblem != .notAllowed)
    state.phoneAlertsOn = false
}

@Test func appNamesReadWell() {
    let known = [PhoneApp(name: "My Bank", package: "com.bank.app", builtIn: false)]
    #expect(PhoneAlert.appName("com.bank.app", known: known) == "My Bank")
    #expect(PhoneAlert.appName("com.whatsapp", known: []) == "WhatsApp")
    #expect(PhoneAlert.appName("com.swiggy.android", known: []) == "Swiggy")
    #expect(PhoneAlert.appName("com.app.android", known: []) == "Phone")
}
