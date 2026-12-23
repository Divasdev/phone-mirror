import AppKit
import SwiftUI
import Testing
@testable import PhoneMirror

private let chat = PhoneApp(name: "Chat", package: "com.example.chat", builtIn: false)

/// The launcher's program, compiled from its source the way build.sh does it. nil when this Mac has no compiler.
private let stub: URL? = {
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Launcher/main.m")
    let program = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-tests-stub-\(UUID().uuidString)")
    let result = ProcessRunner.runBlocking(URL(fileURLWithPath: "/usr/bin/clang"), ["-fobjc-arc", "-Os", "-Wall", "-Werror", "-mmacosx-version-min=14.0",
                                                                                   "-framework", "AppKit", source.path, "-o", program.path],
                                           environment: ProcessRunner.safeEnvironment(adbPath: nil), timeout: 120)
    #expect(result.succeeded, "\(result.combinedOutput)")
    return result.succeeded ? program : nil
}()

private func scratch() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-tests-dock-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func icon() throws -> Data { try #require(LauncherBundle.icns { MacIcon.draw(nil, app: chat, size: $0) }) }

// MARK: The launcher as a file

@Test(.timeLimit(.minutes(3))) func aLauncherIsASignedAppThatOnlyKnowsItsNumber() throws {
    guard let stub else { return }
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let launcher = PhoneLauncher(id: PhoneLauncher.newID(), app: chat, phone: "abc")
    let app = URL(fileURLWithPath: "/Applications/Nowhere.app")
    let place = try LauncherBundle.make(launcher, icon: icon(), stub: stub, opens: app, in: folder.appendingPathComponent("a/b"))
    #expect(place.lastPathComponent == "Chat.app")
    #expect(LauncherBundle.id(of: place) == launcher.id && ToolLocator.BuiltInTools.isExactlyAsSigned(place))

    let info = try #require(Bundle(url: place)?.infoDictionary)
    #expect(info["CFBundleName"] as? String == "Chat" && info["LSUIElement"] as? Bool == true && info["PMAppPath"] as? String == app.path)
    #expect(info["CFBundleURLTypes"] == nil && info["CFBundleDocumentTypes"] == nil) // nothing can call it
    // Neither the app nor the phone is written in it, except for the name people see.
    let resources = place.appendingPathComponent("Contents/Resources"), document = resources.appendingPathComponent("open.phoneapp")
    #expect(try String(contentsOf: document, encoding: .utf8) == launcher.id && LauncherBundle.id(from: document) == launcher.id)
    let plist = try String(contentsOf: place.appendingPathComponent("Contents/Info.plist"), encoding: .utf8)
    #expect(!plist.contains(chat.package) && !plist.contains("abc"))
    let icons = try #require(CGImageSourceCreateWithURL(resources.appendingPathComponent("AppIcon.icns") as CFURL, nil))
    #expect((0..<CGImageSourceGetCount(icons)).compactMap { CGImageSourceCreateImageAtIndex(icons, $0, nil)?.width }.max() == 512)

    // It hands over exactly this document. (--print: it only says so.)
    let says = ProcessRunner.runBlocking(place.appendingPathComponent("Contents/MacOS/launcher"), ["--print"],
                                         environment: ProcessRunner.safeEnvironment(adbPath: nil), timeout: 20)
    #expect(says.succeeded && says.stdout.split(separator: "\n").first.map { URL(fileURLWithPath: String($0)).resolvingSymlinksInPath() }
        == document.resolvingSymlinksInPath())

    // A second one gets a free name; the first one stays as it is.
    let second = try LauncherBundle.make(PhoneLauncher(id: PhoneLauncher.newID(), app: chat, phone: ""), icon: icon(), stub: stub, opens: app, in: place.deletingLastPathComponent())
    #expect(second.lastPathComponent == "Chat 2.app" && LauncherBundle.id(of: place) == launcher.id)
    // Changed afterwards: the signature says so.
    try Data("x".utf8).write(to: resources.appendingPathComponent("more"))
    #expect(!ToolLocator.BuiltInTools.isExactlyAsSigned(place))
}

@Test func launcherNamesAreSafeFileNames() {
    #expect(LauncherBundle.fileName("Chat") == "Chat")
    #expect(LauncherBundle.fileName("../../etc/passwd") == "-..-etc-passwd")
    #expect(LauncherBundle.fileName("...hidden") == "hidden")
    #expect(LauncherBundle.fileName("A: B/C") == "A- B-C")
    #expect(!LauncherBundle.fileName("").isEmpty && !LauncherBundle.fileName("\u{202E}\u{0}").isEmpty)
    #expect(LauncherBundle.fileName(String(repeating: "👩‍👩‍👧‍👦", count: 300)).utf8.count < 255)
    #expect(LauncherBundle.fileName("Banking für Geschäftskunden – Größe") == "Banking für Geschäftskunden – Größe")
}

@Test func onlyDocumentsOfRealLaunchersAreRead() throws {
    let folder = try scratch(), files = FileManager.default
    defer { try? files.removeItem(at: folder) }
    let id = PhoneLauncher.newID()
    func bundle(_ name: String, identifier: String, document: Data) throws -> URL {
        let resources = folder.appendingPathComponent("\(name)/Contents/Resources")
        try files.createDirectory(at: resources, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0)
            .write(to: folder.appendingPathComponent("\(name)/Contents/Info.plist"))
        try document.write(to: resources.appendingPathComponent("open.phoneapp"))
        return resources.appendingPathComponent("open.phoneapp")
    }
    let good = try bundle("good.app", identifier: LauncherBundle.prefix + id, document: Data(id.utf8))
    #expect(LauncherBundle.id(from: good) == id)
    #expect(LauncherBundle.id(from: try bundle("a.app", identifier: "com.example.other", document: Data(id.utf8))) == nil)
    #expect(LauncherBundle.id(from: try bundle("b.app", identifier: LauncherBundle.prefix + PhoneLauncher.newID(), document: Data(id.utf8))) == nil)
    #expect(LauncherBundle.id(from: try bundle("c.app", identifier: LauncherBundle.prefix + id, document: Data(repeating: 97, count: 5_000_000))) == nil)
    #expect(LauncherBundle.id(from: try bundle("d", identifier: LauncherBundle.prefix + id, document: Data(id.utf8))) == nil)
    let loose = folder.appendingPathComponent("open.phoneapp")
    try Data(id.utf8).write(to: loose)
    #expect(LauncherBundle.id(from: loose) == nil)
    let link = folder.appendingPathComponent("good.app/Contents/Resources/link.phoneapp")
    try files.createSymbolicLink(at: link, withDestinationURL: good)
    #expect(LauncherBundle.id(from: link) == nil)
    for text in ["https://example.com/open.phoneapp", "phonemirror://open/com.example.chat", "file:///dev/null", "file:///nowhere/open.phoneapp"] {
        #expect(LauncherBundle.id(from: try #require(URL(string: text))) == nil)
    }
    #expect(LauncherBundle.id(of: URL(fileURLWithPath: "/System/Applications/Calculator.app")) == nil)
    #expect(!PhoneLauncher.isID("ABCDEF00112233445566778899aabbcc") && !PhoneLauncher.isID("abc") && PhoneLauncher.isID(id))
}

@Test func savedLaunchersAreCheckedWhenRead() throws {
    let suite = "dock-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let id = PhoneLauncher.newID()
    defaults.set([["id": id, "name": "Chat\u{202E}", "package": "com.example.chat", "phone": "f"], ["id": id, "package": "com.example.twice"],
                  ["id": "../../x", "package": "com.example.a"], ["id": PhoneLauncher.newID(), "package": "a; rm -rf /"], ["name": "x"]], forKey: PhoneLauncher.key)
    #expect(PhoneLauncher.load(defaults) == [PhoneLauncher(id: id, app: chat, phone: "f")])
    defaults.set("nonsense", forKey: PhoneLauncher.key)
    #expect(PhoneLauncher.load(defaults).isEmpty)
}

// MARK: Adding, opening, removing

/// The app with a pretend phone and a folder of its own for launchers.
@MainActor
private final class DockTest {
    let phone: AppsPhone, state: AppState, dock: DockApps
    var problems: [FriendlyError] = [], trashed: [URL] = []
    private let clean: () -> Void

    init(phoneIsKnown: Bool = true) throws {
        phone = try AppsPhone(apps: ["com.example.chat", "com.example.maps"])
        (state, clean) = try phone.app(phoneIsKnown: phoneIsKnown)
        dock = state.mac.dock
        dock.stub = stub
        dock.phoneMirror = URL(fileURLWithPath: "/Applications/Nowhere.app")
        dock.trash = { [weak self] url in
            self?.trashed.append(url)
            try FileManager.default.removeItem(at: url)
        }
        dock.opening.showsCard = false
        dock.opening.patience = 1.5
        dock.opening.offersOthersAfter = 0.3
        state.presentError = { [weak self] in self?.problems.append($0) }
        state.mac.lookAfter = .seconds(60)
    }

    func end() {
        clean()
        try? FileManager.default.removeItem(at: dock.folder)
    }

    /// Adds the app and gives back the document its launcher hands over.
    func add(_ app: PhoneApp = chat) async throws -> URL {
        let before = dock.launchers.count
        dock.add(app, state)
        #expect(await waitFor { self.dock.adding == nil && self.dock.launchers.count == before + 1 })
        let place = try #require(dock.launchers.last.flatMap { dock.places[$0.id] })
        return place.appendingPathComponent("Contents/Resources/open.phoneapp")
    }
}

@MainActor
@Test(.timeLimit(.minutes(3))) func addingAnAppMakesOneLauncherAndRemovingItUsesTheTrash() async throws {
    guard stub != nil else { return }
    let test = try DockTest()
    defer { test.end() }
    let dock = test.dock
    let document = try await test.add()
    #expect(dock.justAdded == dock.launchers[0].id && test.problems.isEmpty)
    #expect(dock.launchers[0].phone == PhoneProfiles(defaults: test.state.defaults).id(for: "Apps_Phone"))
    #expect(PhoneLauncher.load(test.state.defaults) == dock.launchers)
    #expect(test.state.mac.keptApps(test.state).contains(chat.package)) // its icon is kept
    #expect(!"\(test.state.defaults.dictionaryRepresentation()[PhoneLauncher.key] ?? "")".contains("APPS1"))

    // The same app again: shown, not made twice.
    dock.justAdded = nil
    dock.add(chat, test.state)
    #expect(dock.launchers.count == 1 && dock.adding == nil && dock.justAdded == dock.launchers[0].id)

    // Moved by the person: found again when it is opened from there.
    let launcher = dock.launchers[0], bundle = LauncherBundle.bundle(around: document)
    let moved = dock.folder.deletingLastPathComponent().appendingPathComponent("moved-\(UUID()).app")
    try FileManager.default.moveItem(at: bundle, to: moved)
    defer { try? FileManager.default.removeItem(at: moved) }
    dock.findPlaces()
    #expect(dock.places.isEmpty && dock.launchers.count == 1)
    dock.findElsewhere = { $0 == launcher.id ? moved : nil }
    dock.findPlaces()
    #expect(dock.places[launcher.id] == moved)

    // Another app that took its place is never thrown away.
    let info = moved.appendingPathComponent("Contents/Info.plist"), original = try Data(contentsOf: info)
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.precious"], format: .xml, options: 0).write(to: info)
    dock.remove(launcher, test.state)
    #expect(test.trashed.isEmpty && FileManager.default.fileExists(atPath: moved.path))
    try original.write(to: info)
}

@MainActor
@Test(.timeLimit(.minutes(3))) func removingALauncherTrashesOnlyThatOne() async throws {
    guard stub != nil else { return }
    let test = try DockTest()
    defer { test.end() }
    let first = LauncherBundle.bundle(around: try await test.add())
    let second = LauncherBundle.bundle(around: try await test.add(PhoneApp(name: "Maps", package: "com.example.maps", builtIn: false)))
    test.dock.remove(test.dock.launchers[0], test.state)
    #expect(test.trashed.map(\.lastPathComponent) == [first.lastPathComponent])
    #expect(test.dock.launchers.map(\.app.name) == ["Maps"] && FileManager.default.fileExists(atPath: second.path))
    #expect(PhoneLauncher.load(test.state.defaults).count == 1)
    // Its button now leads nowhere, and the app says so.
    test.dock.started(test.state)
    test.dock.open([first.appendingPathComponent("Contents/Resources/open.phoneapp")], test.state)
    #expect(test.problems.count == 1 && test.dock.opening.step == nil)
    test.dock.open([URL(string: "https://example.com/open.phoneapp")!, URL(fileURLWithPath: "/etc/hosts")], test.state)
    #expect(test.problems.count == 1) // not for us: left alone
}

@MainActor
@Test(.timeLimit(.minutes(3))) func aClickOnALauncherOpensTheAppAndASecondOneBringsItToTheFront() async throws {
    guard stub != nil else { return }
    let test = try DockTest()
    defer { test.end() }
    let document = try await test.add(), state = test.state
    // The click has started Phone Mirror: it comes before the app is ready, and isn't lost.
    state.devices = []
    test.dock.open([document], state)
    #expect(test.dock.opening.step == nil)
    test.dock.started(state)
    #expect(test.dock.opening.step == .looking && state.mac.isBusy)
    #expect(await waitFor { test.dock.opening.step == nil && state.phoneWindows.count == 1 })
    #expect(state.phoneWindows[0].app?.package == chat.package && state.phoneWindows[0].serial == "APPS1")
    #expect(!state.isBusy && test.problems.isEmpty)
    test.dock.open([document], state)
    test.dock.open([document], state)
    #expect(await waitFor { test.dock.opening.step == nil })
    #expect(state.phoneWindows.count == 1 && test.phone.windows.count == 1 && test.problems.isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(3))) func aLauncherWaitsForItsPhoneButNotForEver() async throws {
    guard stub != nil else { return }
    let test = try DockTest()
    defer { test.end() }
    let document = try await test.add(), opening = test.dock.opening
    try test.phone.set("gone")
    test.state.savedIP = nil
    test.dock.started(test.state)
    test.dock.open([document], test.state)
    #expect(await waitFor { if case .problem = opening.step { true } else { false } })
    #expect(test.state.phoneWindows.isEmpty && test.problems.isEmpty)
    // The phone is back.
    test.phone.unset("gone")
    opening.tryAgain()
    #expect(await waitFor { opening.step == nil && test.state.phoneWindows.count == 1 })
    // Cancelled while looking: nothing opens later.
    test.state.closeAllPhoneWindows()
    #expect(await waitFor { test.state.phoneWindows.isEmpty })
    try test.phone.set("gone")
    test.dock.open([document], test.state)
    opening.cancel()
    test.phone.unset("gone")
    try await Task.sleep(for: .seconds(2))
    #expect(opening.step == nil && test.state.phoneWindows.isEmpty && !test.state.isBusy)
}

@MainActor
@Test(.timeLimit(.minutes(3))) func aLauncherOpensOnItsOwnPhoneOrAsks() async throws {
    guard stub != nil else { return }
    let test = try DockTest()
    defer { test.end() }
    let document = try await test.add(), opening = test.dock.opening
    test.dock.started(test.state)
    let other = "OTHER1 device usb:1-2 product:x model:Other_Phone device:y transport_id:2\n"

    // Two phones, one of them the right one, even when the other one is in use.
    try test.phone.set("more-phones.txt", other)
    await test.state.refresh()
    test.state.choosePhone(try #require(test.state.devices.first { $0.serial == "OTHER1" }))
    test.dock.open([document], test.state)
    #expect(await waitFor { opening.step == nil && test.state.phoneWindows.count == 1 })
    #expect(test.state.phoneWindows.first?.serial == "APPS1")
    test.state.closeAllPhoneWindows()
    #expect(await waitFor { test.state.phoneWindows.isEmpty })

    // Two phones of the same model: which one?
    try test.phone.set("more-phones.txt", other.replacingOccurrences(of: "Other_Phone", with: "Apps_Phone"))
    test.dock.open([document], test.state)
    #expect(await waitFor { if case .which(let phones, false) = opening.step { phones.count == 2 } else { false } })
    opening.cancel()

    // The same phone twice, by cable and by Wi-Fi: no question, the cable.
    try test.phone.set("more-phones.txt", "192.168.1.20:5555 device product:x model:Apps_Phone device:y transport_id:3\n")
    try test.phone.set("same-phone.txt", "APPS1")
    test.dock.open([document], test.state)
    #expect(await waitFor { opening.step == nil && test.state.phoneWindows.count == 1 })
    #expect(test.state.phoneWindows.first?.serial == "APPS1")
    test.state.closeAllPhoneWindows()
    #expect(await waitFor { test.state.phoneWindows.isEmpty })
    test.phone.unset("same-phone.txt")

    // Only another phone is there: asked first, and remembered when the person says so.
    try test.phone.set("gone")
    try test.phone.set("more-phones.txt", other)
    test.dock.open([document], test.state)
    #expect(await waitFor { if case .which(let phones, true) = opening.step { phones.map(\.serial) == ["OTHER1"] } else { false } })
    #expect(test.state.phoneWindows.isEmpty)
    opening.always = true
    if case .which(let phones, _) = opening.step { opening.choose(phones[0]) }
    #expect(await waitFor { opening.step == nil && test.state.phoneWindows.first?.serial == "OTHER1" })
    #expect(test.dock.launchers[0].phone == PhoneProfiles(defaults: test.state.defaults).id(for: "Other_Phone"))
    #expect(PhoneLauncher.load(test.state.defaults) == test.dock.launchers)
}

@MainActor
@Test func theIconCanBeDraggedToTheDock() throws {
    let provider = NSItemProvider(object: URL(fileURLWithPath: "/Applications") as NSURL)
    #expect(provider.registeredTypeIdentifiers.contains("public.file-url"))
}

// MARK: Pictures

@MainActor
@Test(.timeLimit(.minutes(3))) func pictureOfTheMacDockApps() async throws {
    guard MacPictures.folder != nil, let stub else { return }
    let state = try MacPictures.state(), dock = state.mac.dock
    defer { try? FileManager.default.removeItem(at: dock.folder) }
    let size = NSSize(width: 440, height: 420)
    try await MacPictures.save(DockAppsView(apps: dock), state, as: "mac-dock-empty.png", size: size)
    dock.stub = stub
    state.mac.icons.put(MacPictures.icon(3), for: MacPictures.apps[7].package)
    for index in [0, 1, 7] {
        dock.add(MacPictures.apps[index], state)
        #expect(await waitFor { dock.adding == nil })
    }
    try FileManager.default.removeItem(at: try #require(dock.places[dock.launchers[1].id]))
    dock.findPlaces()
    try await MacPictures.save(DockAppsView(apps: dock), state, as: "mac-dock.png", size: size)
    state.phoneApps = ("PICTURE", MacPictures.apps)
    try await MacPictures.save(AppChooser(title: "Add to this Mac", chosen: [MacPictures.apps[1].package]) { _ in }, state, as: "mac-chooser.png")

    let opening = dock.opening, launcher = dock.launchers[2]
    opening.showsCard = false
    let phones = [Device(serial: "A", state: "device", model: "Pixel_8", connection: .usb), Device(serial: "B", state: "device", model: "Galaxy_S23_Ultra_Special_Edition", connection: .wifi)]
    for (name, step) in [("looking", AppOpening.Step.looking), ("which", .which(phones, isOther: false)), ("other", .which([phones[1]], isOther: true)),
                         ("gone", .problem(title: "Your phone isn’t connected.", text: "Plug in the cable, or switch on Wi-Fi and wireless debugging on the phone. Then try again."))] {
        opening.showForPictures(launcher, step)
        try await MacPictures.save(AppOpeningView(opening: opening), state, as: "mac-opening-\(name).png")
    }
}
