import Foundation
import Testing
@testable import PhoneMirror

// Screenshot, recording, always on top, battery and "Open an App", against the pretend phone.

private let png = ADB.pngSignature + Data("pretend picture".utf8)

@MainActor
@Test func aScreenshotLandsInAFileOfItsOwnAndReplacesNothing() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("screen.bin", data: png)
    let desktop = try phone.macFolder("Desktop")

    let moment = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: .current,
                                year: 2026, month: 11, day: 26, hour: 14, minute: 3, second: 12).date!
    let first = AppState.freeCaptureFile(in: desktop, prefix: "Phone Screenshot", ending: "png", now: moment)
    #expect(first.lastPathComponent == "Phone Screenshot 2026-11-26 at 14.03.12.png")
    #expect(await AppState.saveScreenshot(adb: phone.adb, serial: phone.serial, to: first) == nil)
    #expect(try Data(contentsOf: first) == png)

    // A second one in the same second gets its own name.
    let second = AppState.freeCaptureFile(in: desktop, prefix: "Phone Screenshot", ending: "png", now: moment)
    #expect(second.lastPathComponent == "Phone Screenshot 2026-11-26 at 14.03.12 (2).png")

    // Even if asked to, it never writes over a file that is already there.
    try Data("mine".utf8).write(to: second)
    #expect(await AppState.saveScreenshot(adb: phone.adb, serial: phone.serial, to: second) != nil)
    #expect(try Data(contentsOf: second) == Data("mine".utf8))
}

/// A phone that folds has two screens, and Android 14 says so in the middle of the answer.
@MainActor
@Test func aScreenshotOfAPhoneWithTwoScreensIsAPicture() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("screen.bin", data: png)
    try phone.set("two-screens", "yes")
    let file = try phone.macFolder("Desktop").appendingPathComponent("shot.png")
    #expect(await AppState.saveScreenshot(adb: phone.adb, serial: phone.serial, to: file) == nil)
    #expect(try Data(contentsOf: file) == png)
}

/// A phone that folds has two screens, and Android writes a warning about it in front of the picture.
@MainActor
@Test func aPhoneWithTwoScreensGivesAPictureToo() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let warning = """
    [Warning] Multiple displays were found, but no display id was specified! Defaulting to the first display found, however this default is not guaranteed to be consistent across captures. A display id should be specified.
    A display ID can be specified with the [-d display-id] option.
    See "dumpsys SurfaceFlinger --display-id" for valid display IDs.

    """
    try phone.set("screen.bin", data: Data(warning.utf8) + png)
    let file = try phone.macFolder("Desktop").appendingPathComponent("shot.png")
    #expect(await AppState.saveScreenshot(adb: phone.adb, serial: phone.serial, to: file) == nil)
    #expect(try Data(contentsOf: file) == png)
    guard case .picture(let still) = await CaptureTools.still(adb: phone.adb, serial: phone.serial) else {
        Issue.record("no picture")
        return
    }
    #expect(still == png)
}

@MainActor
@Test func whenThePhoneSendsNoPictureNoFileIsLeft() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("screen.bin", "screencap: Capturing failed.")
    let file = try phone.macFolder("Desktop").appendingPathComponent("shot.png")

    let problem = try #require(await AppState.saveScreenshot(adb: phone.adb, serial: phone.serial, to: file))
    #expect(problem.details.contains("Capturing failed"))
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func theBatteryIsRead() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let battery = try #require(await phone.adb.battery(serial: phone.serial))
    #expect(battery == PhoneBattery(percent: 76, charging: true, temperature: 31.2))
    #expect(battery.menuLine == "🔋 Phone battery: 76%, charging")
    #expect(phone.shellLog == "dumpsys battery\n") // one read-only question, nothing else

    let low = try #require(PhoneBattery(dumpsys: "  status: 3\n  level: 12\n  scale: 100\n  temperature: 434\n"))
    #expect(low.menuLine == "🪫 Phone battery: 12% · 🌡 warm (43 °C)")
    let full = try #require(PhoneBattery(dumpsys: "  status: 5\n  level: 50\n  scale: 50\n"))
    #expect(full.menuLine == "🔋 Phone battery: 100%, full")
    #expect(PhoneBattery(dumpsys: "Can't find service: battery") == nil)
}

@Test func thePhonesAppListIsRead() {
    // As scrcpy 5.0.1 prints it: built-in apps first, a name of 30+ characters puts the package
    // on the next line, then scrcpy's next log line.
    let longName = "A Very Long App Name That Wraps"
    let output = """
    scrcpy 5.0.1 <https://github.com/Genymobile/scrcpy>
    INFO: ADB device found:
    [server] INFO: List of apps:
     * Camera                         com.android.camera
     * Settings                       com.android.settings
     * \(longName)
                                    com.example.longname
     - Google Maps  Go                com.google.android.apps.mapslite
     - WhatsApp                       com.whatsapp
     - Broken; name                   not a package
     - Notes                          com.example.notes
     - WhatsApp again                 com.whatsapp
    INFO: something else
     - After the list                 com.example.after
    """
    let apps = ScrcpyOutput.apps(in: output)
    #expect(apps.map(\.package) == ["com.google.android.apps.mapslite", "com.example.notes", "com.whatsapp",
                                    "com.example.longname", "com.android.camera", "com.android.settings"])
    #expect(apps.first?.name == "Google Maps  Go")
    #expect(apps.first(where: { $0.package == "com.example.longname" })?.name == longName)
    #expect(apps.filter(\.builtIn).count == 3)
    #expect(ScrcpyOutput.apps(in: "ERROR: Could not find any ADB device").isEmpty)
}

@Test func onlyRealPackageNamesGetThrough() {
    for good in ["com.whatsapp", "org.mozilla.firefox", "com.example.my_app2", "a.b"] {
        #expect(Validation.isSafePackageName(good), "\(good)")
    }
    for bad in ["com", "com..foo", ".com.foo", "com.foo.", "1com.foo", "com.1foo", "com.foo bar",
                "com.foo;reboot", "com.foo$(id)", "-p.foo", "com.föö", ""] {
        #expect(!Validation.isSafePackageName(bad), "\(bad)")
    }
}

@Test func openingAnAppAsksThePhoneForThatAppOnly() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let asked = "cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER"
    #expect(await phone.adb.openApp("com.example.notes", serial: phone.serial) == nil)
    #expect(await phone.adb.openApp("com.example.gone", serial: phone.serial)?.contains("No activities found") == true)
    // The phone has the app, but doesn't let it be opened from here.
    #expect(await phone.adb.openApp("com.example.shy", serial: phone.serial)?.contains("SecurityException") == true)
    // A name with anything odd in it never reaches the phone.
    #expect(await phone.adb.openApp("com.example.notes;reboot", serial: phone.serial)?.hasPrefix("Refused") == true)
    #expect(phone.shellLog == """
    \(asked) com.example.notes
    am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -f 0x10200000 -n 'com.example.notes/.Main$Start'
    \(asked) com.example.gone
    \(asked) com.example.shy
    am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -f 0x10200000 -n 'com.example.shy/com.example.other.Main'

    """)
}

/// The phone's shell reads the name of the app's main screen, and it comes from the app.
@Test func onlyAHarmlessMainScreenIsOpened() {
    func screen(_ line: String) -> String? {
        ADB.mainScreen(of: "com.a.b", in: "2 activities found:\n  Activity #0:\n    priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=false\n    \(line)\n  Activity #1:\n    com.a.b/.Second\n")
    }
    for good in ["com.a.b/.Main", "com.a.b/com.other.Main", "com.a.b/.Outer$Inner_2"] { #expect(screen(good) == good) }
    // Anything else is passed over, and the next one is taken.
    for bad in ["com.a.b/.Main';reboot;'", "com.a.b/.Main reboot", "com.a.b/", "com.a.b/.M\u{e4}in", "com.a.bc/.Main", "/.Main", "com.a.b/.Main/x", "com.a.b/.`id`"] {
        #expect(screen(bad) == "com.a.b/.Second", "\(bad)")
    }
    for none in ["No activities found", "", "Unknown command: query-activities", "android/com.android.internal.app.ResolverActivity"] {
        #expect(ADB.mainScreen(of: "com.a.b", in: none) == nil)
    }
    // Words in the app's own name are no error.
    #expect(ADB.wasStarted("Starting: Intent { act=android.intent.action.MAIN cmp=com.error/.ErrorException }\nWarning: Activity not started, its current task has been brought to the front"))
    for refused in ["Starting: Intent { cmp=a.b/.C }\nError type 3\nError: Activity class {a.b/a.b.C} does not exist.",
                    "Starting: Intent { cmp=a.b/.C }\njava.lang.SecurityException: Permission Denial", "/system/bin/sh: am: not found", ""] {
        #expect(!ADB.wasStarted(refused))
    }
}

@Test func theNewMirrorOptionsBecomeScrcpyOptions() {
    var options = MirrorOptions()
    #expect(!options.arguments.contains("--always-on-top"))
    options.alwaysOnTop = true
    options.recordTo = "/Users/someone/Movies/Phone Recording 2026-11-26 at 14.03.12.mp4"
    options.startApp = "com.whatsapp"
    let arguments = options.arguments
    #expect(arguments.contains("--always-on-top"))
    #expect(arguments.contains("--record=/Users/someone/Movies/Phone Recording 2026-11-26 at 14.03.12.mp4"))
    #expect(arguments.contains("--start-app=com.whatsapp"))

    // Anything that isn't what the app itself makes is left out.
    options.recordTo = "relative.mp4"
    options.startApp = "+com.whatsapp"
    #expect(!options.arguments.contains { $0.hasPrefix("--record") || $0.hasPrefix("--start-app") })
    options.recordTo = "/tmp/file.mkv"
    #expect(!options.arguments.contains { $0.hasPrefix("--record") })
}

@MainActor
@Test func theThankYouNoteComesOnceAndNeverOnTheVeryFirstLaunch() throws {
    let suite = "phonemirror-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    // Someone brand new: not at the first launch (Getting Started is open then)…
    #expect(!ThankYouNote.isDue(.launch, defaults: defaults, isFirstLaunch: true))
    // …but once their first mirror has worked.
    #expect(ThankYouNote.isDue(.itJustWorked, defaults: defaults, isFirstLaunch: true))
    // Someone who used the app before: at launch.
    #expect(ThankYouNote.isDue(.launch, defaults: defaults, isFirstLaunch: false))

    // Once shown, never again by itself.
    defaults.set(true, forKey: ThankYouNote.shownKey)
    #expect(!ThankYouNote.isDue(.launch, defaults: defaults, isFirstLaunch: false))
    #expect(!ThankYouNote.isDue(.itJustWorked, defaults: defaults, isFirstLaunch: false))
}
