import AppKit
import SwiftUI
import Testing

@testable @preconcurrency import PhoneMirror

/// Drives the Files window's model against the pretend phone, the way the window does.
@MainActor
private func browser(for phone: FakePhone, connected: Bool = true) -> FileBrowser {
    let browser = FileBrowser()
    let adb = phone.adb, device = phone.device
    browser.findPhone = { connected ? (adb, [device], device) : (adb, [], nil) }
    return browser
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    let start = Date()
    while !condition(), Date().timeIntervalSince(start) < 10 {
        try await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor
@Test(.timeLimit(.minutes(1))) func theWindowShowsAFolderAndFollowsDoubleClicks() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.add("Download/report.pdf")
    try phone.add("Download/.secret")
    try phone.add("Download/Trips/day1.jpg")

    let browser = browser(for: phone)
    browser.reload()
    try await waitUntil { !browser.isLoading }
    #expect(browser.files.map(\.name).sorted() == ["Trips", "report.pdf"])
    #expect(browser.notice == nil)
    #expect(browser.linkLine == "USB cable")
    #expect(browser.isConnected)

    browser.open(browser.folder.child("Trips"))
    try await waitUntil { !browser.isLoading }
    #expect(browser.folder.path == "/sdcard/Download/Trips")
    #expect(browser.files.map(\.name) == ["day1.jpg"])

    browser.goUp()
    browser.goUp()
    browser.goUp() // can't go above the shared storage
    try await waitUntil { !browser.isLoading }
    #expect(browser.folder == PhoneFolder())
    #expect(!browser.canGoUp)
    #expect(browser.files.map(\.name) == ["Download"])
}

@MainActor
@Test(.timeLimit(.minutes(1))) func theWindowExplainsEmptyFoldersAndAMissingPhone() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }

    let connected = browser(for: phone)
    connected.reload()
    try await waitUntil { !connected.isLoading }
    #expect(connected.notice?.hasPrefix("This folder is empty.") == true)

    connected.open(PhoneFolder(names: ["DCIM", "Screenshots"])) // not on this phone
    try await waitUntil { !connected.isLoading }
    #expect(connected.notice?.hasPrefix("Nothing to show here.") == true)

    let unplugged = browser(for: phone, connected: false)
    unplugged.reload()
    try await waitUntil { !unplugged.isLoading }
    #expect(unplugged.notice?.hasPrefix("No phone connected") == true)
    #expect(!unplugged.isConnected)
    unplugged.send([URL(fileURLWithPath: "/etc/hosts")])
    #expect(unplugged.resultLine == "Connect your phone first, then drop the files again.")
}

@MainActor
@Test(.timeLimit(.minutes(1))) func droppedFilesArriveAndTheListUpdates() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.add("Download/Trips/day1.jpg")
    let mac = try phone.macFolder("mac")
    let song = mac.appendingPathComponent("song.mp3")
    try "la la".write(to: song, atomically: true, encoding: .utf8)

    let browser = browser(for: phone)
    browser.reload()
    try await waitUntil { !browser.isLoading }

    // Dropped on the list: goes into the folder on screen, and the list shows it.
    browser.send([song])
    try await waitUntil { browser.resultLine != nil && !browser.isLoading }
    #expect(browser.resultLine == "✓ Copied 1 item")
    #expect(browser.activity == nil)
    #expect(browser.files.map(\.name).sorted() == ["Trips", "song.mp3"])

    // Dropped on a folder row: goes inside that folder.
    browser.send([song], to: browser.folder.child("Trips"))
    try await waitUntil { browser.resultLine != nil && !browser.isLoading && !browser.transfers.isBusy }
    #expect(phone.names(in: "Download/Trips") == ["day1.jpg", "song.mp3"])

    // The same file again is kept next to the first one, not written over it.
    browser.send([song])
    try await waitUntil { browser.files.count == 3 }
    #expect(phone.names(in: "Download") == ["Trips", "song (2).mp3", "song.mp3"])
}

/// Saves a picture of the window so its layout can be looked at:
///   PHONEMIRROR_SNAPSHOTS=/some/folder swift test
@MainActor
@Test(.timeLimit(.minutes(1))) func pictureOfTheWindow() async throws {
    guard let folder = ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"] else { return }
    let phone = try FakePhone()
    defer { phone.remove() }
    for name in ["IMG_20261005_184502.jpg", "IMG_20261005_184733.jpg", "VID_20261004_201145.mp4",
                 "Screenshot_2026-10-06-07-12-44-812_com.android.chrome.jpg", "notes for class.pdf", "song.mp3"] {
        try phone.add("Download/" + name, String(repeating: "x", count: 1000 + name.count * 9000))
    }
    try phone.add("Download/Trips/day1.jpg")
    try phone.add("Download/WhatsApp Documents/a.pdf")

    _ = NSApplication.shared
    let browser = browser(for: phone)
    let host = NSHostingView(rootView: FilesView().environmentObject(browser))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 490),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "Phone Files"
    window.isReleasedWhenClosed = false // ARC owns it; AppKit must not free it a second time
    window.appearance = pictureAppearance
    window.contentView = host
    window.orderBack(nil)

    func snap(_ name: String) throws {
        host.layoutSubtreeIfNeeded()
        try savePicture(of: window, to: URL(fileURLWithPath: folder).appendingPathComponent(name))
    }

    browser.reload()
    try await waitUntil { !browser.isLoading }
    try await Task.sleep(for: .milliseconds(400))
    try snap("files-window.png")

    browser.open(PhoneFolder(names: ["Movies"]))
    try await waitUntil { !browser.isLoading }
    try await Task.sleep(for: .milliseconds(400))
    try snap("files-window-empty.png")
    window.close()
}

@Test func setupGuideReadsThePhoneStatusFromAdb() {
    typealias Status = SetupGuide.PhoneStatus
    func device(_ serial: String, _ state: String) -> Device {
        Device(serial: serial, state: state, model: nil, connection: ADB.connectionType(for: serial))
    }
    #expect(Status.from([]) == .notFound)
    #expect(Status.from([device("abc123", "unauthorized")]) == .waitingForAllow)
    #expect(Status.from([device("abc123", "offline")]) == .notFound)
    #expect(Status.from([device("abc123", "device")]) == .ready("USB cable"))
    #expect(Status.from([device("192.168.1.50:5555", "device")]) == .ready("Wi-Fi"))
    #expect(Status.from([device("192.168.1.50:5555", "device"), device("abc123", "device")]) == .ready("USB cable"))

    #expect(Status.waitingForAllow.debuggingIsOn && !Status.waitingForAllow.isReady)
    #expect(!Status.notFound.debuggingIsOn)
}

/// Saves pictures of the Getting Started window:
///   PHONEMIRROR_SNAPSHOTS=/some/folder swift test --filter pictureOfTheSetupWindow
@MainActor
@Test(.timeLimit(.minutes(1))) func pictureOfTheSetupWindow() async throws {
    guard let folder = ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"] else { return }
    _ = NSApplication.shared
    let states: [(String, SetupGuide)] = [
        ("setup-choice.png", SetupGuide(engineFound: true, engineLine: "Included", phone: .notFound)),
        ("setup-allow.png", SetupGuide(engineFound: true, engineLine: "Included", phone: .waitingForAllow)),
        ("setup-waiting.png", SetupGuide(engineFound: true, engineLine: "scrcpy 5.0.1, included in the app", phone: .notFound)),
        ("setup-ready.png", SetupGuide(engineFound: true, engineLine: "scrcpy 5.0.1, included in the app", phone: .ready("USB cable"))),
        ("setup-share.png", SetupGuide(engineFound: true, engineLine: "Included", phone: .notFound)),
        ("setup-no-engine.png", SetupGuide(engineFound: false, engineLine: "Not found on this Mac", phone: .notFound)),
    ]
    for (name, guide) in states {
        if guide.engineFound && name != "setup-choice.png" { guide.route = name == "setup-share.png" ? .share : .usb }
        let host = NSHostingView(rootView: SetupView().environmentObject(guide))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 560),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Getting Started"
        window.isReleasedWhenClosed = false // ARC owns it; AppKit must not free it a second time
        window.appearance = pictureAppearance
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()

        try savePicture(of: window, to: URL(fileURLWithPath: folder).appendingPathComponent(name))
        window.close()
    }
}

/// Pictures of the "Pair Without Cable" window:
///   PHONEMIRROR_SNAPSHOTS=/some/folder swift test --filter pictureOfThePairingWindow
@MainActor
@Test(.timeLimit(.minutes(1))) func pictureOfThePairingWindow() async throws {
    guard let folder = ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"] else { return }
    _ = NSApplication.shared
    let states: [(String, WirelessPairing.Step)] = [
        ("pairing-waiting.png", .looking),
        ("pairing-code.png", .looking),
        ("pairing-connected.png", .connected("POCO X4 Pro")),
        ("pairing-not-found.png", .pairedNotConnected),
        ("pairing-failed.png", .failed("The phone didn’t accept the pairing. On the phone, go back and tap “Pair device with QR code” again, then click Try Again here.")),
    ]
    for (name, step) in states {
        let pairing = WirelessPairing(adb: { nil }, step: step)
        pairing.codeMode = name == "pairing-code.png"
        let host = NSHostingView(rootView: PairingView().environmentObject(pairing))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 600),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Pair Without Cable"
        window.isReleasedWhenClosed = false
        window.appearance = pictureAppearance
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()

        try savePicture(of: window, to: URL(fileURLWithPath: folder).appendingPathComponent(name))
        window.close()
    }
}

/// Pictures of the update window: the news, the steps after "Download", and a security fix:
///   PHONEMIRROR_SNAPSHOTS=/some/folder swift test --filter pictureOfTheUpdateWindow
@MainActor
@Test(.timeLimit(.minutes(1))) func pictureOfTheUpdateWindow() async throws {
    guard let folder = ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"] else { return }
    _ = NSApplication.shared
    let normal = try releaseFeed()
    let fix = NewVersion(version: "1.6.1", build: 13, important: true,
                         headline: "A fix for Quick Share.", news: ["Quick Share checks what a phone sends more strictly"])
    let broken = UpdateWindowModel(version: normal, installed: "1.5")
    broken.problem = "the download broke off. Check the internet connection"
    let states: [(String, UpdateWindowModel)] = [
        ("update-now.png", UpdateWindowModel(version: normal, installed: "1.5", step: .downloading(0.6))),
        ("update-problem.png", broken),
        ("update-news.png", UpdateWindowModel(version: normal, installed: "1.5")),
        ("update-steps.png", UpdateWindowModel(version: normal, installed: "1.5", downloaded: true)),
        ("update-important.png", UpdateWindowModel(version: fix, installed: "1.6")),
    ]
    for (name, model) in states {
        let host = NSHostingView(rootView: UpdateView().environmentObject(model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 520),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Update Phone Mirror"
        window.isReleasedWhenClosed = false
        window.appearance = pictureAppearance
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        try savePicture(of: window, to: URL(fileURLWithPath: folder).appendingPathComponent(name))
        window.close()
    }
}

/// A picture of the thank-you note:
///   PHONEMIRROR_SNAPSHOTS=/some/folder swift test --filter pictureOfTheThankYouNote
@MainActor
@Test(.timeLimit(.minutes(1))) func pictureOfTheThankYouNote() async throws {
    guard let folder = ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"] else { return }
    _ = NSApplication.shared
    let host = NSHostingView(rootView: ThankYouView())
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 400),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = "A Note from Divas"
    window.isReleasedWhenClosed = false
    window.appearance = pictureAppearance
    window.contentView = host
    window.setContentSize(host.fittingSize)
    window.orderBack(nil)
    try await Task.sleep(for: .milliseconds(300))
    host.layoutSubtreeIfNeeded()
    try savePicture(of: window, to: URL(fileURLWithPath: folder).appendingPathComponent("thank-you.png"))
    window.close()
}

/// Pictures of the support card in its three states:
///   PHONEMIRROR_SNAPSHOTS=/some/folder swift test --filter pictureOfTheSupportCard
@MainActor
@Test(.timeLimit(.minutes(1))) func pictureOfTheSupportCard() async throws {
    guard let folder = ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"] else { return }
    _ = NSApplication.shared
    let suite = "phonemirror-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    for (name, step) in [("support-ask.png", SupportAsk.Step.ask), ("support-check.png", .check), ("support-thanks.png", .thanks)] {
        let panel = SupportCard.makePanel(SupportAsk(defaults: defaults, step: step, open: { _ in })) {}
        panel.appearance = pictureAppearance
        panel.orderBack(nil)
        try await Task.sleep(for: .milliseconds(300))
        panel.contentView?.layoutSubtreeIfNeeded()
        try savePicture(of: panel, to: URL(fileURLWithPath: folder).appendingPathComponent(name))
        panel.close()
    }
}

/// Pictures of the Quick Share card in its three main states, for the website:
///   PHONEMIRROR_SNAPSHOTS=/some/folder swift test --filter pictureOfTheQuickShareCard
@MainActor
@Test(.timeLimit(.minutes(1))) func pictureOfTheQuickShareCard() async throws {
    guard let folder = ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"] else { return }
    _ = NSApplication.shared
    let share = IncomingShare(id: UUID(), sender: "Pixel 8", senderKind: .phone, code: "4821",
                              contents: .files([.init(name: "IMG_20261012_101502.jpg", size: 3_400_000),
                                                .init(name: "IMG_20261012_101733.jpg", size: 3_100_000),
                                                .init(name: "notes for class.pdf", size: 900_000)]),
                              totalBytes: 7_400_000)
    let saved = ["IMG_20261012_101502.jpg", "IMG_20261012_101733.jpg", "notes for class.pdf"]
        .map { URL(fileURLWithPath: "/Users/you/Downloads/" + $0) }
    let states: [(String, ShareCard)] = [
        ("quick-share-ask.png", ShareCard(share: share)),
        ("quick-share-receiving.png", ShareCard(share: share, phase: .receiving, receivedBytes: 4_600_000)),
        ("quick-share-saved.png", ShareCard(share: share, phase: .done(.saved(saved)), receivedBytes: 7_400_000)),
    ]
    for (name, card) in states {
        let host = NSHostingView(rootView: ShareCardView(card: card))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Quick Share"
        window.isReleasedWhenClosed = false // ARC owns it; AppKit must not free it a second time
        window.appearance = pictureAppearance
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()

        try savePicture(of: window, to: URL(fileURLWithPath: folder).appendingPathComponent(name))
        window.close()
    }
}

@MainActor
@Test(.timeLimit(.minutes(1))) func pictureOfTheSendWindow() async throws {
    guard let folder = ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"] else { return }
    _ = NSApplication.shared
    let source = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-send-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: source) }
    let files = try ["Beach.jpg", "Trip plan with a rather long name for a file.pdf", "Song.m4a"].map { name in
        let url = source.appendingPathComponent(name)
        try Data(count: 2_400_000).write(to: url)
        return url
    }
    let phone = try nearbyDevice("Pixel 8"), tablet = try nearbyDevice("Galaxy Tab", kind: .tablet)
    let states: [(String, PhoneSending)] = [
        ("send-empty.png", PhoneSending()),
        ("send-files.png", PhoneSending(files: files, devices: [phone, tablet])),
        ("send-connected.png", PhoneSending(files: files, connected: .init(name: "Pixel 8", serial: "x", isMirrored: true, isDark: true))),
        ("send-connected-empty.png", PhoneSending(devices: [tablet], connected: .init(name: "Pixel 8", serial: "x"))),
        ("send-scanning.png", PhoneSending(files: files, connected: .init(name: "Pixel 8", serial: "x", isMirrored: true), scanning: true)),
        ("send-copying.png", PhoneSending(step: .copying("Pixel 8", "Copying to your phone: Beach.jpg (1 of 3)"), files: files)),
        ("send-waiting.png", PhoneSending(step: .waiting("Pixel 8", code: "4821"), files: files)),
        ("send-sending.png", PhoneSending(step: .sending("Pixel 8", done: 4_600_000, total: 7_200_000), files: files)),
        ("send-done.png", PhoneSending(step: .done("Pixel 8", .sent), files: files)),
        ("send-failed.png", PhoneSending(step: .done("Pixel 8", .unanswered), files: files)),
    ]
    for (name, sending) in states {
        let host = NSHostingView(rootView: SendView().environmentObject(sending))
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Send to Phone"
        window.isReleasedWhenClosed = false
        window.appearance = pictureAppearance
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        try savePicture(of: window, to: URL(fileURLWithPath: folder).appendingPathComponent(name))
        window.close()
    }
}

/// PHONEMIRROR_SNAPSHOT_LOOK=light or =dark picks the look of the pictures; without it they
/// follow the Mac's current setting. (The website uses the light ones.)
@MainActor
private var pictureAppearance: NSAppearance? {
    switch ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOT_LOOK"] {
    case "light": return NSAppearance(named: .aqua)
    case "dark":  return NSAppearance(named: .darkAqua)
    default:      return nil
    }
}

/// Draws a whole window (title bar included) into a PNG file.
@MainActor
func savePicture(of window: NSWindow, to file: URL) throws {
    let frame = try #require(window.contentView?.superview)
    // Offscreen windows can defer creating the backing layer, especially in parallel runs.
    if frame.layer == nil {
        frame.wantsLayer = true
        frame.layoutSubtreeIfNeeded()
        frame.displayIfNeeded()
    }
    let layer = try #require(frame.layer)
    let size = frame.bounds.size
    let context = try #require(CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2),
                                         bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.scaleBy(x: 2, y: 2)
    // On a busy Mac SwiftUI may not have drawn yet: then the picture has one colour only, and it gets another moment.
    var tries = 0
    repeat {
        if tries > 0 { RunLoop.current.run(until: Date().addingTimeInterval(0.15)) }
        frame.layoutSubtreeIfNeeded()
        (window.appearance ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance {
            context.setFillColor(window.backgroundColor.cgColor)
        }
        context.fill(CGRect(origin: .zero, size: size))
        layer.render(in: context)
        tries += 1
    } while tries < 30 && isBlank(context)
    #expect(tries < 30, "nothing was drawn")
    let image = try #require(context.makeImage())
    let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    try png.write(to: file)
    // PHONEMIRROR_SPOKEN=1 writes next to every picture what VoiceOver finds in that window.
    if ProcessInfo.processInfo.environment["PHONEMIRROR_SPOKEN"] != nil {
        let lines = try Spoken.now(in: window).map(\.line).joined(separator: "\n")
        try lines.write(to: file.deletingPathExtension().appendingPathExtension("txt"), atomically: true, encoding: .utf8)
    }
}

/// Whether the middle part of a picture, without the title bar, has one colour only.
private func isBlank(_ context: CGContext) -> Bool {
    guard let data = context.data else { return false }
    let pixels = data.assumingMemoryBound(to: UInt32.self), wide = context.bytesPerRow / 4
    let top = min(80, context.height / 4), first = pixels[top * wide + context.width / 2]
    for y in stride(from: top, to: context.height, by: 3) {
        for x in stride(from: 20, to: context.width - 20, by: 3) where pixels[y * wide + x] != first { return false }
    }
    return true
}

@MainActor
@Test func pictureOfMenuAndSettings() async throws {
    guard let folder = ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"] else { return }
    _ = NSApplication.shared
    let suite = "panel-snapshot-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(defaults: defaults, shareOptions: { nil })
    func capture<V: View>(_ view: V, _ name: String, settings: Bool = false) async throws {
        let host = NSHostingView(rootView: view.environmentObject(state))
        let window = NSWindow(contentRect: .zero, styleMask: settings ? [.titled, .closable] : [.borderless],
                              backing: .buffered, defer: false)
        window.title = "Phone Mirror Settings"
        window.isReleasedWhenClosed = false
        window.appearance = pictureAppearance
        window.contentView = host
        window.setContentSize(settings ? NSSize(width: 500, height: 494) : host.fittingSize)
        if !settings {
            #expect(host.fittingSize.width <= 360)
            // It has to fit on the screen, with the menu bar above it.
            #expect(host.fittingSize.height < MenuContent.screenHeight() - 10, "\(name)")
        }
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        try savePicture(of: window, to: URL(fileURLWithPath: folder).appendingPathComponent(name))
        window.close()
    }
    // The smallest a Mac's screen can be set to is 1024 x 640; the menu bar takes a part of it.
    let screen = MenuContent.screenHeight
    defer { MenuContent.screenHeight = screen }
    MenuContent.screenHeight = { 615 }
    let panel = MenuContent()
    try await capture(panel, "menu-idle.png")
    state.savedIP = "192.168.1.2" // somebody who has used a phone over Wi-Fi before
    try await capture(panel, "menu-known.png")
    state.savedIP = nil
    state.devices = [Device(serial: "test", state: "unauthorized", model: nil, connection: .usb)]
    try await capture(panel, "menu-allow.png")
    state.devices = [Device(serial: "test", state: "device", model: "Samsung Galaxy S24 Ultra with a long custom name", connection: .usb)]
    state.battery = PhoneBattery(percent: 100, charging: true)
    try await capture(panel, "menu-usb.png")
    state.devices = [Device(serial: "192.168.1.2:5555", state: "device", model: "Pixel 8", connection: .wifi)]
    state.battery = PhoneBattery(percent: 78, charging: false)
    state.quality = ConnectionQuality(link: .router, ping: .init(times: [7, 8, 9], sent: 3))
    state.favorites = ["Chat", "Maps", "Music", "Notes"].map { PhoneApp(name: $0, package: "com.example.\($0.lowercased())", builtIn: false) }
    try await capture(panel, "menu.png")
    try await capture(MenuContent(page: .tools), "menu-tools.png")
    try await capture(MenuContent(page: .quality), "menu-quality.png")
    let good = (state.battery, state.quality)
    state.quality = ConnectionQuality(link: .router, ping: .init(times: [80, 150, 60], sent: 5))
    try await capture(panel, "menu-weak.png")
    (state.battery, state.quality) = good
    let one = state.devices
    state.devices = [Device(serial: "abc", state: "device", model: "Galaxy A54", connection: .usb)] + one
    state.chosenSerial = one[0].serial
    try await capture(panel, "menu-two.png")
    state.devices = one
    state.audio = true
    state.alwaysOnTop = true
    state.preset = .smooth
    state.setVisibility(.session)
    state.quickShareStatus = .on(name: "Studio Mac")
    try await capture(panel, "menu-active.png")
    state.setVisibility(.off)
    state.recordingWanted = true
    state.recordingFile = URL(fileURLWithPath: "/Movies/Phone Recording.mp4")
    state.isMirroring = true
    state.mirroringLabel = state.preset.title
    state.capture.recording.began()
    try await capture(panel, "menu-record.png")
    state.capture.recording.pause()
    try await capture(panel, "menu-paused.png")
    try await capture(MirrorToolbarView(), "toolbar-recording.png")
    state.capture.recording.resume()
    state.lastCapture = URL(fileURLWithPath: "/Desktop/Phone Screenshot.png")
    state.setVisibility(.session)
    state.quickShareStatus = .on(name: "Studio Mac")
    state.battery = PhoneBattery(percent: 10, charging: false, temperature: 44)
    state.availableUpdate = try releaseFeed()
    try await capture(panel, "menu-busy.png")
    // With the support button, which comes once the app has worked for somebody. Still not too tall.
    defaults.set(true, forKey: ThankYouNote.shownKey)
    try await capture(panel, "menu-busy-support.png")
    // The fullest panel there can be: two rows of pinned apps and the workspaces on top of all that.
    let few = state.favorites
    state.favorites = (few.map(\.name) + ["Photos", "Clock", "Weather", "Calendar", "Files", "Reader"])
        .map { PhoneApp(name: $0, package: "com.example.\($0.lowercased())", builtIn: false) }
    state.mac.workspaces.create("Work", items: few.prefix(3).map { .init(app: $0) })
    state.mac.workspaces.create("Weekend", items: few.suffix(2).map { .init(app: $0) })
    try await capture(panel, "menu-fullest-small.png")
    MenuContent.screenHeight = { 800 }
    try await capture(panel, "menu-fullest.png")
    state.recordingWanted = false
    state.recordingFile = nil
    state.isMirroring = false
    try await capture(panel, "menu-full.png")
    MenuContent.screenHeight = { 615 }
    try await capture(panel, "menu-full-small.png")
    state.favorites = few
    state.recordingWanted = true
    state.recordingFile = URL(fileURLWithPath: "/Movies/Phone Recording.mp4")
    state.isMirroring = true
    state.phoneApps = ("192.168.1.2:5555", ["Calendar", "Camera", "Chat", "Clock", "Maps", "Music", "Notes", "Photos", "Weather"]
        .map { PhoneApp(name: $0, package: "com.example.\($0.lowercased())", builtIn: false) })
    try await capture(AppsPage {}.frame(width: 310).buttonStyle(ControlPress()).padding(16).mirrorBackground(), "apps.png")
    state.setVisibility(.off)
    state.recordingWanted = false
    state.recordingFile = nil
    state.isMirroring = false
    state.lastCapture = nil
    state.availableUpdate = nil
    state.battery = PhoneBattery(percent: 78, charging: false)
    try await capture(panel, "menu-support.png")
    state.support.hasSupported()
    try await capture(panel, "menu-supporter.png")
    try await capture(MirrorToolbarView(), "toolbar.png")
    try await capture(PreferencesView(), "settings.png", settings: true)
    try await capture(PreferencesView(page: .tools), "settings-tools.png", settings: true)
    try await capture(PreferencesView(page: .shortcuts), "settings-shortcuts.png", settings: true)
    try await capture(PreferencesView(page: .general), "settings-general.png", settings: true)
    try await capture(PreferencesView(page: .help), "settings-help.png", settings: true)
}
