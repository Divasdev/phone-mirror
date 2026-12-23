import SwiftUI

/// "Present": the phone's screen in a clean window of the app's own, or filling a display, with drawing tools,
/// a mark where the mouse touches and nothing else around it.
///
/// The picture comes over a line of its own (PhoneLink.swift), so the mirror window, a running recording and the
/// app windows carry on. The mirror is only hidden, as ⌘H does it, and shown again at the end. No setting of the
/// phone or the app is changed for the presentation, so there is nothing that could stay changed.
@MainActor
final class Presentation: ObservableObject {
    enum Phase: Equatable {
        case off, connecting, live
        /// The connection dropped and is being looked for again.
        case reconnecting
        case lost(String)
    }
    enum Card { case options, privacy, keys }

    /// What a presentation needs to know about the phone. It stays with this phone until it ends.
    struct Phone {
        let name: String
        let video: PhoneLink.Video
        let makeLink: (PhoneLink.Options) -> PhoneLink
        /// Waits until this phone is there again. False: it didn't come back.
        let waitForPhone: () async -> Bool
    }

    @Published private(set) var phase = Phase.off {
        didSet { if (oldValue == .off) != (phase == .off) { onPresenting() } }
    }
    @Published var card: Card? { didSet { showControls() } }
    /// The Mac's keyboard writes on the phone. Off: single keys choose the tools.
    @Published var isTyping = false
    @Published private(set) var isFullScreen = false
    @Published private(set) var controlsShown = true
    @Published private(set) var phoneName = ""
    let drawing = Annotations()

    // MARK: Settings

    @Published var background: NSColor { didSet { defaults.set(Self.hex(background), forKey: "presentationBackground"); stage?.style() } }
    @Published var showsFrame: Bool { didSet { defaults.set(showsFrame, forKey: "presentationFrame"); stage?.style() } }
    @Published var showsTouches: Bool { didSet { defaults.set(showsTouches, forKey: "presentationTouches"); stage?.style() } }
    @Published var highlightsPointer: Bool { didSet { defaults.set(highlightsPointer, forKey: "presentationPointer"); stage?.style() } }
    @Published var hidesMirror: Bool {
        didSet {
            defaults.set(hidesMirror, forKey: "presentationHidesMirror")
            if isPresenting { hidesMirror ? hideMirror() : unhideMirror() }
        }
    }

    // MARK: The rest of the app

    /// Started or ended: the toolbar, alerts and so on follow.
    var onPresenting: () -> Void = {}
    /// The mirror's process, if it is running. The tests put in their own ways of hiding.
    var mirror: () -> pid_t? = { nil }
    var hide: (pid_t) -> Bool = { pid in
        guard let app = NSRunningApplication(processIdentifier: pid), app.isFinishedLaunching else { return false }
        return app.isHidden || app.hide()
    }
    var unhide: (pid_t) -> Void = { _ = NSRunningApplication(processIdentifier: $0)?.unhide() }
    var showsWindows = true

    private let defaults: UserDefaults
    private var phone: Phone?
    private(set) var link: PhoneLink?
    private(set) var stage: PresentationStage?
    private var window: PresentationWindow?
    private var cover: PresentationWindow?
    private var connecting: Task<Void, Never>?
    private var hiding: Task<Void, Never>?
    private var hidden: pid_t?
    private var idle: Task<Void, Never>?
    private var lastMove = Date.distantPast
    private var activity: NSObjectProtocol?
    private var screens: NSObjectProtocol?
    private var retries = 0
    /// An error of the rest of the app that came up meanwhile. It is shown at the end, not to the audience.
    private var held: FriendlyError?
    var showHeld: (FriendlyError) -> Void = { $0.present() }

    static let mostRetries = 3
    var isPresenting: Bool { phase != .off }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        background = defaults.string(forKey: "presentationBackground").flatMap(Self.color) ?? Self.backgrounds[0].color
        showsFrame = defaults.object(forKey: "presentationFrame") as? Bool ?? true
        showsTouches = defaults.object(forKey: "presentationTouches") as? Bool ?? true
        highlightsPointer = defaults.bool(forKey: "presentationPointer")
        hidesMirror = defaults.object(forKey: "presentationHidesMirror") as? Bool ?? true
    }

    static let backgrounds: [(name: String, color: NSColor)] = [
        ("Dark", NSColor(srgbRed: 0.07, green: 0.075, blue: 0.09, alpha: 1)), ("Black", NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)),
        ("White", NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)), ("Light", NSColor(srgbRed: 0.91, green: 0.92, blue: 0.94, alpha: 1)),
        ("Blue", NSColor(srgbRed: 0.1, green: 0.22, blue: 0.45, alpha: 1)), ("Green screen", NSColor(srgbRed: 0, green: 0.69, blue: 0.25, alpha: 1)),
    ]

    nonisolated static func hex(_ color: NSColor) -> String {
        let color = color.usingColorSpace(.sRGB) ?? .black
        return [color.redComponent, color.greenComponent, color.blueComponent].map { String(format: "%02x", Int((min(max($0, 0), 1) * 255).rounded())) }.joined()
    }
    nonisolated static func color(_ hex: String) -> NSColor? {
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    /// As sharp as the connection allows. The numbers are those of the mirror (StreamSettings.swift).
    nonisolated static func video(usb: Bool, quality: ConnectionQuality?) -> PhoneLink.Video {
        if usb { return .init(maxSize: 1920, bitRate: 12_000_000) }
        if quality?.rating == .poor { return .init(maxSize: 1024, bitRate: 2_000_000) }
        return quality?.isFastWiFi == true ? .init(maxSize: 1600, bitRate: 8_000_000) : .init(maxSize: 1280, bitRate: 4_000_000)
    }

    // MARK: Start and end

    func start(_ phone: Phone) {
        guard phase == .off else { return }
        self.phone = phone
        phoneName = phone.name
        retries = 0
        isTyping = false
        let stage = PresentationStage(self)
        self.stage = stage
        phase = .connecting
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Presenting the phone’s screen")
        screens = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        showWindow()
        if hidesMirror { hideMirror() }
        // What an audience might see is explained the first time.
        card = defaults.bool(forKey: "presentationExplained") ? nil : .privacy
        defaults.set(true, forKey: "presentationExplained")
        showControls()
        connect()
    }

    /// Ends it from every state, also in the middle of connecting.
    func end() {
        guard phase != .off else { return }
        card = nil
        connecting?.cancel()
        connecting = nil
        idle?.cancel()
        idle = nil
        link?.close()
        link = nil
        phone = nil
        isTyping = false
        drawing.forget()
        for window in [cover, window].compactMap({ $0 }) {
            window.onEvent = { _ in false }
            window.delegate = nil
            window.contentView = NSView()
            window.close()
        }
        cover = nil
        window = nil
        stage = nil
        isFullScreen = false
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        if let screens { NotificationCenter.default.removeObserver(screens) }
        screens = nil
        unhideMirror()
        phase = .off
        if let held {
            self.held = nil
            showHeld(held)
        }
    }

    /// Keeps an error of the rest of the app back until the presentation is over. False when there is none.
    func holds(_ error: FriendlyError) -> Bool {
        guard isPresenting else { return false }
        held = error
        return true
    }
    func forgetHeld() { held = nil }

    // MARK: The connection

    private func connect() {
        guard let phone, let stage else { return }
        let link = phone.makeLink(PhoneLink.Options(video: phone.video, control: true, wake: true, keepActive: true))
        self.link = link
        stage.show(link)
        link.onEnd = { [weak self, weak link] problem in
            guard let self, let link, self.link === link else { return }
            lost(problem)
        }
        connecting = Task {
            do {
                try await link.open()
                guard self.link === link, isPresenting else { return link.close() }
                phase = .live
                Announcement.say("Presenting \(phoneName)")
                // It has to last a while before the next interruption counts as a new one.
                try? await Task.sleep(for: .seconds(10))
                if self.link === link, !Task.isCancelled { retries = 0 }
            } catch {
                guard self.link === link else { return }
                lost(error as? PhoneLink.Problem ?? .lost(""))
            }
        }
    }

    private func lost(_ problem: PhoneLink.Problem) {
        link = nil
        isTyping = false
        guard retries < Self.mostRetries, problem != .refused, problem != .noServer else { return giveUp() }
        retries += 1
        phase = .reconnecting
        connecting?.cancel()
        connecting = Task {
            guard let phone else { return }
            let isBack = await phone.waitForPhone()
            guard !Task.isCancelled, isPresenting else { return }
            if isBack { connect() } else { giveUp() }
        }
    }

    private func giveUp() {
        phase = .lost("Check the cable or Wi-Fi, and unlock the phone.")
        showControls()
        Announcement.say("The connection to the phone was lost")
    }

    func tryAgain() {
        guard case .lost = phase else { return }
        retries = 0
        phase = .connecting
        connect()
    }

    /// The phone's own panel, so the person can switch its Do Not Disturb on themselves.
    func openQuickSettings() { link?.send(.openQuickSettings) }

    // MARK: The mirror

    /// Hides the mirror window like ⌘H. It keeps running (and recording). A mirror that has only just started
    /// needs a moment before it can be hidden.
    func hideMirror() {
        guard isPresenting, hidesMirror else { return }
        hiding?.cancel()
        hiding = Task {
            for _ in 0..<40 {
                guard !Task.isCancelled, isPresenting, let pid = mirror() else { return }
                if hide(pid) {
                    hidden = pid
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// Only shows again what was hidden here.
    private func unhideMirror() {
        hiding?.cancel()
        hiding = nil
        if let hidden, mirror() == hidden { unhide(hidden) }
        hidden = nil
    }

    // MARK: Windows

    private func showWindow() {
        guard let stage else { return }
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let height = min(860, screen.height * 0.86)
        let window = PresentationWindow(contentRect: NSRect(x: 0, y: 0, width: height * 0.82, height: height),
                                        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Presentation"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentMinSize = NSSize(width: 470, height: 480)
        window.collectionBehavior = .fullScreenNone // full screen is the app's own, on the display that was chosen
        prepare(window)
        window.contentView = stage
        window.center()
        self.window = window
        order(window)
    }

    private func prepare(_ window: PresentationWindow) {
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.animationBehavior = .none
        window.backgroundColor = background
        window.delegate = stage
        window.onEvent = { [weak self] in self?.handle($0) ?? false }
    }

    private func order(_ window: NSWindow) {
        guard showsWindows else { return }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if let stage { window.makeFirstResponder(stage.screen) }
    }

    /// The displays to choose from.
    var displays: [(id: UInt32, name: String)] {
        NSScreen.screens.map { ($0.displayID, $0.localizedName) }
    }
    private(set) var displayID: UInt32?

    /// Fills this display; nil goes back to the window.
    func fill(_ display: UInt32?) {
        guard isPresenting, let stage else { return }
        cover?.contentView = NSView()
        if let old = cover { old.delegate = nil; old.close() }
        cover = nil
        guard let display, let screen = NSScreen.screens.first(where: { $0.displayID == display }) else {
            displayID = nil
            isFullScreen = false
            window?.contentView = stage
            if let window { order(window) }
            return
        }
        let cover = PresentationWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        cover.title = "Presentation"
        cover.level = PresentationWindow.above
        cover.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        prepare(cover)
        window?.contentView = NSView()
        window?.orderOut(nil)
        cover.contentView = stage
        cover.setFrame(screen.frame, display: false)
        self.cover = cover
        displayID = display
        isFullScreen = true
        order(cover)
        showControls()
    }

    /// F: the display the window is on now, and back.
    func toggleFullScreen() {
        fill(isFullScreen ? nil : (window?.screen ?? NSScreen.main)?.displayID)
    }

    /// Another window of the app is about to open: it must not open underneath.
    func leaveFullScreen() { if isFullScreen { fill(nil) } }

    /// A display was unplugged or changed its size.
    private func screensChanged() {
        guard isFullScreen, let cover else { return objectWillChange.send() }
        if let screen = NSScreen.screens.first(where: { $0.displayID == displayID }) { cover.setFrame(screen.frame, display: true) } else { fill(nil) }
    }

    // MARK: Controls that get out of the way

    /// Any movement of the mouse brings them back; after a while without one they go again.
    func showControls() {
        lastMove = Date()
        if !controlsShown { controlsShown = true }
        stage?.updateControls()
        guard idle == nil, isPresenting else { return }
        idle = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let left = Self.idleTime - Date().timeIntervalSince(self.lastMove)
                if left <= 0 {
                    if self.mayHideControls {
                        self.controlsShown = false
                        self.stage?.updateControls()
                        if self.isFullScreen { NSCursor.setHiddenUntilMouseMoves(true) }
                        self.idle = nil
                        return
                    }
                    self.lastMove = Date()
                }
                try? await Task.sleep(for: .seconds(max(0.1, left)))
            }
        }
    }
    static let idleTime: TimeInterval = 3

    private var mayHideControls: Bool {
        phase == .live && card == nil && stage?.isPointerOnControls != true && !NSWorkspace.shared.isVoiceOverEnabled && stage?.keyboardIsOnControls != true
    }

    // MARK: Keys

    /// What a single key does.
    enum Command: Equatable {
        case tool(Annotations.Tool), touch, ink(Annotations.Ink), width(Annotations.Width), undo, clear, fullScreen, typing, options, keys, leave
    }

    nonisolated static func command(_ key: String) -> Command? {
        switch key {
        case "p": return .tool(.pen)
        case "h": return .tool(.highlighter)
        case "a": return .tool(.arrow)
        case "e": return .tool(.eraser)
        case "t": return .touch
        case "z": return .undo
        case "c": return .clear
        case "f": return .fullScreen
        case "k": return .typing
        case "o": return .options
        case "?", "/": return .keys
        case "[": return .width(.thin)
        case "\\": return .width(.medium)
        case "]": return .width(.thick)
        case "\u{1b}": return .leave
        default: return Int(key).flatMap { (1...6).contains($0) ? .ink(Annotations.Ink.allCases[$0 - 1]) : nil }
        }
    }

    /// The letter on the key. On a keyboard without Latin letters, the one an English keyboard has there.
    nonisolated static func letter(_ event: NSEvent) -> String {
        let typed = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if typed.count == 1, typed.first?.isASCII == true { return typed }
        return [0: "a", 14: "e", 4: "h", 35: "p", 17: "t", 6: "z", 8: "c", 3: "f", 40: "k", 31: "o"][event.keyCode] ?? typed
    }

    func run(_ command: Command) {
        switch command {
        case .tool(let tool):   drawing.tool = drawing.tool == tool ? nil : tool
        case .touch:            drawing.tool = nil
        case .ink(let ink):     drawing.ink = ink
        case .width(let width): drawing.width = width
        case .undo:             drawing.undo()
        case .clear:            drawing.clear()
        case .fullScreen:       toggleFullScreen()
        case .typing:
            guard phase == .live else { return }
            isTyping.toggle()
            if isTyping { drawing.tool = nil; stage?.focusPhone() }
        case .options:          card = card == .options ? nil : .options
        case .keys:             card = card == .keys ? nil : .keys
        case .leave:
            // One step back at a time.
            if isTyping { isTyping = false }
            else if card != nil { card = nil }
            else if drawing.tool != nil { drawing.tool = nil }
            else { end() }
        }
        stage?.toolChanged()
        showControls()
    }

    /// Every event of the presentation's windows comes by here first. True: it is dealt with.
    func handle(_ event: NSEvent) -> Bool {
        switch event.type {
        case .mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp:
            stage?.follow(event)
            if event.type != .leftMouseUp { showControls() }
            return false
        case .keyDown:
            let flags = event.modifierFlags.intersection([.command, .control, .option])
            if flags == .command {
                switch Self.letter(event) {
                case "z": run(.undo)
                case "w": end()
                case "f": run(.fullScreen)
                default:  return false
                }
                return true
            }
            guard flags.isEmpty else { return false }
            let letter = Self.letter(event)
            if letter == "\u{1b}" {
                run(.leave)
                return true
            }
            if isTyping {
                stage?.focusPhone()
                return false // goes on to the phone's picture, and from there to the phone
            }
            if let command = Self.command(letter) {
                if !event.isARepeat { run(command) }
                return true
            }
            // Other keys only mean something for a button that was reached with Tab. They never reach the phone.
            return stage?.keyboardIsOnControls != true && letter != "\t"
        case .keyUp:
            return !isTyping && stage?.keyboardIsOnControls != true
        default:
            return false
        }
    }
}

extension NSScreen {
    var displayID: UInt32 { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
}

/// The window of a presentation, with a title bar or filling a display.
final class PresentationWindow: NSWindow {
    /// Over the menu bar and the Dock.
    static let above = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
    var onEvent: (NSEvent) -> Bool = { _ in false }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func sendEvent(_ event: NSEvent) { if !onEvent(event) { super.sendEvent(event) } }
    /// Keys with ⌘ are asked here first.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        event.type == .keyDown && event.modifierFlags.contains(.command) && onEvent(event) || super.performKeyEquivalent(with: event)
    }

    /// Filling a display, it makes room when the person goes on to another app on that same display. On a
    /// second display it stays, so the audience never sees the menu bar.
    override func resignKey() {
        super.resignKey()
        if level == Self.above, frame.contains(NSEvent.mouseLocation) { level = .normal }
    }
    override func becomeKey() {
        super.becomeKey()
        if styleMask == .borderless { level = Self.above }
    }
}
