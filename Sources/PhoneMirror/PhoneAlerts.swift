import SwiftUI
import UserNotifications

/// "Alerts": the phone's notifications, shown on this Mac. Off until the person switches it on.
///
/// How it works: while it is on and a phone is connected, the app asks the phone every few seconds
/// which notifications it is showing (Android's own `dumpsys notification`, read-only) and shows the
/// new ones with macOS's Notification Center. It needs nothing on the phone beyond USB debugging.
/// The app keeps what it read in memory only, and sends it nowhere.
struct PhoneAlert: Equatable {
    let key: String        // Android's name for this notification
    let package: String
    let title: String
    let text: String
    /// What it says, and for a chat how many messages it holds: a second "ok" is news. (Android's own times are no help:
    /// they are new each time an app shows the same notification again.)
    let stamp: String
    /// The phone shows it without a sound: Do Not Disturb, Bedtime.
    var isSilenced = false
    /// Its app asked for a sound only the first time. What changes later (a timer, a progress) is no news.
    var alertsOnce = false

    /// One fixed command, nothing from outside goes into it. The first part says which phone this is, the second lists the
    /// names of the notifications that really are on it; the third prints them, and `grep` keeps only the
    /// lines that are read below (the full report is long, and nobody needs the rest of it). The last line shows that
    /// nothing is missing.
    static let command = "getprop ro.serialno; echo '--- names'; cmd notification list 2>&1; echo '--- records'; "
        + "dumpsys notification --noredact | grep -E "
        + "'^ *(NotificationRecord\\(0x|key=|flags=|publicNotification=|android\\.title=|android\\.text=|android\\.messages=|mIntercept=)'; "
        + "echo '--- end'"

    /// Which phone answered: the same with a cable and over Wi-Fi, where adb has two names for it.
    static func phone(in output: String) -> String? {
        let first = output.split(whereSeparator: \.isNewline).first.map(String.init) ?? "---"
        return first.hasPrefix("---") ? nil : first
    }

    enum Answer: Equatable {
        case nothing        // the phone didn't answer, or not completely (it just left, or it is busy)
        case notSupported   // Android 10 or older: it doesn't list its notifications by name
        case alerts([PhoneAlert])
    }

    /// Reads that command's answer.
    ///
    /// The text of a message is written by whoever sent it, and it could contain lines that look like
    /// another app's notification. So a record only counts if its name is on the phone's own list and
    /// belongs to the app it claims to come from.
    static func parse(_ output: String) -> Answer {
        var lines = output.split(whereSeparator: \.isNewline)[...]
        guard lines.last == "--- end", let start = lines.firstIndex(of: "--- names"),
              let marker = lines[start...].firstIndex(of: "--- records") else { return .nothing }
        let list = lines[(start + 1)..<marker]
        let names = Set(list.map(String.init).filter { $0.contains("|") })
        lines = lines[(marker + 1)...].dropLast()
        if names.isEmpty {
            // What older phones say to the question. (No names and a record: it came between the two questions.)
            let unknown = ["Unknown command", "not found", "No shell command implementation"]
            return list.contains { line in unknown.contains { line.contains($0) } } ? .notSupported : .alerts([])
        }

        var result: [PhoneAlert] = []
        var taken = Set<String>()
        var record: Record?
        func finish() {
            guard let alert = record?.alert, names.contains(alert.key), taken.insert(alert.key).inserted else { return }
            result.append(alert)
        }
        for line in lines {
            let line = line.drop { $0 == " " }
            if line.hasPrefix("NotificationRecord(0x") {
                finish()
                record = Record(header: line)
            } else {
                record?.read(line)
            }
        }
        finish()
        return .alerts(result)
    }

    /// One record while its lines are being read. The first value for each thing counts.
    private struct Record {
        var package: String
        var importance: Int
        var key: String?
        var flags: String?
        var title: String?
        var text: String?
        var messages: String?
        var silenced = false
        var isPublicPart = false

        init?(header: Substring) {
            guard let package = header.between("pkg=", " user="), let importance = header.between(" importance=", " key=") else { return nil }
            self.package = String(package)
            self.importance = Int(importance) ?? 0
        }

        mutating func read(_ line: Substring) {
            func value(_ name: String) -> String? { line.hasPrefix(name) ? String(line.dropFirst(name.count)) : nil }
            if key == nil, let value = value("key=") { key = value }
            else if flags == nil, let value = value("flags=") { flags = value }
            else if line.hasPrefix("publicNotification=") { isPublicPart = true } // the lock screen's version of it
            else if !isPublicPart, title == nil, let value = value("android.title=") { title = Record.words(value) }
            else if !isPublicPart, text == nil, let value = value("android.text=") { text = Record.words(value) }
            else if value("mIntercept=") == "true" { silenced = true } // the phone's Do Not Disturb
            else if !isPublicPart, messages == nil, let value = value("android.messages=") { messages = value } // "Parcelable[] (3)"
        }

        /// "String (Dinner at 8?)" → "Dinner at 8?". Of a text with several lines only the first one is here.
        static func words(_ value: String) -> String {
            guard let start = value.range(of: " (") else { return "" }
            let text = value[start.upperBound...]
            return text.hasSuffix(")") ? String(text.dropLast()) : text + "…"
        }

        var alert: PhoneAlert? {
            guard let key, Validation.isSafePackageName(package), importance >= 3 else { return nil }
            let parts = key.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count >= 4, parts[1] == package else { return nil }
            // Not worth a banner: music players and downloads (ongoing), background services, and the
            // summary of a group whose messages come one by one anyway.
            guard let flags else { return nil }
            var once = flags.contains("ONLY_ALERT_ONCE")
            if flags.hasPrefix("0x") {
                guard let bits = Int(flags.dropFirst(2), radix: 16), bits & (0x2 | 0x40 | 0x200) == 0 else { return nil }
                once = bits & 0x8 != 0
            } else if ["ONGOING_EVENT", "FOREGROUND_SERVICE", "GROUP_SUMMARY"].contains(where: flags.contains) {
                return nil
            }
            let title = QuickShareInbound.cleanLabel(title ?? "", fallback: "", limit: 80)
            let text = QuickShareInbound.cleanLabel(text ?? "", fallback: "", limit: 300)
            guard !title.isEmpty || !text.isEmpty else { return nil }
            return PhoneAlert(key: key, package: package, title: title, text: text, stamp: [title, text, messages ?? ""].joined(separator: "\n"),
                              isSilenced: silenced, alertsOnce: once)
        }
    }

    /// A name for the app: from the phone's app list if it was loaded, otherwise a good guess.
    static func appName(_ package: String, known: [PhoneApp]) -> String {
        if let app = known.first(where: { $0.package == package }) { return app.name }
        if let name = commonNames[package] { return name }
        let generic: Set = ["android", "app", "apps", "mobile", "client", "main", "com", "org", "in", "io", "co", "net", "google"]
        let part = package.split(separator: ".").last { !generic.contains($0.lowercased()) } ?? "Phone"
        return part.prefix(1).uppercased() + part.dropFirst()
    }

    private static let commonNames = [
        "com.whatsapp": "WhatsApp", "com.whatsapp.w4b": "WhatsApp Business", "org.telegram.messenger": "Telegram",
        "org.thoughtcrime.securesms": "Signal", "com.google.android.apps.messaging": "Messages",
        "com.samsung.android.messaging": "Messages", "com.google.android.gm": "Gmail", "com.google.android.dialer": "Phone",
        "com.android.dialer": "Phone", "com.samsung.android.incallui": "Phone", "com.instagram.android": "Instagram",
        "com.facebook.katana": "Facebook", "com.facebook.orca": "Messenger", "com.twitter.android": "X",
        "com.snapchat.android": "Snapchat", "com.linkedin.android": "LinkedIn", "com.discord": "Discord", "com.Slack": "Slack",
        "com.microsoft.teams": "Teams", "com.microsoft.office.outlook": "Outlook", "com.google.android.calendar": "Calendar",
        "com.google.android.youtube": "YouTube", "com.google.android.apps.maps": "Maps", "com.android.vending": "Play Store",
        "com.google.android.apps.nbu.paisa.user": "Google Pay", "com.phonepe.app": "PhonePe", "net.one97.paytm": "Paytm",
        "com.reddit.frontpage": "Reddit", "com.zhiliaoapp.musically": "TikTok",
    ]
}

private extension Substring {
    func between(_ start: String, _ end: String) -> Substring? {
        guard let from = range(of: start), let to = self[from.upperBound...].range(of: end) else { return nil }
        return self[from.upperBound..<to.lowerBound]
    }
}

extension ADB {
    /// What the phone is showing right now, and which phone it is. Read-only.
    func notifications(serial: String) async -> (answer: PhoneAlert.Answer, phone: String?) {
        guard Validation.isSafeSerial(serial) else { return (.nothing, nil) }
        let result = await ProcessRunner.run(executable, ["-s", serial, "shell", PhoneAlert.command],
                                             environment: environment, timeout: 10, outputLimit: 1024 * 1024)
        return (PhoneAlert.parse(result.stdout), PhoneAlert.phone(in: result.stdout))
    }
}

/// Where alerts go: macOS's Notification Center, or a list in the tests.
@MainActor
protocol AlertPoster: AnyObject {
    /// Asks macOS (and, the first time, the person) for permission.
    func prepare() async -> Bool
    func post(id: String, title: String, subtitle: String, body: String, package: String)
    func remove(_ ids: [String])
    func removeAll()
}

/// Looks at the phone every few seconds and shows what is new.
@MainActor
final class PhoneAlerts {
    enum Problem: Equatable {
        case notAllowed, oldAndroid

        var words: String {
            switch self {
            case .notAllowed: return "Alerts: allow Phone Mirror in System Settings → Notifications."
            case .oldAndroid: return "Alerts need Android 11 or later on the phone."
            }
        }
    }

    /// Told when something stands in the way, and when it is gone again.
    var onProblem: (Problem?) -> Void = { _ in }
    /// While this says true (somebody presents), the phone isn't asked. What is new then comes afterwards.
    var isHeld: () -> Bool = { false }
    private var problem: Problem? { didSet { if problem != oldValue { onProblem(problem) } } }

    private let poster: AlertPoster
    /// The phone to look at, and what is needed to talk to it.
    private let source: () async -> (adb: ADB, serial: String)?
    private let settings: () -> (showText: Bool, muted: Set<String>, apps: [PhoneApp])
    private var loop: Task<Void, Never>?
    /// For each phone: the notifications seen at the last look. The first look only fills this in, so
    /// switching the feature on doesn't replay everything that was already on the phone.
    private var seen: [String: [String: String]] = [:]
    /// Which banner belongs to which notification.
    private var shown: [String: String] = [:]

    var interval: Duration = .seconds(5)
    static let atOnce = 4

    init(poster: AlertPoster, source: @escaping () async -> (adb: ADB, serial: String)?,
         settings: @escaping () -> (showText: Bool, muted: Set<String>, apps: [PhoneApp])) {
        self.poster = poster
        self.source = source
        self.settings = settings
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            var allowed = false
            while !Task.isCancelled {
                guard let self else { return }
                if !allowed { // maybe it was allowed in System Settings meanwhile
                    allowed = await self.poster.prepare()
                    guard !Task.isCancelled else { return }
                    self.problem = allowed ? nil : .notAllowed
                }
                if allowed { await self.look() }
                try? await Task.sleep(for: self.interval)
            }
        }
    }

    /// Switched off: nothing of the phone's stays behind in Notification Center.
    func stop() {
        loop?.cancel()
        loop = nil
        problem = nil
        seen = [:]
        shown = [:]
        poster.removeAll()
    }

    func look() async {
        guard !isHeld() else { return }
        guard let (adb, serial) = await source() else { return }
        let (answer, phone) = await adb.notifications(serial: serial)
        guard !Task.isCancelled, !isHeld() else { return }
        switch answer {
        case .nothing:
            break
        case .notSupported:
            problem = .oldAndroid
        case .alerts(let now):
            problem = nil
            take(now, from: phone ?? serial)
        }
    }

    /// Compares with the last look at this phone and shows the difference.
    func take(_ now: [PhoneAlert], from serial: String) {
        let before = seen[serial]
        seen[serial] = Dictionary(now.map { ($0.key, $0.stamp) }, uniquingKeysWith: { first, _ in first })
        guard let before else { return }

        // Read or swiped away on the phone: take it off the Mac too.
        let gone = before.keys.filter { seen[serial]?[$0] == nil }.compactMap { shown.removeValue(forKey: serial + $0) }
        if !gone.isEmpty { poster.remove(gone) }

        let settings = settings()
        // What the phone is silent about is only remembered: no sound here either, and none when Do Not Disturb ends.
        let fresh = now.filter {
            before[$0.key] != $0.stamp && !$0.isSilenced && !($0.alertsOnce && before[$0.key] != nil) && !settings.muted.contains($0.package)
        }
        for alert in fresh.prefix(Self.atOnce) {
            let id = shown[serial + alert.key] ?? UUID().uuidString
            shown[serial + alert.key] = id
            let app = PhoneAlert.appName(alert.package, known: settings.apps)
            if settings.showText {
                poster.post(id: id, title: app, subtitle: alert.title, body: alert.text, package: alert.package)
            } else {
                poster.post(id: id, title: app, subtitle: "", body: "New notification on your phone", package: alert.package)
            }
        }
        if fresh.count > Self.atOnce {
            poster.post(id: "more", title: "Your phone", subtitle: "", body: "\(fresh.count - Self.atOnce) more notifications", package: "")
        }
    }
}

/// The real thing. Made only when Alerts is on, because macOS allows it only inside an app.
@MainActor
final class SystemAlertPoster: NSObject, AlertPoster, UNUserNotificationCenterDelegate {
    private static let category = "phone-alert"
    private static let mute = "mute"
    private lazy var center = UNUserNotificationCenter.current()

    /// The person clicked a banner, or its "Mute this app" button.
    var onOpen: (String) -> Void = { _ in }
    var onMute: (String) -> Void = { _ in }

    func prepare() async -> Bool {
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(
            identifier: Self.category, actions: [UNNotificationAction(identifier: Self.mute, title: "Mute This App")],
            intentIdentifiers: [])])
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func post(id: String, title: String, subtitle: String, body: String, package: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle
        content.body = body
        content.sound = .default
        content.threadIdentifier = package
        content.userInfo = ["package": package]
        if !package.isEmpty { content.categoryIdentifier = Self.category }
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func remove(_ ids: [String]) { center.removeDeliveredNotifications(withIdentifiers: ids) }
    func removeAll() { center.removeAllDeliveredNotifications() }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let package = response.notification.request.content.userInfo["package"] as? String ?? ""
        let action = response.actionIdentifier
        guard Validation.isSafePackageName(package) else { return }
        await MainActor.run {
            if action == Self.mute { onMute(package) }
            if action == UNNotificationDefaultActionIdentifier { onOpen(package) }
        }
    }
}

// MARK: - The switch

extension AppState {

    /// Made on first use, because macOS's Notification Center is only there inside the real app.
    func makeAlerts() -> PhoneAlerts {
        let poster = SystemAlertPoster()
        poster.onOpen = { [weak self] package in
            guard let self else { return }
            let known = (self.phoneApps?.apps ?? []) + self.favorites
            self.launchApp(PhoneApp(name: PhoneAlert.appName(package, known: known), package: package, builtIn: false))
        }
        poster.onMute = { [weak self] in self?.mutedAlertApps.insert($0) }
        let alerts = PhoneAlerts(poster: poster, source: { [weak self] in
            guard let self, let adb = self.adb else { return nil }
            let devices = await adb.devices()
            if devices != self.devices { self.devices = devices }
            guard let phone = self.currentPhone, phone.isReady else { return nil }
            return (adb, phone.serial)
        }, settings: { [weak self] in
            guard let self else { return (false, [], []) }
            return (self.alertsShowText, self.mutedAlertApps, (self.phoneApps?.apps ?? []) + self.favorites)
        })
        alerts.onProblem = { [weak self] in self?.alertsProblem = $0 }
        alerts.isHeld = { [weak self] in self?.capture.presentation.isPresenting ?? false }
        return alerts
    }

    /// Starts or stops looking so that it matches the switch.
    func applyPhoneAlerts() {
        if phoneAlertsOn {
            if alerts == nil { alerts = makeAlerts() }
            alerts?.start()
        } else {
            alerts?.stop()
        }
    }

    /// The switch in the panel and in Settings. The first time, it says what this does and asks.
    var phoneAlertsSwitch: Binding<Bool> {
        Binding(get: { self.phoneAlertsOn }, set: { wanted in
            guard wanted, !self.defaults.bool(forKey: "phoneAlertsExplained") else {
                self.phoneAlertsOn = wanted
                return
            }
            // After the click is done: a dialog must not open while a view is being updated.
            DispatchQueue.main.async {
                guard Self.explainAlerts() else { return }
                self.defaults.set(true, forKey: "phoneAlertsExplained")
                self.phoneAlertsOn = true
            }
        })
    }

    private static func explainAlerts() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Show your phone’s notifications on this Mac?"
        alert.informativeText = """
            While this is on and your phone is connected, Phone Mirror asks the phone every 5 seconds what is new and shows it here: \
            messages, missed calls, and also codes from your bank. Anyone who can see this Mac’s screen can read them.

            Nothing is sent anywhere, and Phone Mirror saves none of it. macOS lists them in Notification Center until you clear \
            them, or read them on the phone.

            You can hide the text, or mute single apps, in Settings. It needs Android 11 or later.
            """
        alert.addButton(withTitle: "Turn On")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}
