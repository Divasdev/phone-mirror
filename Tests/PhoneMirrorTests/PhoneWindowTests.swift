import Foundation
import Testing
@testable import PhoneMirror

@Test func anAppWindowGetsItsOwnDisplayAndNothingElse() {
    let chat = PhoneApp(name: "Chat", package: "com.example.chat", builtIn: false)
    let usb = PhoneWindowOptions.app(chat, shape: .phone, realKeyboard: false, audio: true, overWiFi: false, alwaysOnTop: false)
    #expect(usb.contains("--new-display=1080x2160/420"))
    #expect(usb.contains("--start-app=com.example.chat"))
    #expect(usb.contains("--display-ime-policy=local"))
    // The phone's own screen is left alone: never darkened, locked or recorded by an app window.
    for option in ["--turn-screen-off", "--power-off-on-close", "--no-audio", "--no-mouse-hover"] {
        #expect(!usb.contains(option))
    }
    let wifi = PhoneWindowOptions.app(chat, shape: .tablet, realKeyboard: true, audio: false, overWiFi: true, alwaysOnTop: true)
    #expect(wifi.contains("--new-display=1920x1200/240"))
    for option in ["--no-audio", "--no-mouse-hover", "--always-on-top", "--keyboard=uhid"] { #expect(wifi.contains(option)) }

    let bad = PhoneApp(name: "Bad", package: "com.example;reboot", builtIn: false)
    #expect(PhoneWindowOptions.app(bad, shape: .phone, realKeyboard: false, audio: false, overWiFi: false, alwaysOnTop: false).isEmpty)
}

@Test func aWindowTitleFromThePhoneIsCleaned() {
    #expect(PhoneWindowOptions.title("Chat") == "--window-title=Chat")
    #expect(PhoneWindowOptions.title("A\nB\u{202E}C") == "--window-title=A B C")
    #expect(PhoneWindowOptions.title("  ") == "--window-title=Phone App")
}

@Test func aFailedAppWindowSaysWhatToDo() {
    let window = PhoneWindow(content: .app(PhoneApp(name: "Chat", package: "com.example.chat", builtIn: false)), serial: "A")
    #expect(FriendlyError.fromPhoneWindow(window, exitCode: 1, output: "New virtual display is not supported").advice.contains("Android 10"))
    #expect(FriendlyError.fromPhoneWindow(window, exitCode: 2, output: "").title.contains("lost the connection"))
    #expect(FriendlyError.fromPhoneWindow(window, exitCode: 1, output: "").advice.contains("in the mirror"))
}

/// The engine inside the app must know every option an app window uses (needs ./release.sh).
@Test func theBuiltInScrcpyKnowsTheWindowOptions() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let scrcpy = root.appendingPathComponent("Vendor/engine/scrcpy")
    guard FileManager.default.isExecutableFile(atPath: scrcpy.path) else { return }
    let help = await ProcessRunner.run(scrcpy, ["--help"], environment: [:], outputLimit: 256 * 1024).combinedOutput
    let app = PhoneApp(name: "Chat", package: "com.example.chat", builtIn: false)
    for option in PhoneWindowOptions.app(app, shape: .phone, realKeyboard: true, gamepad: true, audio: false, overWiFi: true, alwaysOnTop: true)
        + CameraShot(facing: .back, recordTo: URL(fileURLWithPath: "/a.mp4")).arguments(alwaysOnTop: true) {
        let name = String(option.prefix { $0 != "=" })
        #expect(help.contains(name), "scrcpy doesn't know \(name)")
    }
}

@MainActor
@Test func pinnedAppsAreRememberedAndLimited() throws {
    let suite = "favorite-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(defaults: defaults, shareOptions: { nil })
    let apps = (1...12).map { PhoneApp(name: "App \($0)", package: "com.example.app\($0)", builtIn: false) }
    for app in apps { state.toggleFavorite(app) }
    #expect(state.favorites == Array(apps.prefix(AppState.maxFavorites)))
    state.toggleFavorite(apps[0])
    #expect(AppState(defaults: defaults).favorites == Array(apps[1...9]))
    // Moved about, and never over the edge.
    state.moveFavorite(apps[1].package, to: 2)
    state.moveFavorite(apps[9].package, to: -5)
    state.moveFavorite(apps[4].package, to: 99)
    #expect(state.favorites.map(\.package) == [9, 2, 3, 1, 5, 6, 7, 8, 4].map { apps[$0].package })
    #expect(AppState(defaults: defaults).favorites == state.favorites)
    // Edited settings can't smuggle in something the phone's shell would read.
    defaults.set([["name": "X", "package": "com.example;reboot"], ["name": "Y"], ["name": "Z", "package": "com.example.z"],
                  ["name": "Z again", "package": "com.example.z"]], forKey: "favoriteApps")
    #expect(AppState(defaults: defaults).favorites.map(\.name) == ["Z"])
}

@MainActor
@Test func searchingFindsAppsByName() {
    let apps = ["Café", "Maps", "Music"].map { PhoneApp(name: $0, package: "com.example.x\($0.count)", builtIn: false) }
    #expect(AppsPage.matching("cafe", in: apps).map(\.name) == ["Café"])
    #expect(AppsPage.matching("  ", in: apps).count == 3)
    #expect(AppsPage.matching("m", in: apps).count >= 2)
    #expect((0..<8).contains(AppTile.colour("com.example.a")))
}

@Test func theCameraUsesTheMicrophoneOnlyWhileRecording() {
    let look = CameraShot(facing: .front).arguments(alwaysOnTop: false)
    #expect(look.contains("--video-source=camera") && look.contains("--camera-facing=front") && look.contains("--no-audio"))
    #expect(!look.contains { $0.hasPrefix("--record") })
    let file = URL(fileURLWithPath: "/Users/you/Movies/Phone Camera.mp4")
    let record = CameraShot(facing: .back, recordTo: file).arguments(alwaysOnTop: true)
    #expect(record.contains("--record=/Users/you/Movies/Phone Camera.mp4"))
    #expect(record.contains("--no-audio-playback") && !record.contains("--no-audio") && record.contains("--always-on-top"))
    let window = PhoneWindow(content: .camera(CameraShot(facing: .back, recordTo: file)), serial: "A")
    #expect(window.recording == file && window.title == "Back Camera")
    #expect(FriendlyError.fromPhoneWindow(window, exitCode: 1, output: "Camera mirroring is not supported").advice.contains("Android 12"))
    // A call takes the camera away: scrcpy ends as if the phone had gone, but the cable isn't to blame.
    for line in ["[server] WARN: Camera disconnected\nWARN: Device disconnected", "[server] ERROR: Camera configuration error", "[server] ERROR: Camera error"] {
        let problem = FriendlyError.fromPhoneWindow(window, exitCode: 2, output: line)
        #expect(problem.title.contains("camera stopped") && !problem.advice.contains("cable"))
    }
    #expect(FriendlyError.fromPhoneWindow(window, exitCode: 2, output: "WARN: Device disconnected").advice.contains("cable"))
}

@Test func aGameControllerIsPassedOnOnlyWhenAskedFor() {
    #expect(!MirrorOptions().arguments.contains { $0.hasPrefix("--gamepad") })
    #expect(MirrorOptions(gamepad: true).arguments.contains("--gamepad=uhid"))
    let game = PhoneApp(name: "Game", package: "com.example.game", builtIn: false)
    #expect(PhoneWindowOptions.app(game, shape: .phone, realKeyboard: false, gamepad: true, audio: true, overWiFi: false,
                                   alwaysOnTop: false).contains("--gamepad=uhid"))
}

@MainActor
@Test func aDraggedAppMakesTheOthersMakeRoom() {
    func target(_ from: Int, _ x: CGFloat, _ y: CGFloat, count: Int) -> Int {
        FavoritesRow.target(from: from, by: CGSize(width: x, height: y), width: 60, count: count)
    }
    #expect(target(0, 20, 0, count: 5) == 0)      // not half way yet
    #expect(target(0, 40, 0, count: 5) == 1)
    #expect(target(0, 900, 0, count: 5) == 4)     // stays in its row
    #expect(target(1, 0, 60, count: 10) == 6)     // the place below
    #expect(target(1, 0, 60, count: 5) == 1)      // there is no row below
    #expect(target(4, 0, 60, count: 7) == 6)      // the last one, when the place is empty
    #expect(target(6, -999, -999, count: 7) == 0)
}

@Test func anAppThatRefusesIsRecognised() {
    #expect(AppRefusal("[server] WARN: Cannot create launch intent for app com.example.a") == .refused)
    #expect(AppRefusal("java.lang.SecurityException: Permission Denial: starting Intent { act=x } from null with launchDisplayId=5") == .refused)
    #expect(AppRefusal("[server] WARN: No app found for package \"com.example.a\"") == .notInstalled)
    #expect(AppRefusal("[server] INFO: New display: 1080x2160/420 (id=5)") == nil)
    #expect(AppRefusal("SecurityException: Injecting input events requires the caller") == nil)

    // The display with the focus comes first in the answer, and one more line about the whole phone comes last.
    let mine = "com.example.a/.Main", home = "com.miui.home/.Launcher"
    for android in 10...16 {
        func answer(_ displays: [(Int, String?)]) -> String { DisplaysAnswer.text(android: android, displays) }
        #expect(AppRefusal.wentElsewhere("com.example.a", answer([(0, mine), (5, nil)])))
        #expect(AppRefusal.wentElsewhere("com.example.a", answer([(0, mine), (5, "com.android.launcher3/.SecondaryHome")])))
        #expect(AppRefusal.wentElsewhere("com.example.a", answer([(5, nil), (0, mine)])))
        #expect(!AppRefusal.wentElsewhere("com.example.a", answer([(5, mine), (0, home)])))
        #expect(!AppRefusal.wentElsewhere("com.example.a", answer([(0, home), (5, mine)])))
        #expect(!AppRefusal.wentElsewhere("com.example.a", answer([(5, mine), (0, nil)]))) // the phone is locked
        #expect(!AppRefusal.wentElsewhere("com.example.a", answer([(0, mine), (5, mine)]))) // in both places: fine
        #expect(!AppRefusal.wentElsewhere("com.example.a", answer([(0, mine)])))            // the new display isn't named
        #expect(!AppRefusal.wentElsewhere("com.example", answer([(0, mine), (5, nil)])))    // another app with a similar name
    }
    #expect(!AppRefusal.wentElsewhere("com.example.a", ""))
}

/// What a phone prints for `AppRefusal.question`: ActivityTaskManagerService.dumpActivitiesLocked of Android 10 to 16.
enum DisplaysAnswer {
    static func text(android: Int, _ displays: [(display: Int, front: String?)]) -> String {
        func record(_ name: String) -> String { "ActivityRecord{6a1f0d2 u0 \(name) t12}" }
        var lines: [String] = []
        for (display, front) in displays {
            lines.append("Display #\(display) (activities from top to bottom):")
            guard let front else { continue }
            lines.append(android >= 13 ? "    topResumedActivity=\(record(front))" : "    mResumedActivity: \(record(front))")
            if android == 10 { lines.append(" ResumedActivity:\(record(front))") }
        }
        if let front = displays.first?.front { lines.append("  ResumedActivity: \(record(front))") }
        return lines.map { $0 + "\n" }.joined()
    }
}

@Test func aWindowKeepsItsPlace() {
    // An upright phone app: 380 x 760 under a title bar of 32.
    let place = WindowPlace(window: CGRect(x: 100, y: 50, width: 380, height: 792), shape: .phone, titleBar: 28)
    #expect(place == WindowPlace(x: 100, y: 82, height: 760))
    #expect(place.window(.phone, titleBar: 32) == CGRect(x: 100, y: 50, width: 380, height: 792))
    // The same app turned: 760 x 380. It starts upright again, as tall as it was wide.
    #expect(WindowPlace(window: CGRect(x: 0, y: 0, width: 760, height: 412), shape: .phone, titleBar: 32).height == 760)
    #expect(WindowPlace(window: CGRect(x: 0, y: 0, width: 960, height: 632), shape: .tablet, titleBar: 32) == WindowPlace(x: 0, y: 32, height: 600))
    #expect(place.arguments == ["--window-x=100", "--window-y=82", "--window-height=760"])
}

@Test func aWindowAlwaysLandsOnADisplay() {
    let main = CGRect(x: 0, y: 25, width: 1440, height: 800), left = CGRect(x: -1920, y: 0, width: 1920, height: 1055)
    let there = WindowPlace(x: -1000, y: 200, height: 700)
    #expect(there.fitted(.phone, on: [main, left], titleBar: 32) == there)
    let moved = there.fitted(.phone, on: [main], titleBar: 32) // that display is gone
    #expect(main.contains(moved.window(.phone, titleBar: 32)))
    #expect(moved.height == 700)
    for (x, y, height) in [(1400, 700, 760), (-50, -900, 3000), (0, 0, 10), (5000, 5000, 760)] {
        for shape in AppWindowShape.allCases {
            let fitted = WindowPlace(x: x, y: y, height: height).fitted(shape, on: [main], titleBar: 32)
            #expect(main.insetBy(dx: -1, dy: -1).contains(fitted.window(shape, titleBar: 32)))
            #expect(fitted.height >= 200)
        }
    }
}

@MainActor
@Test func whatDidNotOpenIsSaidOnce() {
    #expect(AppState.leftOut(missing: [], tooMany: []) == nil)
    let one = AppState.leftOut(missing: ["Chat"], tooMany: [])
    #expect(one?.title == "One app didn’t open." && one?.advice == "“Chat” isn’t on this phone.")
    let many = AppState.leftOut(missing: ["Chat"], tooMany: ["Maps", "Notes"])
    #expect(many?.title == "3 apps didn’t open.")
    #expect(many?.advice.contains("“Maps” and “Notes”") == true && many?.advice.contains("4 windows") == true)
}

// MARK: - With the pretend phone and the pretend scrcpy

private func phoneApp(_ letter: String) -> PhoneApp { PhoneApp(name: letter.uppercased(), package: "com.example.\(letter)", builtIn: false) }

@MainActor
@Test(.timeLimit(.minutes(2))) func aSecondClickDoesNotOpenAnAppTwice() async throws {
    let phone = try AppsPhone(apps: ["com.example.a"])
    let (state, clean) = try phone.app()
    defer { clean() }
    state.openInWindow(phoneApp("a"))
    #expect(state.busyMessage == "Opening A…")
    #expect(await waitFor { state.phoneWindows.count == 1 && !state.isBusy })
    // From the pinned apps the same app comes with other details; it is still the same app.
    state.openInWindow(PhoneApp(name: "A", package: "com.example.a", builtIn: true))
    try await Task.sleep(for: .milliseconds(300))
    #expect(phone.windows.count == 1 && state.phoneWindows.count == 1)
    #expect(phone.windows[0].contains("-s APPS1") || phone.windows[0].contains("--serial=APPS1"))
}

@MainActor
@Test(.timeLimit(.minutes(2))) func anAppThatRefusesIsOfferedInTheMirror() async throws {
    let phone = try AppsPhone(apps: ["com.example.a", "com.example.b"])
    let (state, clean) = try phone.app()
    defer { clean() }
    var said: [FriendlyError] = []
    state.presentError = { said.append($0) }
    state.mac.lookAfter = .milliseconds(100)

    try phone.set("refuses-com.example.a")
    state.openInWindow(phoneApp("a"))
    #expect(await waitFor { !said.isEmpty })
    #expect(said.first?.wayOut?.title == "Open in Mirror" && state.phoneWindows.isEmpty)

    // Android said nothing, but the app is on the phone's own screen and the window is empty.
    try phone.set("displays.txt", DisplaysAnswer.text(android: 14, [(0, "com.example.b/.Main"), (5, nil)]))
    state.openInWindow(phoneApp("b"))
    #expect(await waitFor { said.count == 2 })
    #expect(said.last?.title.contains("“B”") == true && said.last?.wayOut != nil)
    #expect(await waitFor { state.phoneWindows.isEmpty })
}

@MainActor
@Test(.timeLimit(.minutes(2))) func severalWindowsOpenOneAfterTheOther() async throws {
    let phone = try AppsPhone(apps: ["a", "b", "c", "d", "e"].map { "com.example.\($0)" })
    let (state, clean) = try phone.app()
    defer { clean() }
    try phone.set("takes-long")
    let plans = ["a", "x", "b", "c", "d", "e"].map { AppState.WindowPlan(app: phoneApp($0), shape: .phone, place: WindowPlace(x: 40, y: 80, height: 500)) }
    let running = Task { await state.openWindowsNow(plans, on: nil, called: "Work") }
    #expect(await waitFor { phone.windows.count == 1 })
    try await Task.sleep(for: .milliseconds(400))
    #expect(phone.windows.count == 1) // the second one waits until the first has its picture
    let problem = await running.value
    #expect(phone.windows.count == AppState.maxPhoneWindows && state.phoneWindows.count == AppState.maxPhoneWindows)
    #expect(problem?.title == "2 apps didn’t open.")
    #expect(problem?.advice.contains("“X” isn’t on this phone.") == true && problem?.advice.contains("“E”") == true)
    #expect(phone.windows.allSatisfy { $0.contains("--window-x=") && $0.contains("--window-height=500") })
}

@MainActor
@Test(.timeLimit(.minutes(2))) func lostWindowsAreOfferedAgainAndNeverOpenByThemselves() async throws {
    let phone = try AppsPhone(apps: ["com.example.a", "com.example.b"])
    let (state, clean) = try phone.app()
    defer { clean() }
    var said: [FriendlyError] = []
    state.presentError = { said.append($0) }
    #expect(await state.openWindowsNow([.init(app: phoneApp("a"), shape: .phone), .init(app: phoneApp("b"), shape: .tablet)], on: nil, called: nil) == nil)
    #expect(state.mac.notices(for: state).isEmpty)

    try phone.set("gone")
    try phone.set("unplugged")
    #expect(await waitFor { state.phoneWindows.isEmpty })
    state.devices = []
    #expect(await waitFor { !said.isEmpty })
    try await Task.sleep(for: .milliseconds(300))
    #expect(said.count == 1 && said[0].title == "“A” and “B” lost the connection to your phone.")
    #expect(state.mac.notices(for: state).isEmpty) // the phone isn't back yet

    phone.unset("gone")
    phone.unset("unplugged")
    state.devices = [Device(serial: "OTHER", state: "device", model: "Other", connection: .usb)]
    #expect(state.mac.notices(for: state).isEmpty) // another phone is not that phone
    state.devices = [phone.device]
    let notice = try #require(state.mac.notices(for: state).first)
    #expect(notice.button == "Open Again" && phone.windows.count == 2)
    notice.action?()
    #expect(await waitFor { state.phoneWindows.count == 2 && !state.isBusy })
    #expect(phone.windows[2].contains("com.example.a") && phone.windows[3].contains("--new-display=1920x1200/240"))
    #expect(state.mac.notices(for: state).isEmpty)
    // Nothing about it on disk.
    #expect(!"\(state.defaults.dictionaryRepresentation())".contains("com.example."))
}

@MainActor
@Test func anAppWindowHasTheAppsOwnIconInTheDock() throws {
    let engine = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-tests-engine-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: engine, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: engine) }
    try ApkMaker.png(.gray, size: 16).write(to: engine.appendingPathComponent("disconnected.png"))
    let icons = AppIcons(folder: engine.appendingPathComponent("none")) { $0 }
    icons.put(.init(image: try #require(IconPainter.picture(ApkMaker.png(.green, size: 512))), fillsSquare: true), for: "com.example.a")
    let icon = try #require(AppDockIcon.make(for: phoneApp("a"), icons: icons, engineFolder: engine.path))
    #expect(icon.environment["SCRCPY_ICON_DIR"] == icon.folder.path)
    #expect(try FileManager.default.contentsOfDirectory(atPath: icon.folder.path).sorted() == ["disconnected.png", "scrcpy.png"])
    #expect(try FileManager.default.attributesOfItem(atPath: icon.folder.path)[.posixPermissions] as? Int == 0o700)
    icon.remove()
    #expect(!FileManager.default.fileExists(atPath: icon.folder.path))
    #expect(AppDockIcon.make(for: phoneApp("a"), icons: icons, engineFolder: nil) == nil) // Homebrew's scrcpy keeps its own
}
