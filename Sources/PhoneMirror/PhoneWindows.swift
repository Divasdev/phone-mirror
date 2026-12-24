import AppKit

/// Extra windows next to the mirror: one phone app in its own Mac window (or, see
/// PhoneCamera.swift, the phone's camera). Each window is its own scrcpy process, so closing one
/// never touches the mirror or another window.
///
/// An app window shows a new "virtual display" that Android creates for it. The phone's own screen
/// carries on with whatever it was showing. Needs Android 10 or newer, and not every app agrees to
/// run on a second display: that is the app's or the phone's choice. Then the mirror is offered instead.
struct PhoneWindow: Identifiable, Equatable {
    enum Content: Equatable {
        case app(PhoneApp)
        case camera(CameraShot)
    }

    let id: UUID
    let content: Content
    let serial: String
    let startedAt: Date
    /// The shape an app window was opened with.
    var shape = AppWindowShape.phone

    init(id: UUID = UUID(), content: Content, serial: String, startedAt: Date = Date(), shape: AppWindowShape = .phone) {
        self.id = id
        self.content = content
        self.serial = serial
        self.startedAt = startedAt
        self.shape = shape
    }

    var title: String {
        switch content {
        case .app(let app):     return app.name
        case .camera(let shot): return shot.title
        }
    }

    var app: PhoneApp? {
        if case .app(let app) = content { return app }
        return nil
    }

    /// The video this window is being recorded into, if any.
    var recording: URL? {
        if case .camera(let shot) = content { return shot.recordTo }
        return nil
    }
}

/// The shape of the display an app gets for itself.
enum AppWindowShape: String, CaseIterable, Identifiable {
    case phone, tablet
    var id: Self { self }

    var title: String { self == .phone ? "Phone" : "Tablet" }

    /// Width x height / density. "Phone" is about as wide as a normal phone screen (411 dp);
    /// "Tablet" is wide enough for apps to switch to their large-screen layout.
    var display: String { self == .phone ? "1080x2160/420" : "1920x1200/240" }
    /// Width to height, as the window starts.
    var ratio: Double { self == .phone ? 0.5 : 1.6 }
    /// The window's height on the Mac, in points; the width follows from the shape.
    var windowHeight: Int { self == .phone ? 760 : 680 }
}

enum PhoneWindowOptions {
    /// scrcpy options for an app in its own window.
    /// - place: where the window goes. nil: scrcpy puts it in the middle, in the usual size.
    /// - audio: only one window can usefully play the phone's sound, so the caller decides.
    static func app(_ app: PhoneApp, shape: AppWindowShape, place: WindowPlace? = nil, realKeyboard: Bool, gamepad: Bool = false,
                    audio: Bool, overWiFi: Bool, alwaysOnTop: Bool) -> [String] {
        guard Validation.isSafePackageName(app.package) else { return [] }
        var result = ["--new-display=\(shape.display)", "--start-app=\(app.package)",
                      // The phone's on-screen keyboard belongs to this window, not to the phone's screen.
                      "--display-ime-policy=local",
                      // Android stops drawing when the phone dozes off, and the window would stand still.
                      "--keep-active"]
        result += place?.arguments ?? ["--window-height=\(shape.windowHeight)"]
        if realKeyboard { result.append("--keyboard=uhid") }
        if gamepad { result.append("--gamepad=uhid") }
        if !audio { result.append("--no-audio") }
        if overWiFi { result.append("--no-mouse-hover") }
        if alwaysOnTop { result.append("--always-on-top") }
        return result
    }

    /// The window's name. It comes from the phone (an app's own name), so it is cleaned first.
    static func title(_ text: String) -> String {
        "--window-title=" + QuickShareInbound.cleanLabel(text, fallback: "Phone App")
    }
}

extension AppState {
    /// Every window is one more video the phone has to encode; phones manage only a few at once.
    static let maxPhoneWindows = 4

    /// The window an app has on this phone, if it is open.
    func openWindow(of package: String, on serial: String? = nil) -> PhoneWindow? {
        phoneWindows.first { $0.app?.package == package && (serial == nil || $0.serial == serial) }
    }

    /// Opens a phone app in its own Mac window. If it has one already, that comes to the front.
    func openInWindow(_ app: PhoneApp) {
        guard Validation.isSafePackageName(app.package) else { return }
        if let window = openWindow(of: app.package, on: currentPhone?.serial) { return bringToFront(window) }
        guard !isBusy else { return }
        busyMessage = "Opening \(app.name)…"
        Task {
            defer { busyMessage = nil }
            if let problem = await startAppWindow(app, shape: appWindowShape) { show(problem) }
        }
    }

    /// Starts one extra window (the camera).
    /// - options: the scrcpy options for its content, once the phone is known.
    func openPhoneWindow(_ content: PhoneWindow.Content, opening name: String,
                         options: @escaping (_ phone: Device, _ soundIsFree: Bool) -> [String]) {
        busyMessage = "Opening \(name)…"
        Task {
            defer { busyMessage = nil }
            if let problem = await startPhoneWindow(content, opening: name, options: options) { show(problem) }
        }
    }

    /// Opens one app's window and returns when it is on the screen, or what went wrong.
    /// - serial: the phone that was asked for. Without it, the one in use. Never another one.
    func startAppWindow(_ app: PhoneApp, shape: AppWindowShape, place: WindowPlace? = nil, on serial: String? = nil) async -> FriendlyError? {
        let icon = AppDockIcon.make(for: app, icons: mac.icons)
        let problem = await startPhoneWindow(.app(app), opening: app.name, on: serial, shape: shape, icon: icon) { [self] phone, soundIsFree in
            PhoneWindowOptions.app(app, shape: shape, place: place, realKeyboard: realKeyboard, gamepad: gamepad,
                                   audio: audio && soundIsFree, overWiFi: phone.connection == .wifi, alwaysOnTop: alwaysOnTop)
        }
        if problem != nil { icon?.remove() }
        return problem
    }

    private func startPhoneWindow(_ content: PhoneWindow.Content, opening name: String, on serial: String? = nil,
                                  shape: AppWindowShape = .phone, icon: AppDockIcon? = nil,
                                  options: @escaping (_ phone: Device, _ soundIsFree: Bool) -> [String]) async -> FriendlyError? {
        guard phoneWindows.count < Self.maxPhoneWindows else {
            return FriendlyError(title: "That’s \(Self.maxPhoneWindows) phone windows already.",
                                 advice: "Each window is another video for your phone to send. Close one first, then open “\(name)”.")
        }
        guard let adb, let scrcpyURL else { return .toolsMissing }
        await adbStart?.value
        devices = await adb.devices()
        guard let phone = serial == nil ? currentPhone : devices.first(where: { $0.serial == serial }), phone.isReady else {
            return devices.contains { $0.state == "unauthorized" } ? .unauthorized() : .phoneNotFound()
        }
        var arguments = MirrorOptions.connection(serial: phone.serial) + [PhoneWindowOptions.title(name)]
        if case .app = content { // the camera has a picture size of its own
            arguments += await streamSettings(for: phone).scrcpyArguments(hardwareEncoder: nil, safeMode: true)
        }
        arguments += options(phone, !isMirroring && phoneWindows.isEmpty)

        let window = PhoneWindow(content: content, serial: phone.serial, shape: shape)
        let runner = ScrcpyRunner()
        var refusalTold = false // once for each window
        do {
            try runner.start(executable: scrcpyURL, arguments: arguments,
                             environment: adb.environment.merging(icon?.environment ?? [:]) { _, new in new },
                             onLine: { [weak self] line in
                                 if window.recording != nil, PhoneRecording.hasBegun(line) {
                                     DispatchQueue.main.async { MainActor.assumeIsolated { self?.capture.cameraClock.run() } }
                                 }
                                 guard window.app != nil else { return }
                                 if !refusalTold, FriendlyError.saysControlIsRefused(line) {
                                     refusalTold = true
                                     DispatchQueue.main.async { MainActor.assumeIsolated { self?.show(.controlRefused(details: line)) } }
                                 }
                                 DispatchQueue.main.async { MainActor.assumeIsolated { self?.phoneWindow(window, said: line) } }
                             },
                             onExit: { [self] code, output, byUser in
                                 icon?.remove()
                                 phoneWindowEnded(window, exitCode: code, output: output, stoppedByUser: byUser)
                             })
        } catch {
            return FriendlyError(title: "Couldn’t open “\(name)”.",
                                 advice: "Try again. If it keeps happening, download Phone Mirror again.",
                                 details: error.localizedDescription)
        }
        phoneWindowRunners[window.id] = runner
        phoneWindows.append(window)
        SupportCard.shared.close() // it would sit in front of the new window
        lastError = nil
        usage.record(.mirrored)
        if window.app != nil { await waitUntilShown(window) }
        return nil
    }

    /// The phone-side part of scrcpy is one file on the phone that every start copies and removes again, so the next
    /// window may only start when this one is up. Ends also when the window has gone, and after a while in any case.
    private func waitUntilShown(_ window: PhoneWindow) async {
        for _ in 0..<200 where phoneWindows.contains(where: { $0.id == window.id }) && !mac.shownWindows.contains(window.id) {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func phoneWindow(_ window: PhoneWindow, said line: String) {
        if line.contains("New display:") {
            mac.shownWindows.insert(window.id)
            Task { await checkItStayedInItsWindow(window) }
        } else if line.contains("Device disconnected") {
            // scrcpy leaves the window open for two seconds: long enough to remember where it was.
            mac.windowIsBeingLost(window, frame: frame(of: window))
        } else if let reason = AppRefusal(line) {
            stop(window, because: reason)
        }
    }

    /// Some apps ignore the new display and open on the phone's own screen, which leaves an empty window.
    /// The phone is asked once, a few seconds later, which app is on which display.
    private func checkItStayedInItsWindow(_ window: PhoneWindow) async {
        try? await Task.sleep(for: mac.lookAfter)
        guard let adb, let app = window.app, phoneWindows.contains(where: { $0.id == window.id }) else { return }
        let answer = await adb.run(["-s", window.serial, "shell", AppRefusal.question], timeout: 8)
        if answer.succeeded, AppRefusal.wentElsewhere(app.package, answer.stdout) { stop(window, because: .refused) }
    }

    /// scrcpy keeps an empty window open when the app doesn't come. Close it and say why.
    private func stop(_ window: PhoneWindow, because reason: AppRefusal) {
        guard let runner = phoneWindowRunners[window.id], runner.isRunning, mac.refusals[window.id] == nil else { return }
        mac.refusals[window.id] = reason
        runner.stop()
    }

    private func phoneWindowEnded(_ window: PhoneWindow, exitCode: Int32, output: String, stoppedByUser: Bool) {
        phoneWindowRunners[window.id] = nil
        phoneWindows.removeAll { $0.id == window.id }
        mac.shownWindows.remove(window.id)
        if let file = window.recording { keepRecording(file) }
        if let reason = mac.refusals.removeValue(forKey: window.id) { return report(message(reason, window, details: output)) }
        guard !stoppedByUser, exitCode != 0 else {
            if Date().timeIntervalSince(window.startedAt) >= 30 { somethingWorked() }
            return
        }
        if ScrcpyOutput.lostConnection(exitCode: exitCode, output: output), window.app != nil { return mac.windowWasLost(window, output: output, state: self) }
        if window.app != nil, let reason = AppRefusal(output) { return report(message(reason, window, details: output)) }
        var problem = FriendlyError.fromPhoneWindow(window, exitCode: exitCode, output: output)
        if let app = window.app {
            problem.wayOut = openInMirror(app, serial: window.serial)
            // Every window is one more video. Phones differ in how many they manage.
            if isMirroring || !phoneWindows.isEmpty {
                problem.advice = "Your phone may not manage this many windows at once. Close one and try again, or use the app in the mirror."
            }
        }
        report(problem)
    }

    /// Several windows are being opened: their problems are said together at the end.
    private func report(_ problem: FriendlyError) {
        if mac.groupProblems != nil { mac.groupProblems?.append(problem) } else { show(problem) }
    }

    private func message(_ reason: AppRefusal, _ window: PhoneWindow, details: String) -> FriendlyError {
        guard reason == .refused else {
            return FriendlyError(title: "“\(window.title)” isn’t on this phone.",
                                 advice: "It may have been removed, or it is on another phone.", details: details)
        }
        return FriendlyError(title: "“\(window.title)” doesn’t open in a window of its own.",
                      advice: "Some apps only run on the phone’s own screen. You can use it in the mirror instead.",
                      details: details, wayOut: window.app.map { openInMirror($0, serial: window.serial) })
    }

    /// The button that opens the app in the mirror. Only on the phone it was asked for.
    private func openInMirror(_ app: PhoneApp, serial: String) -> (title: String, action: @MainActor () -> Void) {
        ("Open in Mirror", { [self] in
            guard currentPhone?.serial == serial else { return show(.phoneNotFound()) }
            openApp(app)
        })
    }

    func closePhoneWindow(_ id: UUID) {
        let recording = phoneWindows.first { $0.id == id }?.recording != nil
        phoneWindowRunners[id]?.stop(grace: recording ? 15 : 3) // time to finish the video file
    }

    func closeAllPhoneWindows() {
        for window in phoneWindows { closePhoneWindow(window.id) }
    }

    // MARK: On the Mac's screen

    /// Every window is a program of its own, so "to the front" means that program.
    func bringToFront(_ window: PhoneWindow) {
        guard let id = phoneWindowRunners[window.id]?.processID, let program = NSRunningApplication(processIdentifier: id) else { return }
        program.comeToFront()
    }

    /// Where the window is, with its title bar, counted from the top left. From macOS's list of windows: position and
    /// size only, no permission needed.
    func frame(of window: PhoneWindow) -> CGRect? {
        guard let id = phoneWindowRunners[window.id]?.processID else { return nil }
        let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return MirrorToolbar.window(of: id, in: list)?.frame
    }
}

extension NSRunningApplication {
    /// macOS only lets a program step in front when the one in front gives way.
    @MainActor
    func comeToFront() {
        if isHidden { unhide() }
        NSApp?.activate()
        NSApp?.yieldActivation(to: self)
        activate(from: .current, options: .activateAllWindows)
    }
}

/// Why an app doesn't come into a window of its own. scrcpy only mentions it and leaves the window empty.
enum AppRefusal: Equatable {
    case refused, notInstalled

    /// From what scrcpy says. ("Permission Denial: starting Intent {…} with launchDisplayId=5" is Android's no.)
    init?(_ output: String) {
        if output.contains("No app found for package") { self = .notInstalled }
        else if ["Cannot create launch intent", "Permission Denial: starting", "launchDisplayId"].contains(where: output.contains) { self = .refused }
        else { return nil }
    }

    /// A fixed line for the phone: which app is in front on each display. It only reads.
    static let question = "dumpsys activity activities | grep -E '^ *Display #|ResumedActivity'"

    /// The answer has a line for each display, and under it the app in front there: "Display #0 (activities from top to
    /// bottom):", "    mResumedActivity: ActivityRecord{… u0 com.example.a/.Main t12}" ("topResumedActivity=" since 12L).
    /// After the last display comes one more line for the whole phone, "  ResumedActivity: …". It belongs to no display.
    /// Only a clear answer counts: the app is in front on the phone's own screen, and nowhere else.
    static func wentElsewhere(_ package: String, _ answer: String) -> Bool {
        var display: Int?, places = Set<Int>(), displays = Set<Int>()
        for line in answer.split(whereSeparator: \.isNewline).prefix(500) {
            if let mark = line.range(of: "Display #") {
                display = Int(line[mark.upperBound...].prefix { $0.isNumber })
                if let display { displays.insert(display) }
            } else if let display, !line.drop(while: { $0 == " " }).hasPrefix("ResumedActivity"), line.contains(" \(package)/") {
                places.insert(display)
            }
        }
        return places == [0] && displays.count > 1
    }
}

/// The app's own icon in the Dock while its window is open. scrcpy takes its icon from a folder, so the window
/// gets a private one with the app's icon, which is removed when it ends.
struct AppDockIcon {
    let folder: URL
    var environment: [String: String] { ["SCRCPY_ICON_DIR": folder.path] }

    @MainActor
    static func make(for app: PhoneApp, icons: AppIcons, engineFolder: String? = ToolLocator.builtInEnvironment["SCRCPY_ICON_DIR"]) -> AppDockIcon? {
        guard let engineFolder, let image = MacIcon.draw(icons.picture(app.package), app: app, size: 256), let png = AppIcons.png(image) else { return nil }
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("phone-mirror-icon-\(UUID().uuidString)")
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try png.write(to: folder.appendingPathComponent("scrcpy.png"))
            try files.copyItem(at: URL(fileURLWithPath: engineFolder).appendingPathComponent("disconnected.png"),
                               to: folder.appendingPathComponent("disconnected.png"))
            return AppDockIcon(folder: folder)
        } catch {
            try? files.removeItem(at: folder)
            return nil
        }
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

/// Draws an app's icon the way Mac icons look: the rounded square with room around it.
enum MacIcon {
    static func draw(_ picture: AppIcons.Picture?, app: PhoneApp, size: Int) -> CGImage? {
        guard let context = IconPainter.canvas(size, size) else { return nil }
        context.interpolationQuality = .high
        // Apple's measures: 824 of 1024, with a corner of 185.
        let side = CGFloat(size), box = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: side * 100 / 1024, dy: side * 100 / 1024)
        let corner = side * 185 / 1024
        let shape = CGPath(roundedRect: box, cornerWidth: corner, cornerHeight: corner, transform: nil)
        func withShadow(_ draw: () -> Void) {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -side * 0.01), blur: side * 0.028, color: CGColor(gray: 0, alpha: 0.3))
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            draw()
            context.endTransparencyLayer()
            context.restoreGState()
        }
        withShadow {
            if let picture, !picture.fillsSquare { // it has a shape of its own
                return context.draw(picture.image, in: box)
            }
            context.addPath(shape)
            context.clip()
            if let picture { return context.draw(picture.image, in: box) }
            let colour = AppTile.rgb[AppTile.colour(app.package)]
            let light = CGColor(srgbRed: min(1, colour.0 + 0.12), green: min(1, colour.1 + 0.12), blue: min(1, colour.2 + 0.12), alpha: 1)
            let dark = CGColor(srgbRed: colour.0, green: colour.1, blue: colour.2, alpha: 1)
            if let gradient = CGGradient(colorsSpace: IconPainter.space, colors: [light, dark] as CFArray, locations: nil) {
                context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: box.maxY), end: CGPoint(x: 0, y: box.minY), options: [])
            }
            let letter = app.name.first.map { String($0).uppercased() } ?? "?"
            let font = NSFont.systemFont(ofSize: box.height * 0.5, weight: .semibold)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: letter, attributes: [.font: font, .foregroundColor: NSColor.white]))
            let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            context.textPosition = CGPoint(x: box.midX - bounds.midX, y: box.midY - bounds.midY)
            CTLineDraw(line, context)
        }
        return context.makeImage()
    }
}

extension FriendlyError {
    /// scrcpy's own message, turned into what the person can do about it.
    static func fromPhoneWindow(_ window: PhoneWindow, exitCode: Int32, output: String) -> FriendlyError {
        let lost = ScrcpyOutput.lostConnection(exitCode: exitCode, output: output)
        if case .camera = window.content {
            if output.contains("Camera mirroring is not supported") {
                return FriendlyError(title: "Your phone can’t share its camera.",
                                     advice: "This needs Android 12 or newer.", details: output)
            }
            // The phone took the camera away. For scrcpy that is the same as a phone that has gone (code 2).
            if ["Camera disconnected", "Camera configuration error", "Camera error"].contains(where: output.contains) {
                return FriendlyError(title: "The phone’s camera stopped.",
                                     advice: "A call or another app on the phone is using it. Close that, unlock the phone, then open the camera again.",
                                     details: output)
            }
            if !lost {
                return FriendlyError(title: "Couldn’t open the phone’s camera.",
                                     advice: "Unlock the phone, close other apps that use the camera, then try again.",
                                     details: output)
            }
        }
        if output.contains("virtual display is not supported") {
            return FriendlyError(title: "Your phone can’t open apps in their own window.",
                                 advice: "This needs Android 10 or newer. You can still open “\(window.title)” in the mirror.",
                                 details: output)
        }
        if lost {
            return FriendlyError(title: "“\(window.title)” lost the connection to your phone.",
                                 advice: "The cable was unplugged or Wi-Fi dropped. Reconnect the phone and open it again.",
                                 details: output)
        }
        return FriendlyError(title: "Couldn’t show “\(window.title)” in its own window.",
                             advice: "Unlock the phone and try again. Some apps and phones don’t allow a second display; open the app in the mirror instead.",
                             details: output)
    }
}
