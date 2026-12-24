import AppKit
import SwiftUI
import Testing

@testable @preconcurrency import PhoneMirror

/// The shared clipboard, between a clipboard of the test's own and a pretend phone. The Mac's real clipboard
/// is never read or changed.

@MainActor
private final class Setup {
    let phone: FakePhone
    let mac = ownPasteboard()
    let defaults: UserDefaults
    private let suite = "phonemirror-tests-\(UUID().uuidString)"
    let clipboard: SmartClipboard
    var said: [ActionNotice] = [], handed: [HandOver] = [], links: [PhoneLink] = [], worked = 0
    /// While this is on, no line to the phone can be opened.
    var unreachable = false

    init(keepOpen: Duration = .seconds(30)) throws {
        phone = try FakePhone()
        defaults = UserDefaults(suiteName: suite)!
        clipboard = SmartClipboard(defaults: defaults, pasteboard: mac, keepOpen: keepOpen)
        clipboard.access = .init { .yes }
        clipboard.makeLink = { [unowned self] options, serial in
            guard !unreachable else { return nil }
            let link = PhoneLink(adb: phone.adb, serial: serial, options: options, server: .init(file: URL(fileURLWithPath: "/dev/null"), version: "5.0.1"))
            links.append(link)
            return link
        }
        clipboard.tell = { [unowned self] in said.append($0) }
        clipboard.handOver = { [unowned self] in handed.append($0) }
        clipboard.worked = { [unowned self] in worked += 1 }
    }

    func pixel(mirrored: Bool = false) -> SmartClipboard.Phone { .init(serial: phone.serial, name: "Pixel 8", isMirrored: mirrored) }

    func copy(_ text: String, _ marks: String...) {
        mac.clearContents()
        mac.setString(text, forType: .string)
        for mark in marks { mac.setData(Data(), forType: .init(mark)) }
    }

    var macText: String? { mac.string(forType: .string) }
    var phoneText: String? { (try? Data(contentsOf: phone.root.appendingPathComponent("clipboard.txt"))).map { String(decoding: $0, as: UTF8.self) } }
    /// Every text that was put on the phone's clipboard, and whether it was pasted as well.
    var setOnPhone: [(text: String, pasted: Bool)] {
        let all = [UInt8]((try? Data(contentsOf: phone.root.appendingPathComponent("link-control.bin"))) ?? Data())
        var at = 0, found: [(String, Bool)] = []
        while at < all.count {
            if all[at] == 8 { at += 2; continue } // asks for the phone's clipboard
            guard all[at] == 9, at + 14 <= all.count else { break }
            let length = all[(at + 10)..<(at + 14)].reduce(0) { $0 << 8 | Int($1) }
            found.append((String(decoding: all[(at + 14)..<(at + 14 + length)], as: UTF8.self), all[at + 9] == 1))
            at += 14 + length
        }
        return found
    }

    /// The end of what was said; "Copying…" may or may not come before it.
    func answer() async throws -> ActionNotice {
        try await soon { !clipboard.isWorking && said.last?.isWorking == false }
        return try #require(said.last)
    }

    func end() {
        clipboard.quit()
        mac.releaseGlobally()
        defaults.removePersistentDomain(forName: suite)
        phone.remove()
    }
}

private let texts = ["Hello", "Grüße, 你好, नमस्ते, שלום", "👩‍👩‍👧‍👦🏳️‍🌈🇮🇳 e\u{301}", "https://example.com/a?b=c&d=%20#top", "One\nTwo\r\n\tThree\n\n", "'; rm -rf / #\"$(x)`y`\\", " "]

@MainActor
@Test(.timeLimit(.minutes(2))) func textsComeFromThePhoneAndGoToItUnchanged() async throws {
    let setup = try Setup()
    defer { setup.end() }
    for text in texts {
        try setup.phone.set("clipboard.txt", data: Data(text.utf8))
        setup.clipboard.copyFromPhone(setup.pixel())
        let notice = try await setup.answer()
        #expect(setup.macText == text)
        #expect(notice.title == "Copied from Pixel 8" && !notice.isProblem)
        #expect(!notice.detail.contains(text) || text == " ") // never the text itself
        setup.said = []
    }
    for text in texts {
        setup.copy(text)
        setup.clipboard.pasteToPhone(setup.pixel())
        #expect(try await setup.answer().title == "On Pixel 8’s clipboard")
        #expect(setup.phoneText == text)
        setup.said = []
    }
    #expect(setup.links.count == 1) // one line served them all
    #expect(setup.worked == texts.count * 2)
    #expect(setup.setOnPhone.allSatisfy { !$0.pasted })

    // While the phone is mirrored the text is pasted too, unless that is switched off.
    setup.copy("here")
    setup.clipboard.pasteToPhone(setup.pixel(mirrored: true))
    #expect(try await setup.answer().title == "Sent to Pixel 8")
    #expect(setup.setOnPhone.last.map { $0.text == "here" && $0.pasted } == true)
    setup.said = []
    setup.clipboard.pastesAtCursor = false
    setup.clipboard.pasteToPhone(setup.pixel(mirrored: true))
    #expect(try await setup.answer().title == "On Pixel 8’s clipboard")
    #expect(setup.setOnPhone.last?.pasted == false)
    #expect(!SmartClipboard(defaults: setup.defaults, pasteboard: setup.mac).pastesAtCursor) // remembered
}

@MainActor
@Test(.timeLimit(.minutes(1))) func theLongestTextStillGoesAndALongerOneBecomesAFile() async throws {
    let setup = try Setup()
    defer { setup.end() }
    let longest = String(repeating: "ä", count: PhoneCommand.longestText / 2)
    #expect(longest.utf8.count == PhoneCommand.longestText)
    setup.copy(longest)
    setup.clipboard.pasteToPhone(setup.pixel())
    #expect(try await !setup.answer().isProblem)
    #expect(setup.phoneText == longest)
    setup.clipboard.send(longest + "x", to: setup.pixel())
    guard case .document(let data, "Text from Mac.txt", let why)? = setup.handed.first else { Issue.record("not handed over"); return }
    #expect(data == Data((longest + "x").utf8) && why.contains("too long"))
    #expect(await !setup.clipboard.putOnPhone(longest + "x", serial: setup.phone.serial))
    #expect(setup.phoneText == longest)
}

@MainActor
@Test func filesAndPicturesGoToSendToPhone() throws {
    let setup = try Setup()
    defer { setup.end() }
    let file = try setup.phone.macFolder("mac").appendingPathComponent("a.txt")
    try "a".write(to: file, atomically: true, encoding: .utf8)
    setup.mac.clearContents()
    setup.mac.writeObjects([file as NSURL])
    setup.clipboard.pasteToPhone(setup.pixel())
    #expect(setup.handed.count == 1)
    if case .files(let urls)? = setup.handed.first { #expect(urls.map(\.lastPathComponent) == ["a.txt"]) } else { Issue.record("no files") }

    let picture = TestPicture.draw(60, 40)
    for (type, data, name) in [(NSPasteboard.PasteboardType.png, NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:]), "Picture from Mac.png"),
                               (.tiff, NSBitmapImageRep(cgImage: picture).tiffRepresentation, "Picture from Mac.png"),
                               (.init("public.jpeg"), TestPicture.file(.jpeg, 60, 40), "Picture from Mac.jpg")] {
        setup.mac.clearContents()
        setup.mac.setData(try #require(data), forType: type)
        setup.clipboard.pasteToPhone(setup.pixel())
        guard case .document(let sent, let sentName, let why)? = setup.handed.last else { Issue.record("no picture"); continue }
        #expect(sentName == name && why.contains("Downloads"))
        #expect(NSBitmapImageRep(data: sent)?.pixelsWide == 60)
    }
    #expect(setup.links.isEmpty && setup.said.isEmpty)

    // Damaged pictures aren't handed on as if they were some.
    setup.mac.clearContents()
    setup.mac.setData(Data("not a picture".utf8), forType: .tiff)
    let before = setup.handed.count
    setup.clipboard.pasteToPhone(setup.pixel())
    #expect(setup.handed.count == before && setup.said.last?.isProblem == true)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func whatDoesNotWorkIsSaid() async throws {
    let setup = try Setup()
    defer { setup.end() }
    setup.clipboard.copyFromPhone(nil)
    setup.clipboard.pasteToPhone(nil)
    #expect(setup.said == [.noPhone, .noPhone])
    setup.mac.clearContents()
    setup.clipboard.pasteToPhone(setup.pixel())
    #expect(setup.said.last?.title == "Nothing to paste")
    setup.clipboard.access = .init { .never }
    setup.clipboard.pasteToPhone(setup.pixel())
    #expect(setup.said.last?.detail.contains("Paste from Other Apps") == true)
    setup.clipboard.access = .init { .yes }

    // A locked phone doesn't answer; what is on the Mac's clipboard stays.
    setup.copy("mine")
    try setup.phone.set("link-silent", "")
    setup.clipboard.copyFromPhone(setup.pixel())
    #expect(try await setup.answer().title == "No text came from Pixel 8")
    #expect(setup.macText == "mine")
    setup.said = []
    setup.clipboard.quit()

    let gone = try Setup()
    defer { gone.end() }
    gone.unreachable = true
    gone.copy("text")
    gone.clipboard.pasteToPhone(gone.pixel())
    #expect(try await gone.answer().title == "Pixel 8 can’t be reached")
    #expect(gone.worked == 0 && !gone.clipboard.hasLine)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func theLineIsClosedAfterAWhileAndNeverUsedForAnotherPhone() async throws {
    let setup = try Setup(keepOpen: .milliseconds(300))
    defer { setup.end() }
    #expect(await setup.clipboard.putOnPhone("one", serial: setup.phone.serial))
    #expect(setup.clipboard.hasLine && setup.links[0].isOpen)
    try await soon { !setup.clipboard.hasLine }
    #expect(!setup.links[0].isOpen)
    #expect(await setup.clipboard.putOnPhone("two", serial: setup.phone.serial))
    #expect(await setup.clipboard.putOnPhone("three", serial: "OTHER456"))
    #expect(setup.links.count == 3 && !setup.links[1].isOpen)
    setup.clipboard.quit()
    #expect(!setup.links[2].isOpen)
    #expect(await !setup.clipboard.putOnPhone("four", serial: setup.phone.serial))
}

@MainActor
@Test(.timeLimit(.minutes(1))) func sharingIsOffUntilSomebodySwitchesItOnAndStopsWithTheMirror() async throws {
    let setup = try Setup()
    defer { setup.end() }
    #expect(!setup.clipboard.syncIsWanted && setup.clipboard.sync == .off && setup.clipboard.statusLine == nil)
    setup.clipboard.follow(setup.pixel(mirrored: true))
    setup.copy("not for the phone")
    setup.clipboard.lookAtMac()
    try await Task.sleep(for: .milliseconds(700))
    #expect(setup.links.isEmpty && setup.phoneText == nil)

    // Switched on while mirroring: it starts, says so, and takes only what is copied from now on.
    setup.clipboard.syncIsWanted = true
    #expect(setup.clipboard.sync == .connecting("Pixel 8"))
    try await soon { setup.clipboard.isSyncing }
    #expect(setup.said.count == 1 && setup.said[0].title.contains("shared with Pixel 8"))
    try await Task.sleep(for: .milliseconds(1200))
    #expect(setup.setOnPhone.isEmpty)
    setup.copy("for the phone")
    try await soon { setup.phoneText == "for the phone" } // found by itself
    #expect(setup.setOnPhone.map(\.pasted) == [false])

    // The mirror ends, and so does the sharing. With the next one it starts again.
    setup.clipboard.follow(nil)
    #expect(setup.clipboard.sync == .waiting && !setup.links[0].isOpen)
    setup.copy("later")
    try await Task.sleep(for: .milliseconds(1000))
    #expect(setup.phoneText == "for the phone")
    setup.clipboard.follow(setup.pixel(mirrored: true))
    try await soon { setup.clipboard.isSyncing }
    #expect(setup.said.count == 1) // said once per phone
    #expect(SmartClipboard(defaults: setup.defaults, pasteboard: setup.mac).syncIsWanted) // remembered

    setup.clipboard.syncIsWanted = false
    #expect(setup.clipboard.sync == .off && !setup.links[1].isOpen)
}

/// Letters like "é" are typed on the phone through its clipboard. The Mac's clipboard doesn't become that letter.
@MainActor
@Test(.timeLimit(.minutes(1))) func whatTheAppTypesOnThePhoneStaysThere() async throws {
    let setup = try Setup()
    defer { setup.end() }
    setup.clipboard.expectEcho("é") // nothing is shared: nothing to remember
    setup.clipboard.syncIsWanted = true
    setup.clipboard.follow(setup.pixel(mirrored: true))
    try await soon { setup.clipboard.isSyncing }
    let link = setup.links[0]
    setup.copy("mine")
    // Typed faster than the phone reports it.
    for letter in ["é", "ü", "ü", "é"] { setup.clipboard.expectEcho(letter) }
    for letter in ["é", "ü", "é"] { link.onClipboard?(letter) } // the same text twice is reported once
    #expect(setup.macText == "mine")
    // Really copied on the phone, also when it is such a letter.
    link.onClipboard?("ü")
    #expect(setup.macText == "ü")
    link.onClipboard?("a text")
    #expect(setup.macText == "a text")
}

@MainActor
@Test(.timeLimit(.minutes(1))) func sharedTextsDoNotGoRoundInCircles() async throws {
    let setup = try Setup()
    defer { setup.end() }
    setup.clipboard.syncIsWanted = true
    setup.clipboard.follow(setup.pixel(mirrored: true))
    try await soon { setup.clipboard.isSyncing }
    let link = setup.links[0]
    #expect(link.options.watchClipboard && link.options.control && link.options.video == nil)

    // Copied on the phone: it comes to the Mac, and the Mac doesn't send it back.
    link.onClipboard?("from the phone")
    #expect(setup.macText == "from the phone")
    let types = Set((setup.mac.types ?? []).map(\.rawValue))
    #expect(types.contains("org.nspasteboard.AutoGeneratedType")) // clipboard histories leave it out
    setup.clipboard.lookAtMac()
    try await Task.sleep(for: .milliseconds(1100))
    #expect(setup.setOnPhone.isEmpty)

    // Copied on the Mac: the phone reports it back, and the Mac's clipboard isn't touched again.
    setup.copy("from the Mac")
    setup.clipboard.lookAtMac()
    try await soon { setup.phoneText == "from the Mac" }
    let change = setup.mac.changeCount
    link.onClipboard?("from the Mac")
    #expect(setup.mac.changeCount == change)

    // The same text again after something else in between, in both directions.
    link.onClipboard?("from the phone")
    #expect(setup.macText == "from the phone")
    setup.copy("from the Mac")
    setup.clipboard.lookAtMac()
    try await soon { setup.setOnPhone.count == 2 }
    #expect(setup.setOnPhone.map(\.text) == ["from the Mac", "from the Mac"])

    // Nothing empty and nothing huge.
    link.onClipboard?("")
    link.onClipboard?(String(repeating: "x", count: SmartClipboard.longestSynced + 1))
    #expect(setup.macText == "from the Mac")
}

/// ⌘V in the mirror: scrcpy puts the Mac's text on the phone's clipboard, and the phone reports the change.
@MainActor
@Test(.timeLimit(.minutes(1))) func whatComesBackFromThePhoneLeavesTheMacsClipboardAsItIs() async throws {
    let setup = try Setup()
    defer { setup.end() }
    setup.clipboard.syncIsWanted = true
    setup.clipboard.follow(setup.pixel(mirrored: true))
    try await soon { setup.clipboard.isSyncing }
    let link = try #require(setup.links.last)

    setup.copy("hunter2", "org.nspasteboard.ConcealedType")
    setup.clipboard.lookAtMac()
    var change = setup.mac.changeCount
    link.onClipboard?("hunter2")
    #expect(setup.mac.changeCount == change && setup.mac.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)

    let file = try setup.phone.macFolder("mac").appendingPathComponent("a.txt")
    try "a".write(to: file, atomically: true, encoding: .utf8)
    setup.mac.clearContents()
    setup.mac.writeObjects([file as NSURL])
    setup.mac.setString("a.txt", forType: .string)
    change = setup.mac.changeCount
    link.onClipboard?("a.txt")
    #expect(setup.mac.changeCount == change && setup.mac.types?.contains(.fileURL) == true)

    // A text the app sends another way is expected, and something else from the phone still arrives.
    setup.clipboard.expectEcho("from the mini mirror")
    link.onClipboard?("from the mini mirror")
    #expect(setup.mac.changeCount == change)
    link.onClipboard?("news")
    #expect(setup.macText == "news")
    #expect(setup.setOnPhone.isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func whereMacOSForbidsReadingTheWordsSaySo() async throws {
    let setup = try Setup()
    defer { setup.end() }
    setup.clipboard.access = .init { .never }
    setup.clipboard.syncIsWanted = true
    setup.clipboard.follow(setup.pixel(mirrored: true))
    try await soon { setup.clipboard.isSyncing }
    #expect(setup.said.count == 1 && !setup.said[0].title.contains("shared with") && setup.said[0].detail.contains("Paste from Other Apps"))
}

@MainActor
@Test(.timeLimit(.minutes(1))) func secretsFilesAndHugeTextsAreNeverShared() async throws {
    let setup = try Setup()
    defer { setup.end() }
    setup.clipboard.syncIsWanted = true
    setup.clipboard.follow(setup.pixel(mirrored: true))
    try await soon { setup.clipboard.isSyncing }
    for mark in SmartClipboard.secretTypes {
        setup.copy("password", mark)
        setup.clipboard.lookAtMac()
    }
    setup.copy(String(repeating: "x", count: SmartClipboard.longestSynced + 1))
    setup.clipboard.lookAtMac()
    setup.mac.clearContents()
    setup.mac.writeObjects([URL(fileURLWithPath: "/etc/hosts") as NSURL])
    setup.clipboard.lookAtMac()

    // macOS would ask every time: then it isn't read at all, and the settings say what to do.
    setup.clipboard.access = .init { .asks }
    setup.copy("read without asking")
    setup.clipboard.lookAtMac()
    #expect(!setup.clipboard.macMayBeRead && setup.clipboard.statusLine?.contains("Paste from Other Apps") == true)
    #expect(setup.clipboard.panelLine?.contains("from Pixel 8 only") == true && setup.clipboard.panelLine?.contains("Paste from Other Apps") == true)
    setup.links[0].onClipboard?("still comes here")
    #expect(setup.macText == "still comes here")

    setup.clipboard.access = .init { .yes }
    setup.copy("the only one")
    setup.clipboard.lookAtMac()
    #expect(setup.clipboard.macMayBeRead)
    try await soon { !setup.setOnPhone.isEmpty }
    try await Task.sleep(for: .milliseconds(300))
    #expect(setup.setOnPhone.map(\.text) == ["the only one"])
}

@MainActor
@Test(.timeLimit(.minutes(1))) func aBrokenLineIsOpenedAgain() async throws {
    let setup = try Setup()
    defer { setup.end() }
    setup.clipboard.syncIsWanted = true
    setup.clipboard.follow(setup.pixel(mirrored: true))
    try await soon { setup.clipboard.isSyncing }
    let first = try #require(setup.links.last) // not always the first try: on a busy Mac one may take too long
    first.onEnd?(.lost("The phone is gone."))
    #expect(!setup.clipboard.isSyncing)
    try await soon { setup.clipboard.isSyncing }
    let second = try #require(setup.links.last)
    #expect(second !== first && setup.links.filter(\.isOpen).count == 1 && second.isOpen)
    // A late word from the old line changes nothing.
    first.onClipboard?("late")
    first.onEnd?(.lost("late"))
    #expect(setup.clipboard.isSyncing)
    setup.clipboard.quit()
    #expect(!second.isOpen)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func peopleWhoReliedOnTheOldSharingAreToldOnceAndNewOnesNever() async throws {
    for isNew in [true, false] {
        let suite = "phonemirror-tests-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        if !isNew { defaults.set(2, forKey: "settingsVersion") }
        let state = AppState(defaults: defaults, shareOptions: { nil }), share = state.share
        #expect(defaults.bool(forKey: ShareTools.toldKey) == isNew)
        var told: [ActionNotice] = [], button = {}
        share.tellAfter = .milliseconds(50)
        share.tell = { told.append($0); button = $1 }
        let phones = [Device(serial: "abc", state: "device", model: "Pixel_8", connection: .usb),
                      Device(serial: "def", state: "device", model: "Galaxy_A54", connection: .usb)]
        state.devices = phones
        state.isMirroring = true // its number comes a moment later: nothing starts for a phone that isn't mirrored
        try await Task.sleep(for: .milliseconds(200))
        #expect(told.isEmpty)
        state.mirroredSerial = "def"
        if isNew { try await Task.sleep(for: .milliseconds(300)) } else { try await soon { !told.isEmpty } }
        #expect(told == (isNew ? [] : [.clipboardChange]) && defaults.bool(forKey: ShareTools.toldKey))
        state.isMirroring = false
        state.mirroredSerial = nil
        state.isMirroring = true
        state.mirroredSerial = "def"
        try await Task.sleep(for: .milliseconds(200))
        #expect(told.count == (isNew ? 0 : 1)) // once

        // Its button switches sharing on, for the phone in the mirror. (Without a line to a phone it stays at "connecting".)
        if !isNew {
            button()
            #expect(share.clipboard.syncIsWanted && share.clipboard.sync == .connecting("Galaxy A54"))
            #expect(state.tool(.copyFromPhone)?.isEnabled == true)
            state.isMirroring = false
            #expect(share.clipboard.sync == .waiting)
        }
        state.isMirroring = false
    }
}

@MainActor
@Test func theAreasToolsSayWhatIsMissing() throws {
    let suite = "phonemirror-tests-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(defaults: defaults)
    var tools = state.share.tools(for: state)
    #expect(tools.map(\.id) == [.recentPhotos, .copyFromPhone, .pasteToPhone])
    #expect(tools.allSatisfy { !$0.isEnabled && !$0.isOn && $0.help.hasPrefix("Connect your phone") })
    state.devices = [Device(serial: "abc", state: "device", model: "Pixel_8", connection: .usb),
                     Device(serial: "192.168.1.5:5555", state: "device", model: "Galaxy_A54", connection: .wifi)]
    tools = state.share.tools(for: state)
    #expect(tools.allSatisfy { $0.isEnabled && !$0.isOn })
    #expect(state.clipboardPhone == .init(serial: "abc", name: "Pixel 8"))
    #expect(state.phonesToSendTo.map(\.name) == ["Pixel 8", "Galaxy A54"] && state.phonesToSendTo.map(\.isWireless) == [false, true])
    #expect(!state.share.isBusy && state.share.clipboard.sync == .off)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func pictureOfTheClipboardNoticesAndSettings() async throws {
    guard let folder = ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"] else { return }
    _ = NSApplication.shared
    let long = "Samsung Galaxy S26 Ultra Enterprise Edition"
    let notices: [ActionNotice] = [
        .init(symbol: "", title: "Copying from Pixel 8…", isWorking: true),
        .init(symbol: "doc.on.clipboard", title: "Copied from Pixel 8", detail: "1,204 characters, from the selection or else the phone’s clipboard. Press ⌘V where you want it."),
        .init(symbol: "arrow.right.doc.on.clipboard", title: "Sent to Pixel 8", detail: "If it didn’t appear, tap a text field on the phone and paste."),
        .init(symbol: "arrow.right.doc.on.clipboard", title: "On \(long)’s clipboard", detail: "Touch and hold a text field on the phone, then tap Paste."),
        .init(symbol: "hand.raised", title: "macOS didn’t let Phone Mirror read the clipboard",
              detail: "Allow it in System Settings → Privacy & Security → Paste from Other Apps.", isProblem: true),
        .clipboardChange,
    ]
    let all = VStack(alignment: .leading, spacing: 18) {
        ForEach(notices, id: \.title) { ActionNoticeView(notice: $0) {} }
    }.padding(26).background(LinearGradient(colors: [.teal, .indigo], startPoint: .top, endPoint: .bottom))
    let window = pictureWindow(all, title: "Notices")
    try await Task.sleep(for: .milliseconds(400))
    try savePicture(of: window, to: URL(fileURLWithPath: folder).appendingPathComponent("clipboard-notices.png"))
    window.close()

    // The real notice window: as big as its words, and it lets clicks through unless it has a button.
    let panel = ActionNoticePanel.makePanel(notices[1]) {}
    #expect(panel.ignoresMouseEvents && !panel.canBecomeKey && panel.frame.width > 200 && panel.frame.width < 480 && panel.frame.height < 90)
    #expect(!ActionNoticePanel.makePanel(.clipboardChange) {}.ignoresMouseEvents)

    let setup = try Setup()
    defer { setup.end() }
    setup.clipboard.syncIsWanted = true
    setup.clipboard.follow(setup.pixel(mirrored: true))
    try await soon { setup.clipboard.isSyncing }
    let settings = pictureWindow(VStack(alignment: .leading, spacing: 14) {
        ClipboardSettings(clipboard: setup.clipboard)
        FinderSettings()
    }.toggleStyle(.switch).padding(22).frame(width: 520).mirrorBackground(), title: "Settings")
    try await Task.sleep(for: .milliseconds(400))
    try savePicture(of: settings, to: URL(fileURLWithPath: folder).appendingPathComponent("clipboard-settings.png"))
    settings.close()
}
