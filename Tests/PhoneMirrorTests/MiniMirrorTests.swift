import AppKit
import SwiftUI
import Testing
@testable import PhoneMirror

// MARK: Sums

private let main = CGRect(x: 0, y: 43, width: 1470, height: 880), left = CGRect(x: -1920, y: 0, width: 1920, height: 1055)
private let upright = CGSize(width: 460, height: 1024), sideways = CGSize(width: 1024, height: 460)

@Test func miniMirrorKeepsThePhonesShape() {
    for picture in [upright, sideways, .zero, CGSize(width: 1000, height: 1000)] {
        let size = MiniPlace.size(500, picture: picture)
        #expect(abs(max(size.width, size.height) - 500) <= 1)
        if picture.width > 0 { #expect(abs(size.width / size.height - picture.width / picture.height) < 0.01) }
        // Never too small for its buttons, never bigger than the display.
        for length in [1.0, 300, 5000] {
            let fitting = MiniPlace.size(MiniPlace.allowed(length, picture: picture, on: main, strip: 34), picture: picture)
            #expect(fitting.width >= MiniPlace.narrowest - 1 && fitting.height + 34 <= main.height && fitting.width <= main.width)
        }
    }
    // On a tiny display it gets small instead of sticking out.
    #expect(MiniPlace.allowed(900, picture: upright, on: CGRect(x: 0, y: 0, width: 500, height: 200), strip: 34) == 138)
}

@Test func miniMirrorSitsInsideItsCorner() {
    let size = CGSize(width: 200, height: 440)
    for screen in [main, left] {
        for corner in MiniCorner.allCases {
            let frame = MiniPlace.frame(size, in: corner, of: screen)
            #expect(screen.contains(frame) && frame.size == size)
            #expect(MiniPlace.heading(frame, velocity: .zero, screens: [main, left], pointer: CGPoint(x: frame.midX, y: frame.midY)).corner == corner)
            #expect(MiniCorner(top: corner.isTop, left: corner.isLeft) == corner)
        }
    }
}

@Test func aThrowDecidesTheCorner() {
    let screens = [main, left]
    let window = MiniPlace.frame(CGSize(width: 200, height: 440), in: .bottomRight, of: main)
    func throwing(_ dx: CGFloat, _ dy: CGFloat, from: CGRect = window) -> (Int, MiniCorner) {
        let result = MiniPlace.heading(from, velocity: CGVector(dx: dx, dy: dy), screens: screens, pointer: CGPoint(x: from.midX, y: from.midY))
        return (result.screen, result.corner)
    }
    #expect(throwing(0, 0) == (0, .bottomRight))
    #expect(throwing(-4000, 0) == (0, .bottomLeft))
    #expect(throwing(0, 2500) == (0, .topRight))
    #expect(throwing(-4000, 2500) == (0, .topLeft))
    #expect(throwing(6000, -6000) == (0, .bottomRight)) // out of every display: stays on this one
    // From the left half, well into the other display.
    #expect(throwing(-3000, 0, from: MiniPlace.frame(CGSize(width: 200, height: 440), in: .bottomLeft, of: main)) == (1, .bottomRight))
    #expect(MiniPlace.heading(window, velocity: .zero, screens: [], pointer: .zero).corner == .bottomRight)
}

@Test func theSpringArrivesFromAnywhereAndCanBeCaught() {
    var spring = MiniSpring(position: .zero, velocity: CGVector(dx: 3000, dy: -6000), goal: CGPoint(x: 900, y: 300))
    var seconds = 0.0, furthest = 0.0
    while !spring.isAtRest, seconds < 5 {
        spring.step(1.0 / 60)
        seconds += 1.0 / 60
        furthest = max(furthest, spring.position.x)
    }
    #expect(seconds > 0.2 && seconds < 1.2)
    #expect(furthest < 1100) // it may swing past its goal, a little
    // Slow displays, hiccups and nonsense don't make it explode.
    for step in [0.5, 10, -1, 0.09] {
        var other = MiniSpring(position: .zero, velocity: CGVector(dx: 6000, dy: 6000), goal: CGPoint(x: 10, y: 10))
        for _ in 0..<200 { other.step(step) }
        #expect(abs(other.position.x) < 2000 && abs(other.position.y) < 2000)
    }
    // Caught in flight: a new one starts from the same place with the same speed.
    var first = MiniSpring(position: .zero, velocity: .zero, goal: CGPoint(x: 500, y: 0))
    first.step(0.1)
    let second = MiniSpring(position: first.position, velocity: first.velocity, goal: CGPoint(x: 0, y: 0))
    #expect(second.position == first.position && second.velocity.dx > 500)
}

@Test func aThrowIsAsFastAsTheLastMoments() {
    var way = MiniThrow()
    for step in 0...20 { way.add(CGPoint(x: step < 10 ? 0 : (step - 10) * 10, y: 0), at: Double(step) / 100) }
    #expect(abs(way.velocity(at: 0.2).dx - 1000) < 1)
    #expect(way.velocity(at: 0.5) == .zero) // held still before letting go
    #expect(MiniThrow().velocity(at: 1) == .zero)
    var jump = MiniThrow()
    jump.add(.zero, at: 0)
    jump.add(CGPoint(x: 1e6, y: -1e6), at: 0.02)
    #expect(jump.velocity(at: 0.02) == CGVector(dx: 6000, dy: -6000))
}

@Test func thePlaceIsRememberedForEveryArrangementOfDisplays() throws {
    let suite = "mini-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(MiniPlace.saved(defaults, arrangement: "home", screens: 2) == MiniPlace())
    MiniPlace(screen: 1, corner: .topLeft, length: 600).save(defaults, arrangement: "home")
    MiniPlace(screen: 0, corner: .topRight, length: 300).save(defaults, arrangement: "away")
    #expect(MiniPlace.saved(defaults, arrangement: "home", screens: 2) == MiniPlace(screen: 1, corner: .topLeft, length: 600))
    #expect(MiniPlace.saved(defaults, arrangement: "home", screens: 1).screen == 0) // never on a display that isn't there
    #expect(MiniPlace.saved(defaults, arrangement: "new", screens: 3) == MiniPlace(screen: 0, corner: .topRight, length: 300))
    for index in 0..<40 { MiniPlace().save(defaults, arrangement: "display \(index)") }
    #expect((defaults.dictionary(forKey: MiniPlace.key)?.count ?? 0) <= MiniPlace.most + 2)
    #expect(MiniPlace.saved(defaults, arrangement: "display 39", screens: 1) == MiniPlace())
    // Whatever is written there, it is a sensible place.
    for text in ["", "1", "a,b,c", "0,topLeft,nan", "0,topLeft,1e99", "-5,topLeft,300", "0,middle,300"] {
        defaults.set(["home": text], forKey: MiniPlace.key)
        let place = MiniPlace.saved(defaults, arrangement: "home", screens: 1)
        #expect(place.screen == 0 && place.length >= 100 && place.length <= 5000)
    }
    #expect(MiniPlace.arrangement([main, left]) == "1470x880+0+43 1920x1055-1920+0")
}

@Test func theLineOfADarkPhoneKeepsItAwake() {
    let line = PhoneLink.serverOptions(.init(control: true, wake: true, keepActive: true), scid: "0000000a") ?? []
    #expect(line.contains("keep_active=true") && line.contains("video=false") && !line.contains { $0.hasPrefix("power") })
    let plain = PhoneLink.serverOptions(.init(control: true), scid: "0000000a") ?? []
    #expect(!plain.contains { $0.hasPrefix("keep_active") || $0.hasPrefix("power_off") } && plain.contains("power_on=false"))
    #expect(PhoneCommand.screenPower(false).data == Data([10, 0]) && PhoneCommand.screenPower(true).data == Data([10, 1]))
}

// MARK: The window, with a pretend phone

/// Mini Mirror with a pretend phone, a pretend mirror program and nothing on the person's screen.
@MainActor
private final class MiniTest {
    let phone: FakePhone, state: AppState, mini: MiniMirror
    private let suite = "mini-tests-\(UUID())"
    var hidden: [pid_t] = [], shown: [pid_t] = [], problems: [FriendlyError] = []

    init(pocket: Bool = false) throws {
        phone = try FakePhone()
        try phone.set("link-video.bin", data: FakeVideo.stream())
        let scrcpy = phone.root.appendingPathComponent("scrcpy")
        try AppsPhone.scrcpyScript.write(to: scrcpy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scrcpy.path)
        state = AppState(defaults: try #require(UserDefaults(suiteName: suite)), shareOptions: { nil }, tools: (phone.adb, scrcpy))
        state.devices = [phone.device]
        state.showToolbar = false
        state.pocketMode = pocket
        mini = state.mac.mini
        mini.showsPanel = false
        mini.isStill = { true }
        mini.displays = { [main, left] }
        mini.arrangement = { "test" }
        mini.server = PhoneLink.Server(file: URL(fileURLWithPath: "/dev/null"), version: "5.0.1")
        state.phoneScreen.server = mini.server
        mini.mirrorWindow = MirrorWindow(hide: { [weak self] in self?.hidden.append($0); return true },
                                         show: { [weak self] in self?.shown.append($0) }, isOnScreen: { _ in true })
        state.presentError = { [weak self] in self?.problems.append($0) }
    }

    func end() {
        mini.close()
        state.stopMirroring()
        state.mac.quit(state)
        UserDefaults.standard.removePersistentDomain(forName: suite)
        phone.remove()
    }

    var sent: Data { (try? Data(contentsOf: phone.root.appendingPathComponent("link-control.bin"))) ?? Data() }
    var options: String { (try? String(contentsOf: phone.root.appendingPathComponent("link-options.txt"), encoding: .utf8)) ?? "" }

    func startMirror() async -> Bool {
        state.mirror()
        return await waitFor { self.state.isMirroring && !self.state.isBusy }
    }
    func openMini() async -> Bool {
        state.use(.miniMirror)
        return await waitFor { self.mini.phase == .live }
    }
    /// A drag of the strip, from its middle.
    func drag(by way: CGVector, seconds: Double) {
        guard let panel = mini.panel else { return }
        let start = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        mini.grab(at: start, time: 0)
        for step in 1...10 {
            let part = Double(step) / 10
            mini.drag(to: CGPoint(x: start.x + way.dx * part, y: start.y + way.dy * part), time: seconds * part)
        }
        mini.letGo(at: CGPoint(x: start.x + way.dx, y: start.y + way.dy), time: seconds, clicks: 1)
    }
}

@MainActor
@Test(.timeLimit(.minutes(2))) func miniMirrorWorksWithoutAMirror() async throws {
    let test = try MiniTest()
    defer { test.end() }
    let mini = test.mini
    #expect(test.state.tool(.miniMirror)?.isEnabled == true && !test.state.mac.isBusy)
    #expect(await test.openMini())
    #expect(test.state.mac.isBusy && !test.state.mac.hidesToolbar && test.state.tool(.miniMirror)?.isOn == true)
    #expect(test.options.contains("max_size=1024") && test.options.contains("video_bit_rate=2000000") && !test.options.contains("power_on=false"))
    let panel = try #require(mini.panel), content = try #require(panel.contentView as? MiniContent)
    content.layoutSubtreeIfNeeded()
    #expect(await waitFor { content.screen.pictureSize == CGSize(width: 320, height: 640) })

    // In the corner, in the phone's shape, with the strip above.
    let size = MiniPlace.size(440, picture: CGSize(width: 320, height: 640))
    #expect(panel.frame == CGRect(x: main.maxX - 14 - size.width, y: main.minY + 14, width: size.width, height: size.height + MiniMirror.strip))
    #expect(panel.level == .floating && panel.collectionBehavior.contains(.canJoinAllSpaces) && panel.collectionBehavior.contains(.fullScreenAuxiliary))
    #expect(panel.styleMask.contains(.nonactivatingPanel) && panel.styleMask.contains(.resizable) && panel.canBecomeKey)
    mini.isOnTop = false
    #expect(panel.level == .normal && !panel.collectionBehavior.contains(.canJoinAllSpaces))

    // Every click in the picture is the phone's: nothing lies over it.
    content.layoutSubtreeIfNeeded()
    for point in [CGPoint(x: 3, y: 3), CGPoint(x: size.width / 2, y: size.height / 2), CGPoint(x: size.width - 3, y: size.height - 3)] {
        #expect(content.hitTest(point) === content.screen)
    }
    mini.press(.back)
    let back = PhoneCommand.key(4, down: true).data + PhoneCommand.key(4, down: false).data
    #expect(await waitFor { test.sent.range(of: back) != nil })

    // Dragged with some speed: to the corner it is heading for. At the top the strip is below.
    test.drag(by: CGVector(dx: -60, dy: 60), seconds: 0.02)
    #expect(mini.place.corner == .topLeft && mini.place.screen == 0 && !content.stripIsAbove)
    #expect(panel.frame == CGRect(x: 14, y: main.maxY - 14 - size.height - MiniMirror.strip, width: size.width, height: size.height + MiniMirror.strip))
    #expect(MiniPlace.saved(test.state.defaults, arrangement: "test", screens: 2) == mini.place)
    // Slowly, over to the other display.
    test.drag(by: CGVector(dx: -300, dy: -600), seconds: 2)
    #expect(mini.place.screen == 1 && left.contains(panel.frame))

    // At the edges the shape stays, whatever the mouse does.
    mini.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification))
    for proposed in [NSSize(width: 400, height: panel.frame.height), NSSize(width: panel.frame.width, height: 700), NSSize(width: 5, height: 5), NSSize(width: 9000, height: 9000)] {
        let result = mini.windowWillResize(panel, to: proposed)
        #expect(abs(result.width / (result.height - MiniMirror.strip) - 0.5) < 0.01)
        #expect(result.width >= MiniPlace.narrowest - 1 && result.height <= left.height)
    }
    let link = try #require(mini.link)
    mini.close()
    #expect(mini.panel == nil && mini.link == nil && !link.isOpen && !test.state.mac.isBusy)
}

@MainActor
@Test(.timeLimit(.minutes(2))) func theSpringCanBeCaughtInFlight() async throws {
    let test = try MiniTest()
    defer { test.end() }
    #expect(await test.openMini())
    let mini = test.mini, panel = try #require(mini.panel)
    mini.isStill = { false }
    test.drag(by: CGVector(dx: -80, dy: 0), seconds: 0.03)
    #expect(mini.place.corner == .bottomLeft && mini.isMoving)
    for _ in 0..<5 { mini.move(by: 1.0 / 60) }
    let caught = panel.frame
    #expect(caught.minX > 14 && caught.minX < main.maxX - 300)
    mini.grab(at: CGPoint(x: caught.midX, y: caught.maxY - 10), time: 10)
    #expect(!mini.isMoving && panel.frame == caught) // it stops under the hand, without a jump
    mini.move(by: 1)
    #expect(panel.frame == caught)
    mini.drag(to: CGPoint(x: caught.midX + 5, y: caught.maxY - 10), time: 10.2)
    mini.letGo(at: CGPoint(x: caught.midX + 5, y: caught.maxY - 10), time: 11, clicks: 1)
    #expect(mini.isMoving)
    for _ in 0..<300 where mini.isMoving { mini.move(by: 1.0 / 60) }
    #expect(!mini.isMoving && main.contains(panel.frame))
}

@MainActor
@Test(.timeLimit(.minutes(3))) func theMirrorIsHiddenAndComesBack() async throws {
    let test = try MiniTest()
    defer { test.end() }
    let mini = test.mini, state = test.state
    #expect(await test.startMirror())
    let mirror = try #require(state.scrcpy.processID)
    #expect(await test.openMini())
    #expect(await waitFor { mini.hidesMirror })
    #expect(test.hidden == [mirror] && state.mac.hidesToolbar)
    #expect(test.options.contains("power_on=false")) // the mirror has woken it already

    // The button again: the big mirror is back, and it is the same one.
    state.use(.miniMirror)
    #expect(!mini.isOpen && test.shown == [mirror] && state.scrcpy.processID == mirror && !state.mac.hidesToolbar)

    // A double click on the strip does the same. One click doesn't.
    #expect(await test.openMini())
    #expect(await waitFor { mini.hidesMirror })
    let point = CGPoint(x: 100, y: 100)
    mini.grab(at: point, time: 0); mini.letGo(at: point, time: 0.1, clicks: 1)
    #expect(mini.isOpen)
    mini.grab(at: point, time: 0.2); mini.letGo(at: point, time: 0.3, clicks: 2)
    #expect(!mini.isOpen && test.shown == [mirror, mirror] && state.isMirroring)

    // Pocket mode comes and goes; the mirror and the small window stay.
    #expect(await test.openMini())
    #expect(await waitFor { mini.hidesMirror })
    mini.togglePocket()
    #expect(await waitFor { state.phoneIsDark && !state.switchingScreen })
    #expect(state.scrcpy.processID == mirror && mini.pocket)

    // Another stream setting starts the mirror again: the small window stays, and hides the new one too.
    state.alwaysOnTop = true
    #expect(await waitFor { state.isMirroring && (state.scrcpy.processID ?? mirror) != mirror && mini.hidesMirror && test.hidden.last == state.scrcpy.processID })
    #expect(mini.isOpen && state.pocketMode && mini.pocket && test.hidden.last == state.scrcpy.processID)

    // The cross ends both: nothing goes on out of sight.
    mini.closeByPerson()
    #expect(!mini.isOpen)
    #expect(await waitFor { !state.isMirroring })
    #expect(test.shown.count == 2 && test.problems.isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(2))) func aMirrorThatIsStoppedTakesTheSmallWindowWithIt() async throws {
    let test = try MiniTest()
    defer { test.end() }
    #expect(await test.startMirror())
    #expect(await test.openMini())
    #expect(await waitFor { test.mini.hidesMirror })
    test.state.stopMirroring()
    #expect(await waitFor { !test.mini.isOpen })
    #expect(!test.state.isMirroring && test.shown.isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(2))) func aDoubleClickStartsTheMirrorWhenThereWasNone() async throws {
    let test = try MiniTest()
    defer { test.end() }
    #expect(await test.openMini())
    test.mini.backToMirror()
    #expect(test.mini.phase == .startingMirror && test.mini.link == nil)
    #expect(await waitFor { !test.mini.isOpen })
    #expect(test.state.isMirroring && test.hidden.isEmpty && test.problems.isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(2))) func pocketModeWithoutAMirrorDarkensThePhone() async throws {
    let test = try MiniTest(pocket: true)
    defer { test.end() }
    let state = test.state
    #expect(await test.openMini())
    #expect(state.phoneIsDark && test.phone.events == ["armed", "dark"]) // before the first picture
    let link = test.mini.link
    test.mini.togglePocket()
    #expect(await waitFor { !state.mirroringInPocketMode && !state.switchingScreen })
    #expect(!test.mini.pocket && !state.pocketMode && test.mini.link === link && test.mini.phase == .live)
    #expect(test.phone.events.contains("lit") && !test.phone.events.contains("locked"))

    // Dark again, and over to the big mirror: it stays dark and isn't locked on the way.
    test.mini.togglePocket()
    #expect(await waitFor { state.phoneIsDark && !state.switchingScreen })
    test.mini.backToMirror()
    #expect(await waitFor { !test.mini.isOpen && state.isMirroring && !state.isBusy })
    #expect(state.phoneIsDark && !test.phone.events.contains("locked") && !test.phone.events.contains("asleep"))
    state.stopMirroring()
    #expect(await waitFor { test.phone.events.contains("locked") })
}

@MainActor
@Test(.timeLimit(.minutes(2))) func closingTheSmallWindowLocksADarkPhone() async throws {
    let test = try MiniTest(pocket: true)
    defer { test.end() }
    #expect(await test.openMini())
    #expect(test.state.phoneIsDark)
    test.mini.close()
    #expect(await waitFor { test.phone.events.contains("locked") })
    #expect(!test.state.mirroringInPocketMode && test.state.pocketMode)
}

@MainActor
@Test(.timeLimit(.minutes(3))) func aLostPhoneIsSaidAndCanBeTriedAgain() async throws {
    let test = try MiniTest()
    defer { test.end() }
    let mini = test.mini, state = test.state
    state.autoReconnect = false
    #expect(await test.openMini())
    // Asleep: no line to the phone. Awake: it is back.
    mini.sleep()
    #expect(mini.link == nil && mini.isOpen)
    mini.wake()
    #expect(await waitFor { mini.phase == .live && mini.link != nil })
    // The phone goes away.
    try test.phone.set("link-refuses", "")
    try test.phone.set("link-breaks", "")
    mini.press(.home)
    #expect(await waitFor(60) { if case .lost = mini.phase { true } else { false } })
    let content = try #require(mini.panel?.contentView as? MiniContent)
    #expect(!content.message.isHidden && mini.isStripShown && mini.link == nil)
    try FileManager.default.removeItem(at: test.phone.root.appendingPathComponent("link-refuses"))
    mini.tryAgain()
    #expect(await waitFor { mini.phase == .live })
    #expect(content.message.isHidden)
    // No phone at all: said once, nothing opens.
    mini.close()
    state.devices = []
    #expect(state.tool(.miniMirror)?.isEnabled == false)
    #expect(MiniMirror.words(.noPicture(""), isConnected: false, withMirror: true) == "Your phone isn’t connected.")
}

/// The app was started with the Mac and its panel never opened: it doesn't know yet that a phone is there.
@MainActor
@Test(.timeLimit(.minutes(2))) func theKeysLookForThePhoneFirst() async throws {
    let test = try MiniTest()
    defer { test.end() }
    test.state.devices = []
    #expect(test.state.tool(.miniMirror)?.isEnabled == false)
    test.state.perform(.miniMirror)
    test.state.perform(.miniMirror) // pressed again while the phone is being looked for: still one window, and it stays
    #expect(await waitFor { test.mini.phase == .live })
    #expect(test.state.currentPhone?.serial == test.phone.serial && test.problems.isEmpty)
    #expect(test.mini.link?.onTypedPaste != nil)
    test.state.perform(.miniMirror) // closing needs no phone
    #expect(!test.mini.isOpen)
}

/// A phone that can't make a second video hangs up before the first picture.
@MainActor
@Test(.timeLimit(.minutes(2))) func aPhoneThatRefusesASecondVideoIsNotABrokenConnection() async throws {
    let test = try MiniTest()
    defer { test.end() }
    try test.phone.set("link-no-picture", "")
    #expect(await test.startMirror())
    test.state.use(.miniMirror)
    #expect(await waitFor { if case .lost = test.mini.phase { true } else { false } })
    #expect(test.mini.phase == .lost("Your phone didn’t send a picture. Some phones can’t send two at once."))
    #expect(test.state.isMirroring && test.hidden.isEmpty) // the big mirror stays where it is
}

@MainActor
@Test(.timeLimit(.minutes(2))) func theKeyboardMovesAndSizesIt() async throws {
    let test = try MiniTest()
    defer { test.end() }
    #expect(await test.openMini())
    let panel = try #require(test.mini.panel)
    func press(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = .command) -> Bool {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                           characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return false }
        return panel.performKeyEquivalent(with: event)
    }
    let up = String(UnicodeScalar(NSUpArrowFunctionKey)!), before = panel.frame
    #expect(press(up, 126, [.command, .function, .numericPad]))
    #expect(test.mini.place.corner == .topRight && panel.frame != before)
    let width = panel.frame.width
    #expect(press("+", 30) && panel.frame.width > width)
    #expect(!press("+", 30, []))
    #expect(press("w", 13) && !test.mini.isOpen)
}

/// Every connection brings a new link with a decoder. The old one has to go away: a phone on weak Wi-Fi connects
/// many times a day, and the window opens and closes just as often.
@MainActor
@Test(.timeLimit(.minutes(2))) func nothingIsLeftOfALinkThatEnded() async throws {
    let test = try MiniTest()
    defer { test.end() }
    final class Weak { weak var link: PhoneLink?; init(_ link: PhoneLink?) { self.link = link } }
    var links: [Weak] = []
    for _ in 1...3 {
        #expect(await test.openMini())
        links.append(Weak(test.mini.link))
        #expect(links.last?.link != nil)
        test.mini.sleep()
        test.mini.wake()
        #expect(await waitFor { test.mini.phase == .live && test.mini.link != nil })
        links.append(Weak(test.mini.link))
        test.mini.close()
    }
    #expect(await waitFor { links.allSatisfy { $0.link == nil } }, "\(links.filter { $0.link != nil }.count) of \(links.count) are still there")
}

/// The small window in all its states, side by side on a made-up desktop.
@MainActor
@Test(.timeLimit(.minutes(2))) func pictureOfTheMacMiniMirror() async throws {
    guard let folder = MacPictures.folder else { return }
    let desk = NSView(frame: CGRect(x: 0, y: 0, width: 1180, height: 540))
    desk.wantsLayer = true
    let paint = CAGradientLayer()
    paint.frame = desk.bounds
    paint.colors = [NSColor.systemTeal.cgColor, NSColor.systemIndigo.cgColor, NSColor.systemOrange.cgColor]
    desk.layer?.addSublayer(paint)
    var tests: [MiniTest] = []
    defer { tests.forEach { $0.end() } }
    var x: CGFloat = 20
    for (index, width) in [220.0, 164, 220, 220, 220].enumerated() {
        let test = try MiniTest(pocket: index == 0)
        tests.append(test)
        if index == 3 {
            try test.phone.set("link-refuses", "")
            test.state.use(.miniMirror)
            #expect(await waitFor(60) { if case .lost = test.mini.phase { true } else { false } })
        } else if index == 4 {
            #expect(await test.openMini())
            test.mini.sleep()
        } else { #expect(await test.openMini()) }
        test.mini.pointer(isNear: true)
        let content = try #require(test.mini.panel?.contentView as? MiniContent)
        content.stripIsAbove = index != 2
        content.removeFromSuperview()
        content.frame = CGRect(x: x, y: 30, width: width, height: width * 2 + MiniMirror.strip)
        desk.addSubview(content)
        if index < 3 { // what a phone would show
            let host = NSHostingView(rootView: LinearGradient(colors: [.pink, .purple, .blue], startPoint: .top, endPoint: .bottom))
            host.frame = CGRect(x: 0, y: 0, width: width, height: width * 2)
            content.screen.addSubview(host)
        }
        x += width + 20
    }
    let window = NSWindow(contentRect: desk.frame, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOT_LOOK"] == "light" ? .aqua : .darkAqua)
    window.contentView = desk
    window.orderBack(nil)
    try await Task.sleep(for: .seconds(0.6))
    try savePicture(of: window, to: URL(fileURLWithPath: folder).appendingPathComponent("mac-mini.png"))
    window.close()
}
