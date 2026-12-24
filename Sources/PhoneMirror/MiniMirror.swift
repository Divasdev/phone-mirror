import AppKit
import Combine
import SwiftUI

/// Mini Mirror: the phone's screen in a small window that floats in a corner, like picture in picture.
///
/// scrcpy's mirror window belongs to another program and can't be made small, kept in shape or given buttons. So this
/// is a window of the app's own with a line of its own to the phone (PhoneLink.swift): small, at 2 Mbit/s. The
/// mirror carries on untouched and is only hidden meanwhile, so going back to it takes no time. Without a mirror,
/// Mini Mirror works on its own.
///
/// Clicks in the picture are taps on the phone, all of them, also a double click. That is why everything else has a
/// place of its own: a strip next to the picture, never over it, that shows up when the pointer comes near. It is this
/// window's title bar: it has the buttons, moves the window, and a double click on it brings the big mirror back.
@MainActor
final class MiniMirror: NSObject, ObservableObject, NSWindowDelegate {
    enum Phase: Equatable {
        case connecting, live
        /// The picture has stopped and comes back by itself.
        case waiting
        case startingMirror
        /// It doesn't come back by itself.
        case lost(String)
    }

    @Published private(set) var phase = Phase.connecting { didSet { content?.message.isHidden = phase == .live } }
    @Published private(set) var isStripShown = false
    @Published private(set) var isOpen = false
    /// The Pocket switch, the same as in the panel.
    @Published private(set) var pocket = false
    private var pocketWatch: AnyCancellable?
    @Published var isOnTop: Bool {
        didSet {
            defaults.set(isOnTop, forKey: "miniMirrorOnTop")
            applyLevel()
        }
    }
    /// The mirror is running, and out of sight because of this window.
    private(set) var hidesMirror = false

    private let defaults: UserDefaults
    /// Something changed that the panel or the toolbar shows.
    var onChange: () -> Void = {}
    /// Tests use other ones: no window in front of the person's screen, nobody's program hidden.
    var mirrorWindow = MirrorWindow()
    var showsPanel = true
    var isStill: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// What is free on every display, without the menu bar and the Dock.
    var displays: () -> [CGRect] = { NSScreen.screens.map(\.visibleFrame) }
    var arrangement: () -> String = { MiniPlace.arrangement(NSScreen.screens.map(\.frame)) }
    /// Looked for when it is needed: that runs scrcpy once, and the start of the app doesn't wait for it.
    lazy var server = PhoneLink.Server.found

    private weak var state: AppState?
    private(set) var link: PhoneLink?
    private(set) var serial = ""
    private(set) var withMirror = false
    private var openedAt = Date.distantPast
    private var work: Task<Void, Never>?
    private var hiding: Task<Void, Never>?
    private var hiddenProcess: pid_t?
    private var tries = 0, wasLive = false, liveSince: Date?, isAsleep = false
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    private(set) var panel: MiniPanel?
    private var content: MiniContent?
    private(set) var place = MiniPlace()
    private var spring: MiniSpring?
    private var ticker: CADisplayLink?, lastTick: CFTimeInterval = 0
    private var drag: (offset: CGVector, start: CGPoint, way: MiniThrow)?
    private var isNear = false
    private var resizeStart = CGSize.zero

    static let strip: CGFloat = 34

    init(defaults: UserDefaults) {
        self.defaults = defaults
        isOnTop = defaults.object(forKey: "miniMirrorOnTop") as? Bool ?? true
    }

    // MARK: Opening and closing

    /// The button and the shortcut: opens it, or goes back to how it was before.
    func toggle(_ state: AppState) {
        guard isOpen else { return open(state) }
        if withMirror { backToMirror() } else { close() }
    }

    func open(_ state: AppState) {
        guard !isOpen else { return }
        self.state = state
        isOpen = true
        openedAt = Date()
        (tries, wasLive, liveSince, isAsleep) = (0, false, nil, false)
        withMirror = state.isMirroring
        pocketWatch = state.$pocketMode.sink { [weak self] in self?.pocket = $0 }
        phase = .connecting
        work = Task {
            // Which phone it is, is decided once, here.
            if !withMirror { await state.refresh() }
            guard isOpen, !Task.isCancelled else { return }
            guard let phone = state.currentPhone, phone.isReady else {
                close()
                return state.show(state.devices.contains { $0.state == "unauthorized" } ? .unauthorized() : .phoneNotFound())
            }
            serial = phone.serial
            makePanel()
            watchTheMac()
            onChange()
            if !withMirror { state.usage.record(.mirrored) }
            connect()
        }
    }

    /// The cross and ⌘W. A mirror that is only out of sight because of this window must not go on unseen: it is
    /// stopped, or brought back when it is recording.
    func closeByPerson() {
        guard let state, hidesMirror, state.isMirroring else { return close() }
        if state.recordingActive { return backToMirror() }
        hidesMirror = false
        hiddenProcess = nil
        close()
        state.stopMirroring()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        work?.cancel()
        hiding?.cancel()
        stopMoving()
        link?.close()
        link = nil
        pocketWatch = nil
        if !withMirror, state?.isMirroring != true { state?.endPocketMode() } // a phone in Pocket mode locks itself now
        if hidesMirror, let hiddenProcess { mirrorWindow.show(hiddenProcess) }
        (hidesMirror, hiddenProcess) = (false, nil)
        observers.forEach { $0.removeObserver($1) }
        observers = []
        panel?.delegate = nil
        panel?.orderOut(nil)
        (panel, content) = (nil, nil)
        (isStripShown, isNear, drag) = (false, false, nil)
        if wasLive, !withMirror, Date().timeIntervalSince(openedAt) >= 30 { state?.somethingWorked() }
        onChange()
    }

    /// The app is quitting; it stops the mirror itself.
    func quit() {
        hidesMirror = false
        openedAt = Date()
        close()
    }

    /// Back to the big mirror. If there was none, it is started, on the same phone.
    func backToMirror() {
        guard let state, isOpen, phase != .startingMirror else { return }
        if withMirror, state.isMirroring, let process = state.scrcpy.processID {
            (hidesMirror, hiddenProcess) = (false, nil)
            hiding?.cancel()
            mirrorWindow.show(process)
            return close()
        }
        work?.cancel()
        phase = .startingMirror
        link?.close()
        link = nil
        work = Task {
            if let phone = state.devices.first(where: { $0.serial == serial }) { state.choosePhone(phone) }
            state.mirror()
            for _ in 0..<120 {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                if let process = state.scrcpy.processID, state.isMirroring, mirrorWindow.isOnScreen(process) { return close() }
                if !state.isMirroring, !state.isBusy { return close() } // it didn't start, and the app has said why
            }
            close()
        }
    }

    // MARK: The picture

    func tryAgain() {
        tries = 0
        connect()
    }

    private func connect() {
        guard isOpen, !isAsleep, let state, let adb = state.adb, let content else { return }
        work?.cancel()
        link?.close()
        phase = .connecting
        updateStrip()
        let dark = pocket && !withMirror
        let link = PhoneLink(adb: adb, serial: serial, options: .init(video: .init(maxSize: 1024, bitRate: 2_000_000, maxFPS: 30),
                                                                     control: true, wake: !withMirror), server: server)
        self.link = link
        content.screen.show(link)
        link.onTypedPaste = { [weak state] text in MainActor.assumeIsolated { state?.share.clipboard.expectEcho(text) } }
        let draw = link.onFrame, first = FirstOnly()
        // Weakly: a link that held itself would stay in memory for good, with its picture.
        link.onFrame = { [weak self, weak link] frame in
            draw?(frame)
            if first.take() { DispatchQueue.main.async { MainActor.assumeIsolated { if let link { self?.pictureArrived(link) } } } }
        }
        link.onEnd = { [weak self, weak link] problem in MainActor.assumeIsolated { if let link { self?.ended(link, problem) } } }
        work = Task {
            do {
                if dark, let problem = await state.enterPocketMode(serial) { state.show(problem) } // dark first, then the picture
                guard !Task.isCancelled, self.link === link else { return }
                try await link.open()
                try await Task.sleep(for: .seconds(10))
                if self.link === link, phase == .connecting { ended(link, .noPicture("")) }
            } catch let problem as PhoneLink.Problem { ended(link, problem) } catch {}
        }
    }

    private func pictureArrived(_ link: PhoneLink) {
        guard isOpen, self.link === link else { return }
        (phase, wasLive, liveSince) = (.live, true, Date())
        updateStrip()
        if withMirror { hideMirror() }
    }

    /// The line to the phone has ended by itself or didn't open.
    private func ended(_ link: PhoneLink, _ problem: PhoneLink.Problem) {
        guard isOpen, self.link === link, let state, let adb = state.adb else { return }
        link.close()
        self.link = nil
        guard !isAsleep, phase != .startingMirror else { return }
        if withMirror, !state.isMirroring { return mirrorHasGone() }
        // A phone that can't make a second video hangs up before the first picture. That isn't a bad cable.
        var problem = problem
        if !wasLive, case .lost(let text) = problem { problem = .noPicture(text) }
        // It worked for a while: start counting again. Not when it breaks right away every time.
        if let liveSince, Date().timeIntervalSince(liveSince) > 5 { tries = 0 }
        liveSince = nil
        guard tries < (wasLive ? 3 : 1) else {
            return gaveUp(Self.words(problem, isConnected: state.devices.contains { $0.serial == serial && $0.isReady }, withMirror: withMirror))
        }
        tries += 1
        phase = .waiting
        updateStrip()
        work?.cancel()
        work = Task {
            // Only this phone, and not for ever. Next to a mirror, the mirror does the reconnecting.
            let waits = !withMirror && wasLive && state.autoReconnect ? Reconnect.waits : [1, 2]
            let phone = await Reconnect.waitForPhone(serial, adb: adb, waits: waits) { _ in }
            guard !Task.isCancelled, isOpen else { return }
            if phone != nil { return connect() }
            gaveUp("Your phone isn’t connected.")
        }
    }

    private func gaveUp(_ words: String) {
        phase = .lost(words)
        Announcement.say(words)
        if !withMirror { state?.endPocketMode() }
        updateStrip()
    }

    /// The phone, when this window is the only one that shows it. Pocket mode follows it then.
    var phoneOnItsOwn: String? {
        guard isOpen, !withMirror, !isAsleep, phase != .startingMirror, !serial.isEmpty else { return nil }
        if case .lost = phase { return nil }
        return serial
    }

    static func words(_ problem: PhoneLink.Problem, isConnected: Bool, withMirror: Bool) -> String {
        if case .noServer = problem { return "A part of Phone Mirror is missing. Please download it again." }
        guard isConnected else { return "Your phone isn’t connected." }
        if case .lost = problem { return "The connection to your phone was lost." }
        return "Your phone didn’t send a picture." + (withMirror ? " Some phones can’t send two at once." : "")
    }

    // MARK: The big mirror

    /// Called whenever the mirror has started or ended, also in the middle of a restart.
    func mirrorChanged(_ state: AppState) {
        guard isOpen, phase != .startingMirror, panel != nil else { return }
        guard withMirror else {
            if state.isMirroring { // started from the panel: that is the window they want now
                work?.cancel()
                work = Task { await closeWhenMirrorIsUp(state) }
            }
            return
        }
        if state.isMirroring {
            if link?.isOpen == true { hideMirror() } else { tryAgain() }
        } else { mirrorHasGone() }
    }

    private func closeWhenMirrorIsUp(_ state: AppState) async {
        for _ in 0..<60 {
            if let process = state.scrcpy.processID, mirrorWindow.isOnScreen(process) { break }
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
        }
        close()
    }

    /// The mirror restarts or reconnects: wait for it. It was stopped: close this window too.
    private func mirrorHasGone() {
        guard let state else { return close() }
        (hidesMirror, hiddenProcess) = (false, nil)
        hiding?.cancel()
        if phase != .live || link?.isOpen != true { // start over when the mirror is back
            link?.close()
            link = nil
            phase = .waiting
        }
        updateStrip()
        onChange()
        work?.cancel()
        work = Task {
            var quiet = 0
            while !Task.isCancelled, isOpen, !state.isMirroring {
                quiet = state.isBusy || state.reconnecting != nil || state.reconnectTask != nil ? 0 : quiet + 1
                if quiet >= 5 { return close() }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func hideMirror() {
        guard let state, let process = state.scrcpy.processID, hiddenProcess != process else { return }
        hiding?.cancel()
        hiding = Task {
            guard await mirrorWindow.hide(process), !Task.isCancelled, isOpen, state.scrcpy.processID == process else { return }
            (hidesMirror, hiddenProcess) = (true, process)
            onChange()
        }
    }

    func togglePocket() {
        state?.pocketMode.toggle() // at once, here and in the mirror (PocketMode.swift)
    }

    // MARK: The Mac around it

    private func watchTheMac() {
        func watch(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor (MiniMirror, Notification) -> Void) {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { if let self { action(self, note) } }
            }))
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] { watch(workspace, name) { mini, _ in mini.sleep() } }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] { watch(workspace, name) { mini, _ in mini.wake() } }
        // The person clicked the mirror in the Dock: they want it back.
        for name in [NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didActivateApplicationNotification] {
            watch(workspace, name) { mini, note in
                let program = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if let process = mini.hiddenProcess, mini.hidesMirror, program?.processIdentifier == process, program?.isHidden == false { mini.backToMirror() }
            }
        }
        watch(.default, NSApplication.didChangeScreenParametersNotification) { mini, _ in mini.settle(from: mini.savedPlace) }
    }

    /// Nobody looks at a sleeping Mac, and the phone needn't send a picture.
    func sleep() {
        guard isOpen, !isAsleep, phase != .startingMirror else { return }
        isAsleep = true
        work?.cancel()
        link?.close()
        link = nil
        phase = .waiting
        if !withMirror { state?.endPocketMode() }
    }

    func wake() {
        guard isOpen, isAsleep else { return }
        work?.cancel()
        work = Task {
            try? await Task.sleep(for: .seconds(1.5)) // Wi-Fi and USB need a moment
            guard !Task.isCancelled, isOpen else { return }
            isAsleep = false
            tries = 0
            if withMirror, state?.isMirroring == false { mirrorHasGone() } else { connect() }
        }
    }

    // MARK: The window

    private func makePanel() {
        let panel = MiniPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        panel.title = "Mini Mirror"
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.mini = self
        let content = MiniContent(mini: self)
        panel.contentView = content
        content.screen.onSize = { [weak self] _ in self?.settle(from: nil) }
        self.panel = panel
        self.content = content
        applyLevel()
        settle(from: savedPlace)
        updateStrip()
        if showsPanel { panel.orderFrontRegardless() }
    }

    private func applyLevel() {
        panel?.level = isOnTop ? .floating : .normal
        // On top means everywhere: on every Space, and next to an app that fills the screen.
        panel?.collectionBehavior = isOnTop ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.managed]
    }

    private var savedPlace: MiniPlace { .saved(defaults, arrangement: arrangement(), screens: displays().count) }
    private var picture: CGSize { content?.screen.pictureSize ?? .zero }
    /// Where the picture is on the screen, without the strip.
    private var pictureFrame: CGRect {
        guard let panel, let content else { return .zero }
        var frame = panel.frame
        frame.size.height -= Self.strip
        if !content.stripIsAbove { frame.origin.y += Self.strip }
        return frame
    }
    private func windowFrame(_ picture: CGRect) -> CGRect {
        CGRect(x: picture.minX, y: picture.minY - (content?.stripIsAbove == true ? 0 : Self.strip), width: picture.width, height: picture.height + Self.strip)
    }

    /// Puts the window at its place without any motion: at the start, when the phone turns, when displays change.
    private func settle(from saved: MiniPlace?) {
        guard let panel, let content, drag == nil else { return }
        if let saved { place = saved }
        let all = displays()
        guard let screen = all.indices.contains(place.screen) ? all[place.screen] : all.first else { return }
        stopMoving()
        let length = MiniPlace.allowed(place.length, picture: picture, on: screen, strip: Self.strip)
        content.stripIsAbove = !place.corner.isTop
        panel.setFrame(windowFrame(MiniPlace.frame(MiniPlace.size(length, picture: picture), in: place.corner, of: screen)), display: true)
        panel.invalidateShadow()
    }

    /// To its corner, with a spring that takes over whatever speed the window has.
    private func fly(velocity: CGVector) {
        guard let panel, let content else { return }
        let all = displays()
        guard let screen = all.indices.contains(place.screen) ? all[place.screen] : all.first else { return }
        // Next to the top of the screen the strip is under the picture, so that the picture itself sits in the corner.
        // The phone may have been turned during the drag, and the other display may be smaller.
        var now = pictureFrame
        let size = MiniPlace.size(MiniPlace.allowed(place.length, picture: picture, on: screen, strip: Self.strip), picture: picture)
        now = CGRect(x: now.midX - size.width / 2, y: now.midY - size.height / 2, width: size.width, height: size.height)
        content.stripIsAbove = !place.corner.isTop
        if panel.frame != windowFrame(now) { panel.setFrame(windowFrame(now), display: true) }
        let goal = windowFrame(MiniPlace.frame(now.size, in: place.corner, of: screen)).origin
        guard !isStill(), let view = panel.contentView else {
            panel.setFrameOrigin(goal)
            return
        }
        spring = MiniSpring(position: panel.frame.origin, velocity: velocity, goal: goal)
        guard ticker == nil else { return }
        lastTick = CACurrentMediaTime()
        let ticker = view.displayLink(target: self, selector: #selector(tick))
        ticker.add(to: .main, forMode: .common)
        self.ticker = ticker
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        move(by: now - lastTick)
        lastTick = now
    }

    func move(by seconds: Double) {
        guard var spring, let panel else { return stopMoving() }
        spring.step(seconds)
        self.spring = spring
        panel.setFrameOrigin(spring.isAtRest ? spring.goal : spring.position)
        if spring.isAtRest { stopMoving() }
    }

    private func stopMoving() {
        ticker?.invalidate()
        (ticker, spring) = (nil, nil)
    }
    var isMoving: Bool { spring != nil }

    // The strip is held, moved and let go.

    func grab(at point: CGPoint, time: TimeInterval) {
        guard let panel else { return }
        stopMoving() // caught in flight
        drag = (CGVector(dx: point.x - panel.frame.minX, dy: point.y - panel.frame.minY), point, MiniThrow())
        drag?.way.add(point, at: time)
    }

    func drag(to point: CGPoint, time: TimeInterval) {
        guard let drag, let panel else { return }
        self.drag?.way.add(point, at: time)
        panel.setFrameOrigin(CGPoint(x: point.x - drag.offset.dx, y: point.y - drag.offset.dy))
    }

    func letGo(at point: CGPoint, time: TimeInterval, clicks: Int) {
        guard let drag else { return }
        self.drag = nil
        let moved = hypot(point.x - drag.start.x, point.y - drag.start.y)
        if moved < 3, clicks == 2 { return backToMirror() }
        let velocity = moved < 3 ? .zero : drag.way.velocity(at: time)
        if moved >= 3 {
            (place.screen, place.corner) = MiniPlace.heading(pictureFrame, velocity: velocity, screens: displays(), pointer: point)
            place.save(defaults, arrangement: arrangement())
        }
        fly(velocity: velocity)
        updateStrip()
    }

    /// With the keyboard: ⌘ and an arrow key.
    func goTo(top: Bool? = nil, left: Bool? = nil) {
        place.corner = MiniCorner(top: top ?? place.corner.isTop, left: left ?? place.corner.isLeft)
        place.save(defaults, arrangement: arrangement())
        fly(velocity: .zero)
    }

    func resize(by factor: CGFloat) {
        let all = displays()
        guard let screen = all.indices.contains(place.screen) ? all[place.screen] : all.first else { return }
        place.length = MiniPlace.allowed(place.length * factor, picture: picture, on: screen, strip: Self.strip)
        place.save(defaults, arrangement: arrangement())
        settle(from: nil)
    }

    // At the edges, by the mouse. The shape stays the phone's.

    func windowWillResize(_ sender: NSWindow, to size: NSSize) -> NSSize {
        let screen = sender.screen?.visibleFrame ?? displays().first ?? .zero
        let shape = MiniPlace.size(1000, picture: picture)
        let byWidth = size.width * 1000 / shape.width, byHeight = (size.height - Self.strip) * 1000 / shape.height
        let isWider = abs(size.width - resizeStart.width) >= abs(size.height - resizeStart.height)
        let length = MiniPlace.allowed(isWider ? byWidth : byHeight, picture: picture, on: screen, strip: Self.strip)
        let result = MiniPlace.size(length, picture: picture)
        return NSSize(width: result.width, height: result.height + Self.strip)
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        stopMoving()
        resizeStart = panel?.frame.size ?? .zero
    }
    func windowDidEndLiveResize(_ notification: Notification) {
        place.length = max(pictureFrame.width, pictureFrame.height)
        place.save(defaults, arrangement: arrangement())
        panel?.invalidateShadow()
        fly(velocity: .zero)
    }

    // MARK: The strip

    func pointer(isNear: Bool) {
        self.isNear = isNear
        updateStrip()
    }

    /// Shown while the pointer is near, and whenever somebody could need it without a pointer.
    private func updateStrip() {
        let isShown = isNear || drag != nil || phase != .live || NSWorkspace.shared.isVoiceOverEnabled
        guard isShown != isStripShown else { return }
        withAnimation(isStill() ? nil : .easeOut(duration: 0.15)) { isStripShown = isShown }
        // The shadow follows what can be seen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.panel?.invalidateShadow() }
    }

    func press(_ key: PhoneKey) {
        link?.send(.key(key.rawValue, down: true))
        link?.send(.key(key.rawValue, down: false))
    }
}

/// True only for the first one who asks, from any thread.
private final class FirstOnly: @unchecked Sendable {
    private let lock = NSLock()
    private var isTaken = false
    func take() -> Bool { lock.withLock { defer { isTaken = true }; return !isTaken } }
}

/// Hides and shows the window of the mirror. It belongs to scrcpy, a program of its own; hiding another program needs
/// no permission.
struct MirrorWindow {
    /// Hides it. Before the window is up macOS undoes that, so it waits for it, but not for ever.
    var hide: @MainActor (pid_t) async -> Bool = { process in
        for _ in 0..<60 {
            guard let program = NSRunningApplication(processIdentifier: process), !program.isTerminated else { return false }
            if program.isHidden { return true }
            if Self.isOnScreen(process) { program.hide() }
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return false }
        }
        return false
    }
    var show: @MainActor (pid_t) -> Void = { NSRunningApplication(processIdentifier: $0)?.comeToFront() }
    var isOnScreen: @MainActor (pid_t) -> Bool = { Self.isOnScreen($0) }

    @MainActor static func isOnScreen(_ process: pid_t) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return MirrorToolbar.window(of: process, in: list) != nil
    }
}

// MARK: - Views

final class MiniPanel: NSPanel {
    weak var mini: MiniMirror?
    // Typing goes to the phone after a click in the picture. The app in front stays in front.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control]) == .command, let mini else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.specialKey {
        case .leftArrow?:  mini.goTo(left: true)
        case .rightArrow?: mini.goTo(left: false)
        case .upArrow?:    mini.goTo(top: true)
        case .downArrow?:  mini.goTo(top: false)
        case .carriageReturn?, .enter?: mini.backToMirror()
        default:
            switch event.charactersIgnoringModifiers {
            case "w":      mini.closeByPerson()
            case "+", "=": mini.resize(by: 1.15)
            case "-":      mini.resize(by: 1 / 1.15)
            default:       return super.performKeyEquivalent(with: event)
            }
        }
        return true
    }
}

/// The picture with round corners, the message over it while there is none, and the strip above or below.
final class MiniContent: NSView {
    let screen = PhoneScreenView(frame: .zero)
    /// Hidden while there is a picture, so that every click reaches it.
    let message: NSView
    private let strip: NSView
    private unowned let mini: MiniMirror
    var stripIsAbove = true { didSet { if stripIsAbove != oldValue { needsLayout = true } } }

    init(mini: MiniMirror) {
        self.mini = mini
        strip = FirstClickHost(rootView: MiniStrip(mini: mini))
        message = FirstClickHost(rootView: MiniMessage(mini: mini))
        super.init(frame: .zero)
        wantsLayer = true
        screen.layer?.backgroundColor = CGColor(gray: 0.07, alpha: 1)
        screen.layer?.cornerRadius = 12
        screen.layer?.cornerCurve = .continuous
        screen.layer?.masksToBounds = true
        for view in [screen, message, strip] { addSubview(view) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let height = MiniMirror.strip
        let picture = CGRect(x: 0, y: stripIsAbove ? 0 : height, width: bounds.width, height: max(0, bounds.height - height))
        screen.frame = picture
        message.frame = picture
        strip.frame = CGRect(x: 0, y: stripIsAbove ? picture.maxY : 0, width: bounds.width, height: height)
    }

    override func mouseEntered(with event: NSEvent) { mini.pointer(isNear: true) }
    override func mouseExited(with event: NSEvent) { mini.pointer(isNear: false) }
}

/// A click works right away, also when the window doesn't have the keyboard.
private final class FirstClickHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets() }
}

private struct MiniStrip: View {
    @ObservedObject var mini: MiniMirror
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ViewThatFits(in: .horizontal) {
            row(isWide: true)
            row(isWide: false)
        }
        .padding(.horizontal, 4).frame(maxWidth: .infinity).frame(height: 28)
        .background { MiniGrip(mini: mini) }
        .background(opaque ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.regularMaterial), in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.12), lineWidth: 0.8).allowsHitTesting(false))
        .padding(.vertical, 3)
        .opacity(mini.isStripShown ? 1 : 0)
        .accessibilityElement(children: .contain).accessibilityLabel("Mini Mirror controls")
    }

    private func row(isWide: Bool) -> some View {
        HStack(spacing: 1) {
            key("xmark", mini.hidesMirror ? "Close, and stop the mirror (⌘W)" : "Close (⌘W)", name: "Close", action: mini.closeByPerson)
            key("pip.exit", "Back to the big mirror (⌘↩, or double-click here)", name: "Big Mirror", action: mini.backToMirror)
            Capsule().fill(.secondary.opacity(0.45)).frame(width: 18, height: 4)
                .frame(minWidth: isWide ? 34 : 24, maxWidth: .infinity).allowsHitTesting(false).accessibilityHidden(true)
            key("chevron.backward", "Back", name: "Back") { mini.press(.back) }.disabled(mini.phase != .live)
            key("circle", "Home", name: "Home") { mini.press(.home) }.disabled(mini.phase != .live)
            if isWide {
                key(mini.pocket ? "moon.fill" : "moon", mini.pocket ? "Pocket mode is on: the phone’s own screen is dark" : "Pocket mode: darken the phone’s own screen",
                    name: "Pocket mode", isOn: mini.pocket, action: mini.togglePocket)
                key(mini.isOnTop ? "pin.fill" : "pin", mini.isOnTop ? "Stays above other windows" : "Keep above other windows", name: "Always on top",
                    isOn: mini.isOnTop) { mini.isOnTop.toggle() }
            } else {
                Menu {
                    Toggle("Pocket Mode", isOn: Binding(get: { mini.pocket }, set: { _ in mini.togglePocket() }))
                    Toggle("Always on Top", isOn: $mini.isOnTop)
                } label: { Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .menuStyle(.button).buttonStyle(PanelPress(radius: 6)).menuIndicator(.hidden).fixedSize().help("More").accessibilityLabel("More")
            }
        }
    }

    private func key(_ symbol: String, _ help: String, name: String, isOn: Bool? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(PanelPress(radius: 6)).help(help).accessibilityLabel(name)
        .accessibilityValue(isOn.map { $0 ? "On" : "Off" } ?? "")
    }
}

/// The part of the strip between the buttons: moves the window, and brings the mirror back with a double click.
struct MiniGrip: NSViewRepresentable {
    let mini: MiniMirror
    func makeNSView(context: Context) -> Grip { Grip(mini: mini) }
    func updateNSView(_ view: Grip, context: Context) {}

    final class Grip: NSView {
        private weak var mini: MiniMirror?
        init(mini: MiniMirror) {
            self.mini = mini
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        // From the event, not where the pointer is by now. The window moves, so its own coordinates won't do.
        private func place(_ event: NSEvent) -> CGPoint { window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation }
        override func mouseDown(with event: NSEvent) { mini?.grab(at: place(event), time: event.timestamp) }
        override func mouseDragged(with event: NSEvent) { mini?.drag(to: place(event), time: event.timestamp) }
        override func mouseUp(with event: NSEvent) { mini?.letGo(at: place(event), time: event.timestamp, clicks: event.clickCount) }
    }
}

private struct MiniMessage: View {
    @ObservedObject var mini: MiniMirror

    var body: some View {
        if mini.phase != .live {
            VStack(spacing: 12) {
                switch mini.phase {
                case .lost(let words):
                    Image(systemName: "iphone.slash").font(.system(size: 24)).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(words).font(.system(size: 12, weight: .medium)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    Button("Try Again", action: mini.tryAgain).buttonStyle(.borderedProminent)
                    if mini.withMirror { Button("Big Mirror", action: mini.backToMirror).buttonStyle(.bordered) }
                    else { Button("Close", action: mini.closeByPerson).buttonStyle(.bordered) }
                default:
                    ProgressView().controlSize(.small)
                    Text(mini.phase == .connecting ? "Connecting…" : mini.phase == .waiting ? "Waiting for your phone…" : "Starting the mirror…")
                        .font(.system(size: 12, weight: .medium)).multilineTextAlignment(.center)
                }
            }
            .controlSize(.small).padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.09).opacity(0.86), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .contain)
        }
    }
}
