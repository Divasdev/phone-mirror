import Foundation
import Testing
@testable import PhoneMirror

// The review of 2026-12-24: input from outside that ended the app, made it stand still, or got past a check.

@Test func aNameOfMillionsOfAccentsIsCutShort() {
    // To Swift one letter with a million accents is ONE character, so counting characters doesn't shorten it.
    let raw = "a" + String(repeating: "\u{301}", count: 1_000_000)
    #expect(QuickShareInbound.cleanLabel(raw, fallback: "").utf8.count <= 1000)
    #expect(QuickShareInbound.cleanLabel(String(repeating: "😀 ", count: 100), fallback: "").count == 60)
}

@Test func noSignInFrontHidesAFileOrAPath() async throws {
    try await onItsOwnThread {
        for value in UInt32(0)...0x10FFFF {
            guard let sign = Unicode.Scalar(value) else { continue }
            // Every sign that is invisible or joins the one before it, and a sample of the others. (All 1.1 million passed on
            // 2026-12-24; that takes 15 seconds, which the tests that measure time next to it would notice.)
            let kind = sign.properties
            guard value < 0x300 || kind.isDefaultIgnorableCodePoint || kind.isGraphemeExtend || kind.generalCategory == .format || value % 101 == 0 else { continue }
            for raw in ["\(sign).hidden", ".\(sign)hidden", "a/\(sign)../b", "a\(sign)/../\(sign)b"] {
                let name = QuickShareInbound.cleanFileName(raw)
                if name.unicodeScalars.first == "." || !Validation.isSafeFileName(name) {
                    Issue.record("U+\(String(value, radix: 16)) \(raw.debugDescription) → \(name.debugDescription)")
                }
            }
            let path = "/sdcard/a\(sign)'\(sign);id"
            if Validation.quotedPhonePath(path) != nil { Issue.record("U+\(String(value, radix: 16)) hides a quote") }
            if Validation.isSafePhonePath("/sdcard/\(sign)/../x"), sign != "/" { Issue.record("U+\(String(value, radix: 16)) hides ..") }
        }
    }
}

@Test func labelsStayOnOneLine() async throws {
    try await onItsOwnThread {
        var left: [String] = []
        for value in UInt32(0)...0x10FFFF {
            guard let sign = Unicode.Scalar(value) else { continue }
            let breaks = CharacterSet.newlines.contains(sign) || (0x2060...0x206F).contains(value) || value == 0x61C
            if breaks, QuickShareInbound.cleanLabel("a\(sign)b", fallback: "").unicodeScalars.contains(sign) { left.append(String(value, radix: 16)) }
        }
        #expect(left.isEmpty, "\(left)")
    }
}

@Test func anAbsurdBatteryDoesNotEndTheApp() {
    #expect(PhoneBattery(dumpsys: "level: 9223372036854775807\nscale: 1")?.percent == 100)
}

@Test func anAddressOfNothingDoesNotEndTheApp() {
    #expect(ADB.parseIPFromAddr("    inet / brd 192.168.1.255 scope global wlan0") == nil)
}

@MainActor
@Test func aFileWithADamagedDateDoesNotEndTheApp() {
    // What adb prints for a picture dated before 1970, and one with a size and date that can't be.
    let (files, _) = ADB.parseListing("000081b0 00001000 ffffffffffffffff old.jpg\n000081b0 ffffffffffffffff 7fffffffffffffff odd.jpg\n")
    #expect(files.map(\.name) == ["old.jpg", "odd.jpg"])
    let pictures = PhoneThumbnails()
    for file in files { #expect(pictures.known(file, at: "/sdcard/DCIM/" + file.name) == nil) }
    #expect(files.reduce(0) { $0 + $1.size } > 0)
}

@Test func everyNameInAFolderIsSeen() {
    // The free name for a copy is chosen from this list: a name that is missing here could be replaced.
    let (files, _) = ADB.parseListing("000081b0 00000001 66f6a1b2 \u{301}a.jpg\n000081b0 00000001 66f6a1b2 b\r\n000081b0 00000001 66f6a1b2 c.jpg\n")
    #expect(files.map(\.name).contains("\u{301}a.jpg"))
    #expect(files.map(\.name).contains("c.jpg"))
}

/// Phone storage and Mac disks see "straße" and "STRASSE" as one name; so must the check for a free name.
@Test func aFileIsNotReplacedByOneWhoseNameTheDiskTakesForTheSame() throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.add("Download/Straße.txt", "already on the phone")
    let mac = try phone.macFolder("mac"), file = mac.appendingPathComponent("STRASSE.txt")
    try Data("new".utf8).write(to: file)
    let transfers = FileTransfers()
    transfers.send([file], into: .downloads, using: phone.adb, serial: phone.serial)
    transfers.queue.waitUntilAllOperationsAreFinished()
    #expect(phone.read("Download/Straße.txt") == "already on the phone")
    #expect(phone.names(in: "Download").count == 2)

    // Android's disks also ignore signs nobody sees: "❤️" with and without its variation sign is one name.
    for (there, new) in [("❤.jpg", "❤\u{FE0F}.jpg"), ("ab.txt", "a\u{AD}b.txt"), ("fi.txt", "ﬁ.txt")] {
        var taken = Set([there].map(FileTransfers.diskName))
        #expect(FileTransfers.freeName(for: new, taken: &taken) != new)
    }
}

@Test func aNameAsLongAsADiskAllowsGetsItsNumber() {
    for name in [String(repeating: "ह", count: 83) + ".pdf", String(repeating: "x", count: 255), "a." + String(repeating: "y", count: 253)] {
        var taken = Set([name].map(FileTransfers.diskName))
        for _ in 0..<12 {
            let free = FileTransfers.freeName(for: name, taken: &taken)
            #expect(free != name && Validation.isSafeFileName(free), "\(free.utf8.count) bytes")
        }
    }
}

/// What comes from the phone is marked like a download, so macOS looks at it before it is opened for the first time.
@Test func filesFromThePhoneAreMarkedLikeDownloads() throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.add("Download/tool.dmg")
    try phone.add("Download/Things/inside.zip")
    let mac = try phone.macFolder("mac"), transfers = FileTransfers()
    transfers.save([PhoneItem(name: "tool.dmg", path: "/sdcard/Download/tool.dmg", isFolder: false, size: 1),
                    PhoneItem(name: "Things", path: "/sdcard/Download/Things", isFolder: true, size: 0)],
                   into: mac, using: phone.adb, serial: phone.serial) { _ in }
    transfers.queue.waitUntilAllOperationsAreFinished()
    #expect(transfers.writePromised(PhoneItem(name: "tool.dmg", path: "/sdcard/Download/tool.dmg", isFolder: false, size: 1),
                                    to: mac.appendingPathComponent("dragged.dmg"), using: phone.adb, serial: phone.serial) == nil)
    for name in ["tool.dmg", "Things/inside.zip", "dragged.dmg"] {
        let mark = try mac.appendingPathComponent(name).resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
        #expect(mark?["LSQuarantineAgentName"] as? String == "Phone Mirror", "\(name)")
    }
}

/// An app on the phone can bring an icon that was made to be slow: a drawing of thousands of curves crossing each other
/// kept the Mac busy for minutes.
@Test(.timeLimit(.minutes(2))) func anIconMadeToBeSlowIsGivenUp() async throws {
    let curves = "M0,0" + (0..<900).map { "C\($0 * 37 % 100),\($0 * 91 % 100) \($0 * 53 % 100),\($0 * 17 % 100) \($0 * 71 % 100),\($0 * 29 % 100)" }.joined()
    let path = try #require(IconPath.path(curves))
    try await onItsOwnThread {
        var shape = IconVector.Shape(path: path)
        (shape.stroke, shape.strokeWidth, shape.cap, shape.join) = (.color(0x80FF_0000), 20, .round, .round)
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        #expect(IconPainter.icon(.vector(IconVector(size: CGSize(width: 100, height: 100), alpha: 1, tint: nil, parts: Array(repeating: .shape(shape), count: 200))), size: 512) == nil)
        #expect(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9 < 20) // 200 of them would take minutes
    }
    // One drawing alone may not be endless either, and what people have is far below that.
    #expect(IconPath.path("M0,0" + String(repeating: "c1,2 3,4 5,6", count: 4000)) == nil)
    #expect(IconPath.path("M0,0" + String(repeating: "c1,2 3,4 5,6", count: 2700)) != nil) // as long as Android's tools allow
}

// MARK: Damaged answers from the phone, damaged settings

/// A text as the phone could send it if it wanted to do harm: pieces doubled, dropped, cut off and swapped, and absurd numbers and
/// signs in between. The same every time.
private struct Damage {
    var dice: SplitMix
    init(_ seed: UInt64) { dice = SplitMix(seed: seed) }

    private static let odd = ["", " ", "\n", "\r\n", "\r", "\t", "\0", "/", "=", "|", "(", ")", "{", "}", ",", "-", "'", "\"", "$(id)", "`id`", "..", "\u{301}", "\u{200D}", "\u{202E}", "\u{2028}",
                              "ß", "🙂", "٣", "-1", "0", "9223372036854775807", "-9223372036854775808", "99999999999999999999999", "1e999", "nan", "inf", "0x", "ffffffffffffffff"]

    mutating func text(_ good: String) -> String {
        var parts = Array(good.unicodeScalars).split(maxSplits: 400, omittingEmptySubsequences: false) { " \n=:,|".unicodeScalars.contains($0) || dice.next() % 23 == 0 }
            .map { part in String(String.UnicodeScalarView(part)) }
        for _ in 0..<Int.random(in: 1...8, using: &dice) {
            guard !parts.isEmpty else { break }
            let at = Int.random(in: 0..<parts.count, using: &dice)
            switch Int.random(in: 0..<6, using: &dice) {
            case 0: parts.remove(at: at)
            case 1: parts.insert(parts[at], at: at)
            case 2: parts.swapAt(at, Int.random(in: 0..<parts.count, using: &dice))
            case 3: parts = Array(parts[..<at])
            default: parts[at] = Self.odd.randomElement(using: &dice)!
            }
        }
        return parts.joined(separator: [" ", "\n", ""].randomElement(using: &dice)!)
    }

    /// Anything a settings file can hold.
    mutating func value(_ words: [String], deep: Int = 0) -> Any {
        switch Int.random(in: 0..<(deep > 3 ? 6 : 9), using: &dice) {
        case 0: return [Int.min, -1, 0, 1, 7, 100, 5000, .max].randomElement(using: &dice)!
        case 1: return [Double.nan, -.infinity, .infinity, 1e300, 0.5].randomElement(using: &dice)!
        case 2: return Bool.random(using: &dice)
        case 3: return Data([1, 2, 3])
        case 4: return Date(timeIntervalSince1970: 1e12)
        case 5: return words.randomElement(using: &dice)!
        case 6: return (0..<Int.random(in: 0...6, using: &dice)).map { _ in value(words, deep: deep + 1) }
        default:
            return Dictionary((0..<Int.random(in: 0...7, using: &dice)).map { _ in (words.randomElement(using: &dice)!, value(words, deep: deep + 1)) }, uniquingKeysWith: { $1 })
        }
    }
}

@Test(.timeLimit(.minutes(5))) func damagedAnswersFromThePhoneNeverEndTheApp() async throws {
    try await onItsOwnThread {
        var damage = Damage(2026)
        let alerts = "0|com.example.chat|1|t|10123\n--- records\n" + PhoneNote(package: "com.example.chat", tag: "t").record
        let list = "[server] INFO: List of apps:\n * Camera                         com.android.camera\n - A name of thirty letters or more\n                                  com.example.longname\n - Chat  com.example.chat\n"
        let cameras = "[server] INFO: List of cameras:\n    --camera-id=0    (back, 4000x3000, fps={15, 24, 30, 60})\n        - 1920x1080\n      High speed capture (--camera-high-speed):\n        - 1280x720 (fps={120, 240})\n    --camera-id=1    (front, 3264x2448, fps={15, 30})\n        - 640x480\n"
        let displays = "Display #0 (activities from top to bottom):\n  mResumedActivity: ActivityRecord{1 u0 com.example.chat/.Main t1}\nDisplay #5 (x):\n"
        let folder = "000041f9 00000d24 66f6a1b2 DCIM\n000081b0 0001e240 66f6a1b2 photo one.jpg\n"
        let files = "package:/data/app/~~a==/com.example.chat-b==/base.apk=com.example.chat versionCode:12\n"
        let services = "List of discovered mdns services\nadb-1234-abc\t_adb-tls-connect._tcp\t192.168.1.20:40123\n"
        let devices = "List of devices attached\nabc123 device usb:1 product:x model:M_1 transport_id:4\n192.168.1.20:5555 offline\n"
        for _ in 0..<1500 { // (4000 passed on 2026-12-24)
            if case .alerts(let found) = PhoneAlert.parse(damage.text(alerts)) {
                for alert in found { #expect(Validation.isSafePackageName(alert.package) && alert.title.count <= 80 && alert.text.count <= 300) }
            }
            for app in ScrcpyOutput.apps(in: damage.text(list)) { #expect(Validation.isSafePackageName(app.package)) }
            _ = PhoneCameras(damage.text(cameras)).allows(30, front: true)
            _ = AppRefusal.wentElsewhere("com.example.chat", damage.text(displays))
            _ = AppRefusal(damage.text(displays))
            for file in ADB.parseListing(damage.text(folder)).files { #expect(Validation.isSafeFileName(file.name) && file.size >= 0) }
            for app in ApkOnPhone.list(damage.text(files)).values { #expect(Validation.isSafePackageName(app.package) && ApkOnPhone.isSafePath(app.path)) }
            for service in ADB.parseMDNSServices(damage.text(services)) { #expect(Validation.parseIPv4(service.ip) != nil) }
            for device in ADB.parseDevices(damage.text(devices)) { #expect(Validation.isSafeSerial(device.serial)) }
            _ = PhoneBattery(dumpsys: damage.text("Current Battery Service state:\n  AC powered: false\n  USB powered: true\n  status: 2\n  level: 81\n  scale: 100\n  temperature: 312\n"))
            _ = ADB.parseIPFromAddr(damage.text("    inet 192.168.1.20/24 brd 192.168.1.255 scope global wlan0"))
            _ = ADB.parseIPFromRoute(damage.text("192.168.1.0/24 dev wlan0 proto kernel scope link src 192.168.1.20"))
            _ = ADB.parseWifiFrequency(damage.text("Wifi is connected to x\nWifiInfo: SSID: x, Link speed: 390Mbps, Frequency: 5180MHz"))
            _ = ADB.parseAwake(damage.text("  mWakefulness=Awake"))
            _ = PingResult.parse(damage.text("64 bytes from 192.168.1.20: icmp_seq=0 ttl=64 time=12.3 ms\n1 packets transmitted, 1 packets received, 0.0% packet loss\n"), sent: 5)
        }
    }
}

@MainActor
@Test(.timeLimit(.minutes(5))) func damagedSettingsNeverStopTheApp() async throws {
    var damage = Damage(1624)
    let words = ["id", "name", "apps", "package", "phone", "shape", "x", "y", "height", "last", "com.example.chat", "a; reboot", "tablet", "files", "mirror", "0,topLeft,440", "1,bottomRight,99999999999",
                 "192.168.1.20", "8.8.8.8", "40-4352", "2026-12-23", "9999-99-99", "", "\u{301}", String(repeating: "ab", count: 16)]
    let keys = ["settingsVersion", "preset", "favoriteApps", "workspaces", "phoneLaunchers", "miniMirrorPlaces", "miniMirrorOnTop", "phoneProfiles", "phoneProfileSalt", "panelTools", "toolbarTools", "captures",
                "phoneAlertsMuted", "shortcut.mirror", "shortcutsOn", "lastPhoneIP", "lastWasHotspot", "supportAskedDay", "supporter", "supportNever", "supportPageOpened", "thankYouShown", "updateCheckedAt",
                "updateSnoozedUntil", "updateSnoozedBuild", "usageCountID", "usageCountSentDays", "filesLook", "filesOrder", "screenshotFolder", "recordingFolder", "screenshotCountdown", "recordingCountdown",
                "copyTextLanguage", "cameraPosition", "cameraQuality", "cameraRate", "presentationBackground", "appWindowShape", "servicesVersion", "clipboardSync", "bigUpdateNoteShown", "a key nobody knows"]
    let suite = "damaged-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    for round in 0..<40 { // (300 passed on 2026-12-24)
        try await Task.sleep(for: .milliseconds(5)) // other tests need the main thread, too
        for key in keys { defaults.set(damage.value(words), forKey: key) }
        #expect(AppState.loadFavorites(defaults).allSatisfy { Validation.isSafePackageName($0.package) })
        #expect(Workspace.load(defaults).allSatisfy { $0.items.allSatisfy { Validation.isSafePackageName($0.app.package) } })
        #expect(PhoneLauncher.load(defaults).allSatisfy { PhoneLauncher.isID($0.id) && Validation.isSafePackageName($0.app.package) })
        #expect((0..<2).contains(MiniPlace.saved(defaults, arrangement: "last", screens: 2).screen))
        guard round % 10 == 0 else { continue }
        let state = AppState(defaults: defaults, shareOptions: { nil })
        #expect(state.savedIP.map(Validation.isPrivateLANIPv4) ?? true)
    }
}

// MARK: Files and folders in the way

/// Whatever goes wrong while an update is put in place, there is an app afterwards.
@Test func anUpdateThatCannotBePutInPlaceLeavesTheOldApp() throws {
    let files = FileManager.default, folder = files.temporaryDirectory.appendingPathComponent("phonemirror-swap-\(UUID())")
    defer { try? files.removeItem(at: folder) }
    let app = folder.appendingPathComponent("Applications/Phone Mirror.app"), staging = folder.appendingPathComponent("staging")
    try files.createDirectory(at: app, withIntermediateDirectories: true)
    try files.createDirectory(at: staging, withIntermediateDirectories: true)
    try Data("old".utf8).write(to: app.appendingPathComponent("version"))
    // The new copy has vanished; then even the folder it was in.
    #expect(throws: (any Error).self) { try Updater.swap(app, with: staging.appendingPathComponent("Phone Mirror.app")) }
    #expect(try Data(contentsOf: app.appendingPathComponent("version")) == Data("old".utf8))
    #expect(throws: (any Error).self) { try Updater.swap(app, with: folder.appendingPathComponent("gone/Phone Mirror.app")) }
    #expect(try Data(contentsOf: app.appendingPathComponent("version")) == Data("old".utf8))
}
