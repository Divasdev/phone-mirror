import SwiftUI
import Testing
@testable @preconcurrency import PhoneMirror

private let server = PhoneLink.Server(file: URL(fileURLWithPath: "/dev/null"), version: "5.0.1")

/// A presentation of a pretend phone. No window comes on the screen.
@MainActor
private final class PresentationBench {
    let phone: FakePhone
    let suite = "phonemirror-tests-\(UUID().uuidString)"
    let defaults: UserDefaults
    let presentation: Presentation
    var links: [PhoneLink] = []
    var waits: [Bool] = []
    var hidden: [pid_t] = [], shown: [pid_t] = [], errors: [String] = []
    var pid: pid_t? = 4242
    var changes: [Bool] = []

    init(width: Int = 320, height: Int = 640) throws {
        phone = try FakePhone()
        try phone.set("link-video.bin", data: FakeVideo.stream(width: width, height: height))
        defaults = UserDefaults(suiteName: suite)!
        presentation = Presentation(defaults: defaults)
        presentation.showsWindows = false
        presentation.mirror = { [unowned self] in pid }
        presentation.hide = { [unowned self] in hidden.append($0); return true }
        presentation.unhide = { [unowned self] in shown.append($0) }
        presentation.showHeld = { [unowned self] in errors.append($0.title) }
        presentation.onPresenting = { [unowned self] in changes.append(presentation.isPresenting) }
    }

    func start() {
        presentation.start(.init(name: "Fake Phone", video: .init(maxSize: 640), makeLink: { [unowned self] options in
            let link = PhoneLink(adb: phone.adb, serial: phone.serial, options: options, server: server)
            links.append(link)
            return link
        }, waitForPhone: { [unowned self] in waits.isEmpty ? false : waits.removeFirst() }))
    }

    func key(_ letter: String, code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) -> Bool {
        presentation.handle(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                             characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code)!)
    }

    /// The cable comes out: the pretend phone's program (and only that one, by its folder's name) is stopped.
    func breakOff() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        process.arguments = ["-f", phone.root.lastPathComponent]
        try? process.run()
        process.waitUntilExit()
    }

    func remove() {
        presentation.end()
        defaults.removePersistentDomain(forName: suite)
        phone.remove()
    }
}

// MARK: Drawing

@MainActor
@Test func drawingsStayWhereTheyWereDrawn() {
    let drawing = Annotations()
    drawing.pictureChanged(CGSize(width: 400, height: 800))
    drawing.begin(at: CGPoint(x: 0.1, y: 0.1)) // no tool: the mouse is a finger
    #expect(drawing.isEmpty && !drawing.canUndo)

    drawing.tool = .pen
    drawing.begin(at: CGPoint(x: 0.1, y: 0.1))
    drawing.extend(to: CGPoint(x: 0.1001, y: 0.1)) // too near to be worth a point
    drawing.extend(to: CGPoint(x: 0.5, y: 0.1))
    drawing.end()
    drawing.tool = .arrow
    drawing.ink = .blue
    drawing.begin(at: CGPoint(x: 0.2, y: 0.8))
    drawing.extend(to: CGPoint(x: 0.3, y: 0.7))
    drawing.extend(to: CGPoint(x: 0.6, y: 0.6))
    drawing.end()
    #expect(drawing.strokes.map(\.points.count) == [2, 2]) // an arrow has a start and an end
    #expect(drawing.strokes.last?.points.last == CGPoint(x: 0.6, y: 0.6))
    drawing.begin(at: CGPoint(x: 0.9, y: 0.9)) // a click makes no arrow, and no step to undo
    drawing.end()
    #expect(drawing.strokes.count == 2)

    // The same phone, sharper: everything stays. Turned: an empty page. Turned back: all is there again.
    let before = drawing.strokes
    drawing.pictureChanged(CGSize(width: 800, height: 1600))
    #expect(drawing.strokes == before)
    drawing.pictureChanged(CGSize(width: 1600, height: 800))
    #expect(drawing.isEmpty && !drawing.canUndo)
    drawing.tool = .highlighter
    drawing.begin(at: CGPoint(x: 0.5, y: 0.5))
    drawing.end()
    #expect(drawing.strokes.count == 1) // a dot
    drawing.pictureChanged(CGSize(width: 800, height: 1600))
    #expect(drawing.strokes == before && drawing.canUndo)

    // The eraser takes whole lines, and only those it touches.
    drawing.tool = .eraser
    drawing.begin(at: CGPoint(x: 0.3, y: 0.3))
    drawing.end()
    #expect(drawing.strokes == before)
    drawing.begin(at: CGPoint(x: 0.3, y: 0.11)) // in the middle of the line, not at one of its points
    drawing.end()
    #expect(drawing.strokes == [before[1]])
    drawing.undo()
    #expect(drawing.strokes == before)
    drawing.clear()
    #expect(drawing.isEmpty)
    drawing.undo()
    #expect(drawing.strokes == before)
    drawing.undo()
    drawing.undo()
    #expect(drawing.isEmpty && !drawing.canUndo)
    drawing.undo() // nothing left: nothing happens
    drawing.forget()
    #expect(drawing.tool == nil && drawing.strokes.isEmpty)
}

@MainActor
@Test func drawingsArePaintedWhereTheMouseWas() throws {
    let context = try #require(CGContext(data: nil, width: 200, height: 400, bitsPerComponent: 8, bytesPerRow: 800, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: 0, y: 400) // from the top, as in the window
    context.scaleBy(x: 1, y: -1)
    let line = [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.25)]
    Annotations.draw([.init(tool: .pen, ink: .red, width: .thick, points: line),
                      .init(tool: .highlighter, ink: .yellow, width: .thick, points: line.map { CGPoint(x: $0.x, y: 0.5) }),
                      .init(tool: .arrow, ink: .blue, width: .medium, points: line.map { CGPoint(x: $0.x, y: 0.75) })],
                     in: CGRect(x: 0, y: 0, width: 200, height: 400), context)
    let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    func pixel(_ x: Int, _ y: Int) -> [Int] { (0..<4).map { Int(bytes[y * 800 + x * 4 + $0]) } }
    #expect(pixel(100, 100)[0] > 240 && pixel(100, 100)[3] == 255)
    #expect((90...125).contains(pixel(100, 200)[3])) // see-through
    #expect(pixel(100, 300)[2] > 240)
    #expect(pixel(100, 40)[3] == 0 && pixel(20, 300)[3] == 0)
}

/// The finished lines are kept as one picture. It must look like drawing them all, and spare the work.
@MainActor
@Test func manyLinesStayQuickToDraw() throws {
    let drawing = Annotations(), view = AnnotationView(drawing)
    drawing.pictureChanged(CGSize(width: 400, height: 800))
    view.setFrameSize(NSSize(width: 200, height: 400))
    func canvas() throws -> CGContext {
        let context = try #require(CGContext(data: nil, width: Int(view.bounds.width) * 2, height: Int(view.bounds.height) * 2, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: 2, y: -2)
        return context
    }
    /// Draws the view, compares it with all lines drawn one by one, and says how many lines had to be painted.
    func look(_ what: String) throws -> Int {
        let real = try canvas(), wanted = try canvas(), before = view.painted
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: real, flipped: true)
        view.draw(view.bounds)
        NSGraphicsContext.restoreGraphicsState()
        Annotations.draw(drawing.strokes, in: view.bounds, wanted)
        let count = real.bytesPerRow * real.height
        let a = try #require(real.data).assumingMemoryBound(to: UInt8.self), b = try #require(wanted.data).assumingMemoryBound(to: UInt8.self)
        #expect(!(0..<count).contains { abs(Int(a[$0]) - Int(b[$0])) > 3 }, "\(what)")
        return view.painted - before
    }
    #expect(try look("nothing") == 0)
    for index in 0..<200 {
        drawing.tool = [.pen, .highlighter, .arrow][index % 3]
        drawing.ink = Annotations.Ink.allCases[index % 6]
        drawing.begin(at: CGPoint(x: 0.1, y: Double(index) / 200))
        for step in 1...6 { drawing.extend(to: CGPoint(x: 0.1 + Double(step) / 8, y: Double((index + step * 7) % 200) / 200)) }
        if index % 50 == 49 { #expect(try look("under the mouse \(index)") == (index == 49 ? 50 : 51)) } // 49 new ones, and the open one
        drawing.end()
    }
    #expect(try look("all") == 1)
    drawing.tool = .pen
    drawing.begin(at: CGPoint(x: 0.2, y: 0.2))
    for step in 1...20 {
        drawing.extend(to: CGPoint(x: 0.2 + Double(step) / 40, y: 0.2))
        #expect(try look("moving") == 1)
    }
    drawing.end()
    #expect(try look("ended") == 1 && look("again") == 0)
    drawing.undo()
    #expect(try look("undone") == 200)
    view.setFrameSize(NSSize(width: 300, height: 600))
    #expect(try look("larger") == 200)
    drawing.pictureChanged(CGSize(width: 800, height: 400))
    view.setFrameSize(NSSize(width: 400, height: 200))
    #expect(try look("turned") == 0)
    drawing.begin(at: CGPoint(x: 0.5, y: 0.5))
    drawing.end()
    #expect(try look("sideways") == 1)
    drawing.clear()
    #expect(try look("cleared") == 0)
}

// MARK: Keys

@MainActor
@Test func everyKeyDoesOneThing() {
    let expected: [String: Presentation.Command] = [
        "p": .tool(.pen), "h": .tool(.highlighter), "a": .tool(.arrow), "e": .tool(.eraser), "t": .touch, "z": .undo, "c": .clear, "f": .fullScreen,
        "k": .typing, "o": .options, "/": .keys, "1": .ink(.red), "6": .ink(.black), "[": .width(.thin), "]": .width(.thick), "\u{1b}": .leave,
    ]
    for (key, command) in expected { #expect(Presentation.command(key) == command) }
    for key in ["7", "0", "x", "", "\r", " ", "\t"] { #expect(Presentation.command(key) == nil) }
    // A Russian keyboard: the P key writes "з".
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                 characters: "з", charactersIgnoringModifiers: "з", isARepeat: false, keyCode: 35)!
    #expect(Presentation.letter(event) == "p")
    for (_, color) in Presentation.backgrounds { #expect(Presentation.color(Presentation.hex(color)).map(Presentation.hex) == Presentation.hex(color)) }
    #expect(Presentation.color("zzzzzz") == nil && Presentation.color("fff") == nil)
}

// MARK: From start to end

@MainActor
@Test(.timeLimit(.minutes(2))) func aPresentationShowsThePhoneAndPutsEverythingBack() async throws {
    let bench = try PresentationBench()
    defer { bench.remove() }
    let presentation = bench.presentation
    bench.start()
    #expect(presentation.isPresenting && presentation.card == .privacy) // the first time, what others can see is explained
    #expect(await eventually { presentation.phase == .live && presentation.stage?.picture == CGSize(width: 320, height: 640) })
    #expect(bench.hidden == [4242] && bench.shown.isEmpty)
    let stage = try #require(presentation.stage)
    let options = try String(contentsOf: bench.phone.root.appendingPathComponent("link-options.txt"), encoding: .utf8)
    #expect(options.contains("keep_active=true") && options.contains("audio=false") && !options.contains("show_touches") && !options.contains("stay_awake"))

    // Errors of the rest of the app wait. Only the newest is shown, afterwards.
    #expect(presentation.holds(FriendlyError(title: "One", advice: "…")) && presentation.holds(FriendlyError(title: "Two", advice: "…")))

    // Keys choose tools and don't reach the phone.
    #expect(bench.key("\u{1b}") && presentation.card == nil)
    #expect(bench.key("p") && presentation.drawing.tool == .pen)
    #expect(bench.key("3") && presentation.drawing.ink == .green)
    #expect(bench.key("x")) // means nothing, and stays here
    presentation.drawing.begin(at: CGPoint(x: 0.5, y: 0.5))
    presentation.drawing.end()
    #expect(!presentation.drawing.isEmpty)
    #expect(bench.key("z", .command) && presentation.drawing.isEmpty)
    #expect(!bench.key("q", .command)) // the Mac's own
    // A German keyboard: [ is Option and 5, \ is Option, Shift and 7, and @ (Option and L) means nothing here.
    func option(_ typed: String, on key: String, code: UInt16) -> Bool {
        presentation.handle(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0, windowNumber: 0, context: nil,
                                             characters: typed, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!)
    }
    #expect(option("[", on: "5", code: 23) && presentation.drawing.width == .thin && presentation.drawing.ink == .green)
    #expect(option("\\", on: "/", code: 26) && presentation.drawing.width == .medium)
    #expect(option("]", on: "6", code: 22) && presentation.drawing.width == .thick)
    #expect(!option("@", on: "l", code: 37))
    #expect(bench.key("k") && presentation.isTyping && presentation.drawing.tool == nil)
    #expect(!bench.key("p") && presentation.drawing.tool == nil) // now it goes on to the phone
    #expect(bench.key("\u{1b}") && !presentation.isTyping && presentation.isPresenting)

    // A ring where the mouse presses on the phone, not beside it, and none while drawing.
    stage.setFrameSize(NSSize(width: 700, height: 860))
    stage.layoutSubtreeIfNeeded()
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat) {
        #expect(!presentation.handle(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 430), modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!))
    }
    for (x, tool, expected) in [(350, nil, true), (20, nil, false), (350, .pen, false)] as [(CGFloat, Annotations.Tool?, Bool)] {
        presentation.drawing.tool = tool
        mouse(.leftMouseDown, x)
        #expect(stage.showsTouch == expected)
        mouse(.leftMouseUp, x)
        #expect(!stage.showsTouch)
    }
    presentation.drawing.tool = nil

    // Full screen and back, without a new connection, and in the same window: that is what others see in a video call.
    #expect(!presentation.displays.isEmpty)
    let window = try #require(presentation.window), frame = window.frame, style = window.styleMask
    #expect(bench.key("f") && presentation.isFullScreen && presentation.stage === stage)
    #expect(presentation.window === window && window.contentView === stage && window.styleMask == .borderless && window.level == PresentationWindow.above)
    #expect(NSScreen.screens.contains { $0.frame == window.frame && $0.displayID == presentation.displayID })
    presentation.fill(presentation.displays[0].id) // another display, straight from the first one
    presentation.leaveFullScreen()
    #expect(!presentation.isFullScreen && presentation.displayID == nil && bench.links.count == 1)
    #expect(presentation.window === window && window.contentView === stage && window.styleMask == style && window.level == .normal)
    #expect(window.frame == frame && window.titlebarAppearsTransparent && window.titleVisibility == .hidden)

    // The mirror can be brought back meanwhile, and one that starts again is hidden again.
    presentation.hidesMirror = false
    #expect(bench.shown == [4242])
    presentation.hidesMirror = true
    bench.pid = 4243
    presentation.hideMirror()
    #expect(await eventually { bench.hidden.last == 4243 })

    #expect(bench.key("\u{1b}")) // nothing open any more: the end
    #expect(!presentation.isPresenting && presentation.stage == nil && presentation.link == nil)
    #expect(bench.shown.last == 4243 && bench.errors == ["Two"] && bench.changes == [true, false])
    #expect(!bench.links[0].isOpen)

    // The second time it starts right away.
    bench.start()
    #expect(presentation.card == nil)
    presentation.end() // while it is still connecting
    try await Task.sleep(for: .milliseconds(600))
    #expect(!presentation.isPresenting && bench.links.allSatisfy { !$0.isOpen } && bench.errors.count == 1)
}

@MainActor
@Test(.timeLimit(.minutes(2))) func aPresentationComesBackAfterAnInterruption() async throws {
    let bench = try PresentationBench()
    defer { bench.remove() }
    let presentation = bench.presentation
    bench.waits = [true]
    bench.start()
    presentation.card = nil
    #expect(await eventually { presentation.phase == .live && presentation.stage?.picture.width == 320 })
    presentation.drawing.tool = .pen
    presentation.drawing.begin(at: CGPoint(x: 0.5, y: 0.5))
    presentation.drawing.end()

    // The phone's side goes away (the pretend one is a program of ours): it is waited for, then the window goes on.
    bench.breakOff()
    #expect(await eventually { bench.links.count == 2 && presentation.phase == .live })
    #expect(!presentation.drawing.isEmpty) // the drawing is still there
    #expect(bench.shown.isEmpty) // and the mirror still hidden

    // It doesn't come back: the window says so, and offers to try again.
    bench.breakOff()
    #expect(await eventually { if case .lost = presentation.phase { true } else { false } })
    #expect(presentation.isPresenting && presentation.activity == nil) // the display may sleep now
    presentation.tryAgain()
    #expect(await eventually { presentation.phase == .live && bench.links.count == 3 })
    #expect(presentation.activity != nil)

    // A phone that refuses is not asked over and over.
    try bench.phone.set("link-refuses", "")
    bench.waits = [true, true, true, true, true, true]
    bench.breakOff()
    #expect(await eventually(40) { if case .lost = presentation.phase { true } else { false } })
    #expect(bench.links.count <= 3 + SteadyLink.mostRetries)
    presentation.end()
    #expect(bench.shown == [4242] && presentation.activity == nil)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func theControlsGetOutOfTheWay() async throws {
    let bench = try PresentationBench()
    defer { bench.remove() }
    let presentation = bench.presentation
    bench.start()
    #expect(await eventually { presentation.phase == .live })
    try await Task.sleep(for: .seconds(Presentation.idleTime + 0.5))
    #expect(presentation.controlsShown) // a card is open
    presentation.card = nil
    #expect(await eventually(8) { !presentation.controlsShown })
    let move = NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
    #expect(!presentation.handle(move) && presentation.controlsShown)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func theRestOfTheAppKeepsQuietWhilePresenting() async throws {
    let bench = try PresentationBench()
    defer { bench.remove() }
    let files = try CaptureBench()
    defer { files.remove() }
    let state = AppState(defaults: files.defaults, tools: (bench.phone.adb, URL(fileURLWithPath: "/usr/bin/false")))
    let capture = state.capture
    capture.world = files.world
    #expect(capture.presentation.showsWindows == false)
    #expect(!capture.hidesToolbar && !capture.isBusy)
    capture.presentation.start(.init(name: "Fake", video: .init(maxSize: 640), makeLink: { PhoneLink(adb: bench.phone.adb, serial: "FAKE123", options: $0, server: server) },
                                     waitForPhone: { false }))
    #expect(capture.hidesToolbar && capture.isBusy)
    let tool = try #require(capture.tools(for: state).first { $0.id == .presentation })
    #expect(tool.isOn && tool.isEnabled && tool.title == "End Presentation")
    state.show(FriendlyError(title: "Later", advice: "…")) // would open a window if it weren't kept back
    capture.presentation.forgetHeld()
    tool.action()
    #expect(!capture.hidesToolbar && !capture.isBusy && !capture.presentation.isPresenting)
}

@Test func thePictureFitsTheConnection() {
    #expect(Presentation.video(usb: true, quality: nil).maxSize == 1920)
    #expect(Presentation.video(usb: false, quality: nil).maxSize == 1280)
    #expect(PhoneLink.serverOptions(.init(control: false, keepActive: true), scid: "0000abcd")?.contains("keep_active=true") != true)
}

// MARK: Pictures

@MainActor
@Test(.timeLimit(.minutes(4))) func pictureOfThePresentation() async throws {
    guard let folder = CapturePicture.folder else { return }
    _ = NSApplication.shared
    let bench = try PresentationBench()
    defer { bench.remove() }
    let model = bench.presentation
    model.showsFrame = true
    bench.start()
    model.card = nil
    #expect(await eventually { model.phase == .live && model.stage?.picture.width == 320 })
    let stage = try #require(model.stage)
    stage.screen.layer?.contents = NSBitmapImageRep(data: pretendScreen())?.cgImage // what the video layer shows can't be photographed
    stage.screen.layer?.contentsGravity = .resizeAspect
    stage.pictureChanged(CGSize(width: 360, height: 800))
    let drawing = model.drawing
    func draw(_ tool: Annotations.Tool, _ ink: Annotations.Ink, _ width: Annotations.Width, _ points: [(Double, Double)]) {
        (drawing.tool, drawing.ink, drawing.width) = (tool, ink, width)
        drawing.begin(at: CGPoint(x: points[0].0, y: points[0].1))
        for point in points.dropFirst() { drawing.extend(to: CGPoint(x: point.0, y: point.1)) }
        drawing.end()
    }
    draw(.highlighter, .yellow, .medium, [(0.07, 0.165), (0.4, 0.165), (0.8, 0.165)])
    draw(.arrow, .red, .medium, [(0.75, 0.42), (0.52, 0.31)])
    draw(.pen, .blue, .thin, (0...40).map { let a = Double($0) / 40 * 2 * .pi; return (0.28 + 0.24 * cos(a), 0.36 + 0.02 * sin(a)) })

    func save(_ name: String, _ size: NSSize, titled: Bool = true) async throws {
        let window = PresentationWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: titled ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.borderless],
                                        backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = CapturePicture.look
        window.backgroundColor = model.background
        window.contentView = stage
        window.setContentSize(size)
        window.orderBack(nil)
        model.showControls()
        for _ in 0..<3 {
            stage.needsLayout = true
            stage.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
        }
        try savePicture(of: window, to: folder.appendingPathComponent("present-\(name).png"))
        window.contentView = NSView()
        window.close()
    }
    let size = NSSize(width: 705, height: 860)
    try await save("pen", size)
    model.run(.touch)
    try await save("touch", size)
    try await save("small", NSSize(width: 470, height: 480))
    model.card = .privacy
    try await save("privacy", size)
    model.card = .options
    try await save("options", size)
    model.card = .keys
    try await save("keys", size)
    model.card = nil
    model.background = Presentation.backgrounds[3].color
    drawing.tool = .highlighter
    model.showControls()
    try await save("display", NSSize(width: 1440, height: 900), titled: false)
    drawing.tool = nil
    bench.breakOff()
    #expect(await eventually { if case .lost = model.phase { true } else { false } })
    try await save("lost", size)
}
