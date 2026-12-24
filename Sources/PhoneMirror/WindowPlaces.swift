import AppKit

/// Where an app's picture is on the Mac, without the window's title bar: in points, counted from the top left
/// corner of the main display, and as tall as the app starts (not turned). This is how scrcpy wants it.
struct WindowPlace: Equatable {
    var x: Int, y: Int, height: Int

    /// "=" because the numbers can be negative, on a display left of the main one.
    var arguments: [String] { ["--window-x=\(x)", "--window-y=\(y)", "--window-height=\(height)"] }

    /// The title bar of a normal window on this macOS (28 points for a long time, 32 since macOS 26).
    @MainActor
    static var titleBar: CGFloat {
        NSWindow.frameRect(forContentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable]).height
    }

    init(x: Int, y: Int, height: Int) {
        self.x = x
        self.y = y
        self.height = height
    }

    /// From a window on the screen, title bar included. Its title bar can be another one than this app's, because
    /// macOS decides by the age of a program. What is left without it has the app's shape, upright or turned.
    init(window: CGRect, shape: AppWindowShape, titleBar: CGFloat) {
        let bars = [shape.ratio, 1 / shape.ratio].map { ($0, window.height - window.width / $0) }
        let fits = bars.filter { (20...60).contains($0.1) }.min { abs($0.1 - titleBar) < abs($1.1 - titleBar) }
        let bar = (fits?.1 ?? titleBar).rounded()
        let isTurned = fits.map { $0.0 != shape.ratio } ?? ((window.width > window.height) != (shape.ratio > 1))
        self.init(x: Int(window.minX.rounded()), y: Int((window.minY + bar).rounded()),
                  height: Int((isTurned ? window.width : window.height - bar).rounded()))
    }

    /// The whole window with its title bar.
    func window(_ shape: AppWindowShape, titleBar: CGFloat) -> CGRect {
        CGRect(x: CGFloat(x), y: CGFloat(y) - titleBar, width: (CGFloat(height) * shape.ratio).rounded(), height: CGFloat(height) + titleBar)
    }

    /// The same place, moved and made smaller as far as needed to be completely on a display. On the display where most
    /// of it is; when that display is gone, on the first one.
    /// - screens: the usable part of every display, counted like the place itself, the main one first.
    func fitted(_ shape: AppWindowShape, on screens: [CGRect], titleBar: CGFloat) -> WindowPlace {
        guard let main = screens.first else { return self }
        let window = window(shape, titleBar: titleBar)
        func shared(_ screen: CGRect) -> CGFloat {
            let both = screen.intersection(window)
            return both.isNull ? 0 : both.width * both.height
        }
        let best = screens.max { shared($0) < shared($1) }
        let screen = best.flatMap { shared($0) > 0 ? $0 : nil } ?? main
        let tallest = min(screen.height - titleBar, screen.width / shape.ratio)
        let height = min(max(CGFloat(self.height), 200), tallest)
        let width = height * shape.ratio
        return WindowPlace(x: Int(min(max(window.minX, screen.minX), screen.maxX - width).rounded(.down)),
                           y: Int(min(max(window.minY, screen.minY), screen.maxY - height - titleBar) + titleBar),
                           height: Int(height))
    }

    /// The displays as they are now, counted from the top left of the main one. AppKit counts from the bottom left.
    @MainActor
    static var screens: [CGRect] {
        let all = NSScreen.screens
        guard let main = all.first else { return [] }
        return all.map { screen in
            let area = screen.visibleFrame
            return CGRect(x: area.minX, y: main.frame.height - area.maxY, width: area.width, height: area.height)
        }
    }
}

/// An app window that ended because the phone went away. Remembered (in memory only) so that it can be offered
/// again once the phone is back: with a click, never by itself.
struct LostWindow: Equatable {
    let app: PhoneApp, serial: String, shape: AppWindowShape
    let place: WindowPlace?
    let openedAt: Date, at: Date
}

extension MacTools {
    /// How long lost windows are offered.
    static let offerFor: TimeInterval = 30 * 60

    func windowIsBeingLost(_ window: PhoneWindow, frame: CGRect?) {
        lastFrames[window.id] = frame.map { WindowPlace(window: $0, shape: window.shape, titleBar: WindowPlace.titleBar) }
    }

    /// One message for all windows that went together, and none while the app is reconnecting by itself.
    func windowWasLost(_ window: PhoneWindow, output: String, state: AppState) {
        guard let app = window.app else { return }
        lost.removeAll { $0.app.package == app.package && $0.serial == window.serial }
        lost.append(LostWindow(app: app, serial: window.serial, shape: window.shape,
                               place: lastFrames.removeValue(forKey: window.id) ?? nil, openedAt: window.startedAt, at: Date()))
        lost.sort { $0.openedAt < $1.openedAt } // they end in any order
        guard lostMessage == nil else { return }
        lostMessage = Task {
            try? await Task.sleep(for: .seconds(1.5))
            lostMessage = nil
            guard !Task.isCancelled, state.reconnectTask == nil, state.reconnecting == nil else { return }
            state.show(Self.lostMessage(lost.filter { Date().timeIntervalSince($0.at) < 10 }.map(\.app.name), details: output))
        }
    }

    static func lostMessage(_ names: [String], details: String) -> FriendlyError {
        let first = names.first ?? "The app"
        let what = names.count < 2 ? "“\(first)”" : names.count == 2 ? "“\(first)” and “\(names[1])”" : "“\(first)” and \(names.count - 1) other windows"
        return FriendlyError(title: "\(what) lost the connection to your phone.",
                             advice: "The cable was unplugged or Wi-Fi dropped. When the phone is back, you can open \(names.count > 1 ? "them" : "it") again from the Phone Mirror panel.",
                             details: details)
    }

    /// The lost windows of a phone that is here again and that aren't open already.
    func offered(_ state: AppState) -> [LostWindow] {
        lost.filter { window in
            Date().timeIntervalSince(window.at) < Self.offerFor && state.openWindow(of: window.app.package, on: window.serial) == nil
                && state.devices.contains { $0.serial == window.serial && $0.isReady }
        }
    }

    func reopenLost(_ state: AppState) {
        let windows = offered(state)
        lost = []
        guard !windows.isEmpty else { return }
        state.openWindows(windows.map { .init(app: $0.app, shape: $0.shape, place: $0.place) }, on: windows[0].serial, called: nil)
    }

    /// Lines for the panel that belong to this area.
    func notices(for state: AppState) -> [PanelNotice] {
        let windows = offered(state)
        guard let first = windows.first else { return [] }
        return [PanelNotice(id: "lost-windows", text: windows.count == 1 ? "“\(first.app.name)” was open." : "\(windows.count) phone apps were open.",
                            symbol: "macwindow.on.rectangle", action: { [weak self, weak state] in if let state { self?.reopenLost(state) } }, button: "Open Again")]
    }
}

extension AppState {
    struct WindowPlan: Equatable {
        let app: PhoneApp, shape: AppWindowShape
        var place: WindowPlace?
    }

    /// Opens several apps, one after the other, each at its place. Apps that are open already come to the front.
    /// What couldn't be opened is said once, at the end.
    /// - name: what the person called this group of apps.
    func openWindows(_ plans: [WindowPlan], on serial: String?, called name: String?) {
        guard !isBusy else { return NSSound.beep() }
        busyMessage = "Opening \(name ?? "your apps")…"
        Task { if let problem = await openWindowsNow(plans, on: serial, called: name) { show(problem) } }
    }

    /// The same, and returns when it is done. The app is busy until then, and not any more afterwards.
    func openWindowsNow(_ plans: [WindowPlan], on serial: String?, called name: String?) async -> FriendlyError? {
        defer { busyMessage = nil }
        guard let adb else { return .toolsMissing }
        devices = await adb.devices()
        // The phone is chosen once, so that the apps can't end up on two.
        guard let phone = serial == nil ? currentPhone : devices.first(where: { $0.serial == serial }), phone.isReady else {
            return devices.contains { $0.state == "unauthorized" } ? .unauthorized() : .phoneNotFound()
        }
        mac.groupProblems = []
        defer { mac.groupProblems = nil }
        let installed = await adb.installedPackages(serial: phone.serial)
        var missing: [String] = [], tooMany: [String] = []
        let screens = WindowPlace.screens, titleBar = WindowPlace.titleBar
        for plan in plans {
            if let window = openWindow(of: plan.app.package, on: phone.serial) { bringToFront(window); continue }
            if let installed, !installed.contains(plan.app.package) { missing.append(plan.app.name); continue }
            if phoneWindows.count >= Self.maxPhoneWindows { tooMany.append(plan.app.name); continue }
            busyMessage = "Opening \(plan.app.name)…"
            let place = plan.place?.fitted(plan.shape, on: screens, titleBar: titleBar)
            if let problem = await startAppWindow(plan.app, shape: plan.shape, place: place, on: phone.serial) { return problem }
        }
        return Self.leftOut(missing: missing, tooMany: tooMany, failed: mac.groupProblems ?? [])
    }

    /// Says which apps didn't open. nil when all did.
    static func leftOut(missing: [String], tooMany: [String], failed: [FriendlyError] = []) -> FriendlyError? {
        guard !missing.isEmpty || !tooMany.isEmpty || !failed.isEmpty else { return nil }
        let count = missing.count + tooMany.count + failed.count
        if count == 1, let only = failed.first { return only } // it has a way out of its own
        func list(_ names: [String]) -> String { ListFormatter.localizedString(byJoining: names.map { "“\($0)”" }) }
        var lines: [String] = []
        if !missing.isEmpty { lines.append("\(list(missing)) \(missing.count == 1 ? "isn’t" : "aren’t") on this phone.") }
        if !tooMany.isEmpty {
            lines.append("There was no room for \(list(tooMany)): a phone can show \(maxPhoneWindows) windows at once. Close one, then open it.")
        }
        if !failed.isEmpty { lines += failed.map(\.title) + (failed.count > 1 ? ["Your phone may not manage this many windows at once."] : []) }
        return FriendlyError(title: count == 1 ? "One app didn’t open." : "\(count) apps didn’t open.",
                             advice: lines.joined(separator: "\n"), details: failed.map(\.details).joined(separator: "\n\n"))
    }
}

extension ADB {
    /// The names of all apps on the phone. nil when the phone didn't answer.
    func installedPackages(serial: String) async -> Set<String>? {
        guard let answer = await bytes("pm list packages --user 0 2>/dev/null", serial: serial, limit: 1 << 20) else { return nil }
        let names = String(decoding: answer, as: UTF8.self).split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("package:") }.map { String($0.dropFirst(8)).trimmingCharacters(in: .whitespaces) }
        return names.isEmpty ? nil : Set(names)
    }
}
