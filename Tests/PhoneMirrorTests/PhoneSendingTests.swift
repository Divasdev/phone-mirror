import AppKit
import SwiftUI
import Testing

@testable @preconcurrency import PhoneMirror

/// Send to Phone, as far as it is about the phone that is connected: which phone things go to, what happens
/// when something doesn't arrive, and what is handed over by other parts of the app. (Quick Share itself is
/// tested in SendTests.swift.)

private func some(_ names: [String], in phone: FakePhone, _ contents: String = "x") throws -> [URL] {
    let folder = try phone.macFolder("mac")
    return try names.map { name in
        let url = folder.appendingPathComponent(name)
        try (contents + name).write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

private func pixel(_ serial: String = "FAKE123", wireless: Bool = false) -> ConnectedPhone {
    .init(name: "Pixel 8", serial: serial, isWireless: wireless)
}
private let galaxy = ConnectedPhone(name: "Galaxy A54", serial: "GALAXY1")

@MainActor
@Test func thingsOnlyGoToThePhoneThatWasShown() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let sending = PhoneSending(link: .init(adb: phone.adb), files: try some(["a.txt"], in: phone))
    sending.found(current: pixel(), all: [pixel(), galaxy])
    #expect(sending.connected == pixel() && sending.phones.count == 2)

    // The app starts using the other phone: the window stays with the one it shows.
    sending.found(current: galaxy, all: [pixel(), galaxy])
    #expect(sending.connected == pixel())

    // It is unplugged: nothing takes its place by itself, and a click meant for it does nothing.
    sending.found(current: galaxy, all: [galaxy])
    #expect(sending.connected == nil && sending.lost == pixel())
    sending.sendToConnectedPhone(pixel())
    sending.sendToConnectedPhone()
    #expect(sending.step == .choosing)

    // It comes back.
    sending.found(current: galaxy, all: [pixel(), galaxy])
    #expect(sending.connected == pixel() && sending.lost == nil)

    // Another one is chosen. A click that was meant for the phone before is ignored.
    sending.choose(galaxy)
    #expect(sending.connected == galaxy)
    sending.sendToConnectedPhone(pixel())
    #expect(sending.step == .choosing && phone.calls.isEmpty)
    sending.choose(.init(name: "Not there", serial: "NOWHERE"))
    #expect(sending.connected == galaxy)

    // All are gone, and a new one is plugged in: its name appears.
    sending.found(current: nil, all: [])
    #expect(sending.connected == nil && sending.lost == nil && sending.phones.isEmpty)
    sending.found(current: pixel(), all: [pixel()])
    #expect(sending.connected == pixel())
}

@MainActor
@Test(.timeLimit(.minutes(1))) func onlyWhatIsMissingIsSentAgain() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let files = try some(["a.txt", "b.txt", "c.txt"], in: phone)
    try FileManager.default.removeItem(at: files[1])
    let sending = PhoneSending(link: .init(adb: phone.adb), files: files, connected: pixel())
    sending.sendToConnectedPhone()
    try await eventually { !sending.step.isBusy }
    guard case .done("Pixel 8", .failed(let why)) = sending.step else { Issue.record("\(sending.step)"); return }
    #expect(why.contains("2 copied") && why.contains("b.txt"))
    #expect(sending.files == [files[1]] && sending.outcome.failures.count == 1)
    #expect(phone.names(in: "Download") == ["a.txt", "c.txt"])

    try "back again".write(to: files[1], atomically: true, encoding: .utf8)
    sending.again(keepingFiles: true)
    sending.sendToConnectedPhone()
    try await eventually { !sending.step.isBusy }
    #expect(sending.step == .done("Pixel 8", .sent))
    #expect(phone.names(in: "Download") == ["a.txt", "b.txt", "c.txt"]) // nothing twice
    #expect(sending.outcome.serial == phone.serial)

    // The phone shows them, if it can.
    sending.showOnPhone()
    try await eventually { sending.note != nil }
    #expect(phone.shellLog.contains("am start -a android.intent.action.VIEW_DOWNLOADS"))
}

@MainActor
@Test(.timeLimit(.minutes(1))) func sendingTheSameFilesAgainAsksFirst() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let files = try some(["a.txt", "b.txt"], in: phone)
    let sending = PhoneSending(link: .init(adb: phone.adb), files: files, connected: pixel())
    var now = Date()
    sending.clock = { now }
    func send() async throws {
        sending.sendToConnectedPhone()
        sending.sendToConnectedPhone() // a second click while it is sending
        try await eventually { !sending.step.isBusy }
    }
    try await send()
    #expect(phone.names(in: "Download") == ["a.txt", "b.txt"])

    now += 125
    sending.again(keepingFiles: false)
    sending.add(files)
    try await send()
    let question = try #require(sending.question)
    #expect(question.others == 0 && question.detail.contains("these 2 files") && question.detail.contains("2 minutes ago"))
    #expect(sending.step == .choosing)
    sending.answer(again: false)
    #expect(sending.question == nil && phone.names(in: "Download").count == 2)
    sending.sendToConnectedPhone()
    sending.answer(again: true)
    try await eventually { !sending.step.isBusy }
    #expect(phone.names(in: "Download") == ["a (2).txt", "a.txt", "b (2).txt", "b.txt"])

    // Some are new: those can go alone.
    sending.again(keepingFiles: false)
    let more = try some(["c.txt"], in: phone)
    sending.add(files + more)
    sending.sendToConnectedPhone()
    #expect(sending.question?.others == 1)
    sending.sendOnlyNew()
    try await eventually { !sending.step.isBusy }
    #expect(phone.names(in: "Download").count == 5 && phone.names(in: "Download").contains("c.txt"))

    // Changed since then, or another phone, or long ago: no question.
    sending.again(keepingFiles: false)
    try "changed since then".write(to: files[0], atomically: true, encoding: .utf8)
    sending.add([files[0]])
    try await send()
    #expect(sending.step.wentWell)
    sending.again(keepingFiles: false)
    sending.add([files[1]])
    sending.found(current: galaxy, all: [galaxy, pixel()])
    sending.choose(galaxy)
    try await send()
    #expect(sending.step.wentWell)
    sending.choose(galaxy)
    sending.again(keepingFiles: false)
    now += PhoneSending.soon + 1
    sending.add([files[1]])
    try await send()
    #expect(sending.step.wentWell && sending.question == nil)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func whatArrivesDuringATransferIsNext() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    phone.setSlow(true)
    let files = try some(["a.txt", "b.txt", "c.txt"], in: phone)
    let sending = PhoneSending(link: .init(adb: phone.adb), files: [files[0]], connected: pixel())
    sending.sendToConnectedPhone()
    sending.take(.files([files[1]]))
    sending.take(.files([files[1], files[2]]))
    sending.add(files) // the list of what is being sent never changes
    #expect(sending.files == [files[0]] && sending.waiting.files == [files[1], files[2]] && sending.hasWaiting)
    try await eventually { phone.calls.contains { $0.hasPrefix("push") } }
    sending.stop()
    try await eventually { !sending.step.isBusy }
    #expect(sending.step == .choosing && sending.files == files && !sending.hasWaiting)

    phone.setSlow(false)
    sending.sendToConnectedPhone()
    sending.take(.text("a text"))
    try await eventually { !sending.step.isBusy }
    #expect(sending.step == .done("Pixel 8", .sent) && sending.waiting.text == "a text")
    sending.again(keepingFiles: false)
    #expect(sending.kind == .text && sending.text == "a text" && sending.files.isEmpty)

    // After a good transfer, new files start a new list.
    sending.kind = .files
    sending.add([files[0]])
    sending.sendToConnectedPhone()
    sending.answer(again: true)
    try await eventually { !sending.step.isBusy }
    sending.take(.files([files[1]]))
    #expect(sending.files == [files[1]] && sending.step == .choosing)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func aBigCopyShowsHowFarItIs() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    phone.setSlow(true)
    let film = try phone.macFolder("mac").appendingPathComponent("film.mp4")
    try Data(count: 12 << 20).write(to: film)
    let sending = PhoneSending(link: .init(adb: phone.adb), files: [film], connected: pixel())
    sending.sendToConnectedPhone()
    #expect(sending.copied == nil)
    try await eventually { phone.calls.contains { $0.hasPrefix("push") } }
    try phone.add("Download/film.mp4", data: Data(count: 5 << 20)) // what has arrived
    try await eventually { sending.copied == Int64(5 << 20) }
    try phone.add("Download/film.mp4", data: Data(count: 9 << 20))
    try await eventually { sending.copied == Int64(9 << 20) }
    sending.stop()
    try await eventually { !sending.step.isBusy }
    #expect(sending.copied == nil && sending.timeLeft == nil)

    #expect(PhoneSending.timeLeft(done: 100, left: 900, after: 2) == nil) // too early to say
    #expect(PhoneSending.timeLeft(done: 100, left: 20, after: 10) == nil) // nearly there
    #expect(PhoneSending.timeLeft(done: 100, left: 300, after: 10) == "less than a minute left")
    #expect(PhoneSending.timeLeft(done: 100, left: 1200, after: 10) == "about 2 minutes left")
    #expect(PhoneSending.timeLeft(done: 1, left: 1 << 40, after: 10) == nil)
    #expect(phone.adb.sizeBlocking(of: "/sdcard/Download/it's.txt", serial: phone.serial) == nil)
    #expect(phone.adb.sizeBlocking(of: "/data/secret", serial: phone.serial) == nil)
    #expect(phone.adb.sizeBlocking(of: "/sdcard/Download/not there", serial: phone.serial) == nil)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func aTextGoesOnTheClipboardOfThePhoneThatIsShown() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    final class Log { var texts: [String] = [], serials: [String] = [], works = true }
    let log = Log()
    let sending = PhoneSending(link: .init(adb: phone.adb, putText: { text, serial in
        log.texts.append(text)
        log.serials.append(serial)
        return log.works
    }), connected: pixel())
    sending.take(.text("Buy milk 🥛\nand bread"))
    #expect(sending.kind == .text && sending.direct == .copyText && log.texts.isEmpty) // shown first
    sending.sendToConnectedPhone()
    try await eventually { !sending.step.isBusy }
    #expect(sending.step == .done("Pixel 8", .onClipboard) && sending.step.wentWell && sending.hasSent)
    #expect(log.texts == ["Buy milk 🥛\nand bread"] && log.serials == [phone.serial])

    // A link opens, or goes on the clipboard when that is what was asked for.
    sending.again(keepingFiles: false)
    sending.take(.text("https://example.com/page"))
    #expect(sending.direct == .openLink)
    sending.sendToConnectedPhone(pixel(), as: .copyText)
    try await eventually { !sending.step.isBusy }
    #expect(log.texts.last == "https://example.com/page" && phone.shellLog.isEmpty)

    log.works = false
    sending.again(keepingFiles: true)
    sending.sendToConnectedPhone(pixel(), as: .copyText)
    try await eventually { !sending.step.isBusy }
    guard case .done(_, .failed(let why)) = sending.step else { Issue.record("no failure"); return }
    #expect(why.contains("Unlock"))

    // Too long for the clipboard: it can go as a file. The file is private and goes when the window closes.
    sending.again(keepingFiles: false)
    let long = String(repeating: "word ", count: 60_000)
    sending.take(.text(long))
    #expect(sending.textIsTooLong && sending.direct == nil)
    sending.makeTextAFile()
    let file = try #require(sending.files.first)
    #expect(sending.kind == .files && file.lastPathComponent == "Text from Mac.txt" && sending.text.isEmpty)
    #expect(try String(contentsOf: file, encoding: .utf8) == long)
    #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    #expect(sending.note?.contains("file") == true)
    sending.windowClosed()
    #expect(!FileManager.default.fileExists(atPath: file.path) && sending.files.isEmpty && sending.text.isEmpty)
}

@MainActor
@Test func whatWasCopiedCanBePastedIntoTheWindow() throws {
    let phone = try FakePhone(), board = ownPasteboard()
    defer { phone.remove(); board.releaseGlobally() }
    let files = try some(["a.txt", "b.txt"], in: phone)
    let sending = PhoneSending()
    board.clearContents()
    #expect(!sending.paste(from: board))
    board.writeObjects(files.map { $0 as NSURL })
    #expect(sending.paste(from: board) && sending.files.map(\.lastPathComponent) == ["a.txt", "b.txt"])
    board.clearContents()
    board.setString("Hello", forType: .string)
    #expect(sending.paste(from: board) && sending.kind == .text && sending.text == "Hello")
    board.clearContents()
    board.setData(TestPicture.file(.jpeg, 40, 40), forType: .init("public.jpeg"))
    #expect(sending.paste(from: board) && sending.kind == .files && sending.files.last?.lastPathComponent == "Picture from Mac.jpg")
    sending.windowClosed()

    // Dropped on it: files, a link, several texts.
    #expect(DroppedThing.handOver([.url(files[0]), .text("x"), .url(files[1])]) == .files(files))
    #expect(DroppedThing.handOver([.url(URL(string: "https://example.com/a")!)]) == .text("https://example.com/a"))
    #expect(DroppedThing.handOver([.text("one"), .text("two")]) == .text("one\ntwo"))
    #expect(DroppedThing.handOver([]) == nil)
}

@Test func theWindowGrowsDownwardsAndStaysOnTheScreen() {
    let room = NSRect(x: 0, y: 40, width: 1024, height: 600)
    let now = NSRect(x: 200, y: 200, width: 566, height: 300)
    #expect(SendWindowController.frame(for: 400, now: now, room: room) == NSRect(x: 200, y: 100, width: 566, height: 400)) // top edge stays
    #expect(SendWindowController.frame(for: 480, now: now, room: room) == NSRect(x: 200, y: 46, width: 566, height: 480)) // moves up a little
    let tall = SendWindowController.frame(for: 2000, now: now, room: room)
    #expect(tall.height == 588 && tall.minY >= room.minY && tall.maxY <= room.maxY)
    #expect(SendWindowController.frame(for: 200, now: now, room: room).maxY == now.maxY)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func theWindowHearsHowTallItsContentsAre() async throws {
    _ = NSApplication.shared
    let sending = PhoneSending(connected: pixel())
    var heights: [CGFloat] = []
    let host = NSHostingView(rootView: SendWindowContent { heights.append($0) }.environmentObject(sending))
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: SendView.width, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    try await eventually { (heights.last ?? 0) > 200 }
    #expect(window.frame.width < 600 && window.contentLayoutRect.height == 300) // only the window's owner changes its size
    let folded = try #require(heights.last)
    sending.showsOthers = true
    try await eventually { heights.last! > folded + 100 }
    sending.showsOthers = false
    try await eventually { heights.last! == folded }
}

/// What AppKit tells a window while something is dragged over it, without anybody dragging.
private final class PretendDrag: NSObject, NSDraggingInfo {
    let board: NSPasteboard, window: NSWindow
    init(_ board: NSPasteboard, over window: NSWindow) { (self.board, self.window) = (board, window) }
    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { NSPoint(x: 280, y: 200) }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { board }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}

@MainActor
@Test(.timeLimit(.minutes(1))) func filesAndLinksCanBeDroppedOnTheWindow() async throws {
    _ = NSApplication.shared
    let phone = try FakePhone()
    defer { phone.remove() }
    let files = try some(["a.txt", "b.txt"], in: phone)
    let web = try #require(NSURL(string: "https://example.com/a"))
    let cases: [(things: [NSPasteboardWriting], files: [String], text: String)] = [
        (files.map { $0 as NSURL }, ["a.txt", "b.txt"], ""),
        ([web], [], "https://example.com/a"),
        (["Some words" as NSString], [], "Some words"),
    ]
    for (things, names, text) in cases {
        let sending = PhoneSending(connected: pixel()), board = ownPasteboard()
        defer { board.releaseGlobally() }
        let window = pictureWindow(SendView().modifier(SendDrop()).environmentObject(sending), title: "Send")
        defer { window.close() }
        window.layoutIfNeeded()
        board.clearContents()
        board.writeObjects(things)
        let drag = PretendDrag(board, over: window)
        // The view that takes drops is the hosting view or one inside of it.
        var views: [NSView] = window.contentView.map { [$0] } ?? [], target: NSView?
        while target == nil, !views.isEmpty {
            let view = views.removeFirst()
            if view.registeredDraggedTypes.isEmpty { views += view.subviews } else { target = view }
        }
        guard let target else { Issue.record("nothing can be dropped"); return }
        #expect(target.draggingEntered(drag) == .copy)
        try await eventually { sending.dropping }
        #expect(target.prepareForDragOperation(drag) && target.performDragOperation(drag))
        target.concludeDragOperation(drag)
        try await eventually { sending.files.map(\.lastPathComponent).sorted() == names && sending.text == text }
    }
}

@MainActor
@Test(.timeLimit(.minutes(1))) func pictureOfSendingToAConnectedPhone() async throws {
    guard let folder = ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"] else { return }
    _ = NSApplication.shared
    let phone = try FakePhone()
    defer { phone.remove() }
    let files = try some((1...7).map { "Holiday photo \($0).jpg" } + ["Trip plan with a rather long name for a file.pdf"], in: phone)
    let dark = ConnectedPhone(name: "Pixel 8", serial: phone.serial, isMirrored: true, isDark: true)
    let long = ConnectedPhone(name: "Samsung Galaxy S26 Ultra Enterprise Edition", serial: "x", isWireless: true)
    let tablet = try nearbyDevice("Galaxy Tab", kind: .tablet), other = try nearbyDevice("Priya’s phone with a long name")

    func make(_ files: [URL] = [], _ connected: ConnectedPhone = dark, _ phones: [ConnectedPhone] = [], devices: [NearbyDevice] = [],
              _ change: (PhoneSending) -> Void = { _ in }) -> PhoneSending {
        let sending = PhoneSending(link: .init(adb: phone.adb), files: files, devices: devices, connected: connected, phones: phones)
        change(sending)
        return sending
    }
    let again = make(files, dark)
    again.sendToConnectedPhone()
    try await eventually { !again.step.isBusy }
    again.again(keepingFiles: false)
    again.add(files + (try some(["New.txt"], in: phone)))
    again.sendToConnectedPhone()
    let done = make([files[0]], pixel())
    done.sendToConnectedPhone()
    try await eventually { !done.step.isBusy }
    let failed = make(files + [URL(fileURLWithPath: "/gone/One.txt"), URL(fileURLWithPath: "/gone/Two with a much longer name than usual.txt")], pixel())
    failed.sendToConnectedPhone()
    try await eventually { !failed.step.isBusy }
    let states: [(String, PhoneSending)] = [
        ("empty", make()),
        ("dropping", make([], pixel()) { $0.dropping = true }),
        ("files", make(files)),
        ("long", make([files[0]], long, [long, dark])),
        ("others", make(files, pixel(), devices: [tablet, other]) { $0.showsOthers = true }),
        ("others-empty", make([], pixel()) { $0.showsOthers = true }),
        ("lost", make([files[7]], pixel(), [pixel(), long, galaxy]) { $0.found(current: long, all: [long, galaxy]) }),
        ("link", make { $0.take(.text("https://www.phonemirror.in/setup/")) }),
        ("text", make([], long) { $0.take(.text("Buy milk\nand bread")) }),
        ("text-long", make { $0.take(.text(String(repeating: "Many words. ", count: 25_000))) }),
        ("again", again),
        ("done", done),
        ("failed", failed),
        ("copying", { let s = PhoneSending(step: .copying("Pixel 8", "Copying to your phone: Film.mp4 (2 of 3)"), files: files); s.take(.files(files)); return s }()),
    ]
    for (name, sending) in states {
        let window = pictureWindow(SendView().environmentObject(sending), title: "Send to Phone", style: [.titled, .closable])
        try await Task.sleep(for: .milliseconds(350))
        window.contentView?.layoutSubtreeIfNeeded()
        try savePicture(of: window, to: URL(fileURLWithPath: folder).appendingPathComponent("sending-\(name).png"))
        #expect(window.frame.height < 760, "\(name) is \(window.frame.height) high")
        window.close()
    }
}
