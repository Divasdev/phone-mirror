import AppKit
import SwiftUI
import Testing
@testable import PhoneMirror

// What a person reads, hears and gets in front of them: the words of the messages, what VoiceOver finds
// in every window, and which windows may come up by themselves.

/// One thing VoiceOver can stand on.
struct Spoken {
    var role: String, name: String, value: String, help: String, isEnabled: Bool, isSelected: Bool, size: CGSize
    var press: () -> Void = {}
    var isControl: Bool {
        ["AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXSwitch", "AXRadioButton", "AXTextField", "AXTextArea", "AXSlider",
         "AXLink", "AXColorWell"].contains(role) && size.width > 0
    }
    var line: String {
        [role, name, value, help, (isEnabled ? "" : "off ") + (isSelected ? "selected" : ""), "\(Int(size.width))x\(Int(size.height))"].joined(separator: " | ")
    }

    /// Everything VoiceOver finds in a window, in the order in which it is read.
    @MainActor static func now(in window: NSWindow) throws -> [Spoken] {
        // What VoiceOver does when it starts: SwiftUI describes its views only from then on. For this process only.
        NSApplication.shared.accessibilitySetValue(NSNumber(value: true), forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        var found: [Spoken] = []
        for _ in 0..<20 where found.isEmpty {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            window.contentView?.layoutSubtreeIfNeeded()
            if let view = window.contentView { collect(view, into: &found, depth: 0) }
        }
        return found
    }

    @MainActor static func now<V: View>(in view: V, size: CGSize? = nil) throws -> [Spoken] {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 10, height: 10), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(size ?? host.fittingSize)
        defer { window.close() }
        return try now(in: window)
    }

    @MainActor private static func collect(_ element: Any, into found: inout [Spoken], depth: Int) {
        // SwiftUI's own elements answer the questions without declaring the protocol.
        guard depth < 60, let item = element as? NSObject else { return }
        func answer(_ question: String, of item: NSObject) -> Any? {
            let selector = NSSelectorFromString(question)
            return item.responds(to: selector) ? item.perform(selector)?.takeUnretainedValue() : nil
        }
        func words(_ question: String, of item: NSObject) -> String {
            let said = answer(question, of: item)
            return said as? String ?? (said as? NSAttributedString)?.string ?? said.map { "\($0)" } ?? ""
        }
        let role = words("accessibilityRole", of: item), any = item as AnyObject
        var names = [words("accessibilityLabel", of: item), words("accessibilityTitle", of: item), words("accessibilityPlaceholderValue", of: item)]
        // A switch or a field can be named by the text that stands next to it.
        if let title = answer("accessibilityTitleUIElement", of: item) as? NSObject { names.append(words("accessibilityValue", of: title)) }
        let name = names.first { !$0.isEmpty } ?? ""
        if (any.isAccessibilityElement?() ?? false) as Bool, depth > 0, role != "AXGroup" || !name.isEmpty {
            found.append(Spoken(role: role, name: name, value: words("accessibilityValue", of: item), help: words("accessibilityHelp", of: item),
                                isEnabled: (any.isAccessibilityEnabled?() ?? true) as Bool,
                                isSelected: (any.isAccessibilitySelected?() ?? false) as Bool,
                                size: (any.accessibilityFrame?() as NSRect?)?.size ?? .zero,
                                press: { _ = any.accessibilityPerformPress?() }))
        }
        for child in answer("accessibilityChildren", of: item) as? [Any] ?? [] { collect(child, into: &found, depth: depth + 1) }
    }
}


// MARK: - Messages

/// What scrcpy 5.0.1 really prints, taken from its own words.
@Test func scrcpysOwnWordsLeadToTheRightMessage() {
    let notFound = FriendlyError.phoneNotFound().title
    func title(_ output: String, _ code: Int32 = 1) -> String { FriendlyError.fromScrcpy(exitCode: code, output: output).title }
    // The phone went away between the click and the start.
    #expect(title("ERROR: Could not find ADB device 192.168.0.12:5555:") == notFound)
    #expect(title("ERROR: Could not find any ADB device") == notFound)
    #expect(title("ERROR: Device could not be connected (state=offline)") == notFound)
    #expect(title("adb: device 'R5CT10' not found") == notFound)
    #expect(title("ERROR: Device is unauthorized:") == FriendlyError.unauthorized().title)
    // A phone that is there and says something else was “not found”: a different problem.
    #expect(title("[server] ERROR: Main display not found, fallback to 1920x1080 240dpi\nERROR: Demuxer error") != notFound)
    #expect(title("[server] WARN: Audio encoder 'c2.x' not found\nERROR: Demuxer error") != notFound)
    // The video file couldn’t be written: trying the cable again doesn’t help.
    let full = FriendlyError.fromScrcpy(exitCode: 1, output: "ERROR: Recording failed to /Users/x/Movies/Phone Recording.mp4")
    #expect(full.title.contains("recording") && full.advice.contains("disk"))
}

/// People who downloaded the app have never heard of its tools or of Homebrew.
@Test func messagesAreForPeopleWhoDownloadedTheApp() throws {
    #expect(FriendlyError.toolsMissing.advice.contains("phonemirror.in"))
    for (file, text) in try visibleTexts() {
        for word in ["brew ", "adb is missing", "scrcpy or adb"] where text.contains(word) { Issue.record("“\(word)” in \(file): \(text)") }
    }
    let lost = FriendlyError.phoneNotFound().advice
    #expect(lost.contains("Wireless debugging") && lost.contains("same Wi-Fi") && !lost.contains("Local Network"))
    #expect(lost.contains("carries data") && lost.contains("Auto Blocker")) // the two reasons nobody thinks of
    #expect(FriendlyError.phoneNotFound(details: "failed to connect to '192.168.0.10:5555': No route to host").advice.contains("Local Network"))
}

/// Every text in quotation marks in the app's own source, without comments. `\n`, `\(…)` and the like stay as they are written.
func visibleTexts() throws -> [(file: String, text: String)] {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/PhoneMirror")
    var found: [(String, String)] = []
    for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
        for line in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n") {
            var line = line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\\"", with: "”")
            guard !line.hasPrefix("//"), !line.hasPrefix("*") else { continue }
            // A remark at the end: two slashes that don't stand inside a text.
            if let remark = line.range(of: " // "), line[..<remark.lowerBound].filter({ $0 == "\"" }).count % 2 == 0 {
                line = String(line[..<remark.lowerBound])
            }
            // Every other piece between quotation marks is text.
            let pieces = line.components(separatedBy: "\"")
            for piece in stride(from: 1, to: pieces.count, by: 2) { found.append((file.lastPathComponent, pieces[piece])) }
            if pieces.count == 1 { found.append((file.lastPathComponent, line)) } // may be a line of a longer text
        }
    }
    return found
}

// MARK: - Windows that come up by themselves

/// The update window and the thank-you note open by themselves. Never over something that is going on,
/// and never next to another window that wants an answer.
@MainActor @Test func nothingOpensByItselfWhileSomethingIsGoingOn() throws {
    let suite = "calm-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(defaults: defaults, shareOptions: { nil })
    var updates = 0, thanks = 0, asking = false
    state.showUpdate = { _, _ in updates += 1 }
    state.showThankYou = { thanks += 1 }
    state.isAsking = { asking }
    state.availableUpdate = NewVersion(version: "9.0", build: 900, important: false, headline: "New", news: ["One"])
    func bothTry(_ what: String) {
        state.presentUpdateIfDue()
        state.thankIfDue(.launch, isFirstLaunch: false)
        #expect(updates == 0 && thanks == 0, "over \(what)")
        (updates, thanks) = (0, 0)
        defaults.removeObject(forKey: ThankYouNote.shownKey)
    }

    asking = true // e.g. the first setup, or the pairing window with its code
    bothTry("the setup or pairing window")
    asking = false
    state.phoneWindows = [PhoneWindow(content: .app(PhoneApp(name: "Chat", package: "com.example.chat", builtIn: false)), serial: "A")]
    bothTry("an app’s own window")
    state.phoneWindows = []
    state.recordingWanted = true
    bothTry("a recording")
    state.recordingWanted = false
    state.reconnecting = .init(attempt: 1, of: 8)
    bothTry("a reconnect")
    state.reconnecting = nil

    // A mirror that doesn’t work is no reason to keep back the version that may cure it.
    state.lastError = FriendlyError(title: "Something", advice: "went wrong.")
    state.presentUpdateIfDue()
    #expect(updates == 1)
    state.thankIfDue(.launch, isFirstLaunch: true)
    #expect(thanks == 0) // never at the very first launch
    state.thankIfDue(.launch, isFirstLaunch: false)
    state.thankIfDue(.itJustWorked, isFirstLaunch: false)
    #expect(thanks == 1) // once
}

/// An error message is a window of macOS's own, not one of the app's. “Phone Mirror 2.1 is ready” after an update is
/// one too, and the thank-you note is due two seconds later.
@MainActor @Test func nothingOpensByItselfBesideAMessage() throws {
    let suite = "message-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(defaults: defaults, shareOptions: { nil })
    var opened = 0
    state.showUpdate = { _, _ in opened += 1 }
    state.showThankYou = { opened += 1 }
    state.availableUpdate = NewVersion(version: "9.0", build: 900, important: false, headline: "New", news: ["One"])

    let message = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: .borderless, backing: .buffered, defer: false)
    message.isReleasedWhenClosed = false
    message.alphaValue = 0
    let session = NSApplication.shared.beginModalSession(for: message) // what an open NSAlert is, without anything to see
    state.presentUpdateIfDue()
    state.thankIfDue(.launch, isFirstLaunch: false)
    NSApplication.shared.endModalSession(session)
    message.close()
    #expect(opened == 0)
    #expect(!defaults.bool(forKey: ThankYouNote.shownKey)) // it comes another time
}

/// The panel lies above every window: a click that opens one has to put it away.
@MainActor @Test func thePanelDoesNotCoverTheWindowItOpened() throws {
    let suite = "panel-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(defaults: defaults, shareOptions: { nil })
    var opened = 0, left = 0
    state.showUpdate = { _, _ in opened += 1 }
    state.availableUpdate = NewVersion(version: "9.0", build: 900, important: false, headline: "New", news: ["One"])
    let notices = PanelNotices(frameRate: state.frameRate, connected: false).environmentObject(state).environment(\.leavePanel) { left += 1 }
    try #require(try Spoken.now(in: notices).first { $0.name.hasPrefix("Update to Phone Mirror 9.0") }).press()
    #expect(opened == 1 && left == 1)
}

/// One look for every text: “curly” quotation marks and apostrophes, no price, no promise the app can't keep.
@Test func textsInTheAppAreWrittenAlike() throws {
    let straight = try Regex("[a-z]'(t|s|re|ll|ve|d|m)\\b")
    for (file, text) in try visibleTexts() {
        if text.firstMatch(of: straight) != nil { Issue.record("straight apostrophe in \(file): \(text)") }
        for word in ["zero lag", "for free", "free app", "Divas’s", "Sharma’s app"] where text.localizedCaseInsensitiveContains(word) {
            Issue.record("“\(word)” in \(file): \(text)")
        }
    }
}

// MARK: - The panel

/// adb writes “Pixel_8”. People see “Pixel 8”, wherever the name stands.
@MainActor @Test func aPhonesNameIsWrittenWithSpaces() throws {
    let suite = "names-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(defaults: defaults, shareOptions: { nil })
    state.devices = [Device(serial: "A", state: "device", model: "Pixel_8", connection: .usb),
                     Device(serial: "B", state: "device", model: "SM_S921B", connection: .usb)]
    let heard = try Spoken.now(in: MenuContent().environmentObject(state))
    #expect(heard.contains { $0.name.contains("Pixel 8") } && heard.contains { $0.name.contains("SM S921B") })
    for one in heard where (one.name + one.value + one.help).contains("_") { Issue.record("\(one.line)") }
}

/// Two tests that click at the same moment confuse each other: SwiftUI follows one pointer.
@MainActor enum Pointer {
    private static var isTaken = false
    static func take() async throws {
        while isTaken { try await Task.sleep(for: .milliseconds(20)) }
        isTaken = true
    }
    static func giveBack() { isTaken = false }
}

/// A button is as big as its frame, not as its few black pixels: clicks beside the letters count.
@MainActor @Test func theWholeButtonCanBeClicked() async throws {
    _ = NSApplication.shared
    var clicks = 0
    let view = Button { clicks += 1 } label: { Image(systemName: "questionmark.circle").font(.system(size: 15)).frame(width: 28, height: 28) }
        .buttonStyle(ControlPress())
    let host = NSHostingView(rootView: view)
    let window = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 28, height: 28), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    try await Pointer.take()
    defer { Pointer.giveBack() }
    try await Task.sleep(for: .milliseconds(150))
    for spot in [NSPoint(x: 14, y: 14), NSPoint(x: 2, y: 14), NSPoint(x: 26, y: 26)] {
        let before = clicks
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(clicks == before + 1, "at \(spot)")
    }
}

/// Pause and Stop say what they do; the banner's own remark used to stand on top of them.
@MainActor @Test func pauseAndStopKeepTheirOwnTooltips() throws {
    let suite = "banner-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let heard = try Spoken.now(in: RecordingBanner().environmentObject(AppState(defaults: defaults, shareOptions: { nil })))
    #expect(heard.first { $0.name == "Pause Recording" }?.help.contains("Pause the recording") == true)
    #expect(heard.first { $0.name == "Stop Recording" }?.help.contains("Stop and save") == true)
}

// MARK: - Phone Files

/// All four columns fit into the window, at its usual size and at its smallest (800): “Kind” used to lie beyond the edge.
@MainActor @Test func everyColumnOfPhoneFilesIsInSight() async throws {
    _ = NSApplication.shared
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.add("Download/Film.mp4")
    let browser = FileBrowser(), adb = phone.adb, device = phone.device
    browser.findPhone = { (adb, [device], device) }
    let host = NSHostingView(rootView: FilesView().environmentObject(browser))
    let window = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 820, height: 490), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    browser.reload()
    func table(in view: NSView) -> NSTableView? { (view as? NSTableView) ?? view.subviews.lazy.compactMap { table(in: $0) }.first }
    for _ in 0..<100 where browser.files.isEmpty || table(in: host) == nil { try await Task.sleep(for: .milliseconds(50)) }
    for width in [820.0, 800, 1200, 820] {
        window.setContentSize(NSSize(width: width, height: 490))
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let list = try #require(table(in: host)), room = try #require(list.enclosingScrollView).contentSize.width
        #expect(list.frame.width <= room, "at \(width)")
    }
}

/// The thank-you note and the update window open by themselves and get the keyboard. Whoever is typing in another
/// app at that moment and presses Return must not close the one unread or start the other.
@MainActor @Test func aReturnMeantForAnotherAppClicksNothing() async throws {
    _ = NSApplication.shared
    var closed = 0
    let host = NSHostingView(rootView: ThankYouView(close: { closed += 1 }))
    let window = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 460, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(150))
    func press(_ characters: String, _ code: UInt16) throws {
        _ = window.performKeyEquivalent(with: try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
    }
    try press("\r", 36)
    #expect(closed == 0)
    try press("\u{1b}", 53)
    #expect(closed == 1) // Escape does
}

// MARK: - Pictures of states that are rarely seen

/// PHONEMIRROR_SNAPSHOTS=/some/folder swift test --filter pictureOfRareStates
@MainActor @Test(.timeLimit(.minutes(3))) func pictureOfRareStates() async throws {
    guard let folder = MacPictures.folder else { return }
    let state = try MacPictures.state()
    // Two phones with very long names, one of them on weak Wi-Fi with a nearly empty battery.
    state.devices = [Device(serial: "PICTURE", state: "device", model: "Samsung_Galaxy_S26_Ultra_Enterprise_Edition_512GB", connection: .usb),
                     Device(serial: "192.168.1.9:5555", state: "device", model: "Redmi_Note_15_Pro_Max_5G_Special_Edition", connection: .wifi)]
    state.battery = PhoneBattery(percent: 6, charging: false)
    try await MacPictures.save(MenuContent(), state, as: "rare-panel-long-names.png")
    state.devices = []
    state.reconnecting = .init(attempt: 3, of: 8)
    state.busyMessage = "Connection lost. Reconnecting (3 of 8)…"
    try await MacPictures.save(MenuContent(), state, as: "rare-panel-reconnecting.png")

    // 500 files with long names, on a phone with a long name, in the smallest window.
    let phone = try FakePhone()
    defer { phone.remove() }
    for number in 1...500 { try phone.add("Download/Holiday in the mountains, the long version with everybody in it (\(number)).mp4") }
    let device = Device(serial: phone.serial, state: "device", model: "Samsung_Galaxy_S26_Ultra_Enterprise_Edition_512GB", connection: .wifi)
    let browser = FileBrowser(), adb = phone.adb
    browser.findPhone = { (adb, [device], device) }
    browser.reload()
    for _ in 0..<200 where browser.files.count < 500 { try await Task.sleep(for: .milliseconds(50)) }
    #expect(browser.files.count == 500)
    try await MacPictures.save(FilesView().environmentObject(browser), state, as: "rare-files-500.png", size: NSSize(width: 800, height: 420))
    // Nobody has tapped Allow yet.
    browser.findPhone = { (adb, [Device(serial: "A", state: "unauthorized", model: nil, connection: .usb)], nil) }
    browser.reload()
    try await Task.sleep(for: .milliseconds(400))
    try await MacPictures.save(FilesView().environmentObject(browser), state, as: "rare-files-allow.png", size: NSSize(width: 800, height: 420))
    #expect(FileManager.default.fileExists(atPath: folder + "/rare-files-allow.png"))
}

/// A Xiaomi, POCO or Redmi phone without “USB debugging (Security settings)” shows its picture and ignores every click.
/// scrcpy says so and carries on: nothing ends, so the message can't wait for an end.
@MainActor
@Test(.timeLimit(.minutes(2)), arguments: [true, false]) func aPhoneThatIgnoresClicksIsExplainedWhileItIsMirrored(inOwnWindow: Bool) async throws {
    let phone = try AppsPhone(apps: ["com.example.a"])
    let (state, clean) = try phone.app()
    defer { clean(); state.scrcpy.stopAndWait() }
    var said: [FriendlyError] = []
    state.presentError = { said.append($0) }
    if inOwnWindow {
        state.openInWindow(PhoneApp(name: "A", package: "com.example.a", builtIn: false))
        #expect(await waitFor { state.phoneWindows.count == 1 && !state.isBusy })
    } else {
        await state.launchAgain(on: phone.device)
        #expect(state.isMirroring)
    }
    #expect(said.isEmpty)

    try phone.set("refuses-clicks")
    #expect(await waitFor { !said.isEmpty })
    try await Task.sleep(for: .milliseconds(400)) // it is said again with every click
    #expect(said.count == 1 && said[0].advice.contains("USB debugging (Security settings)") && said[0].advice.contains("restart the phone"))
    #expect(state.isMirroring == !inOwnWindow && state.phoneWindows.count == (inOwnWindow ? 1 : 0)) // the picture stays
}
