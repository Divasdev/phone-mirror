import SwiftUI

/// The phone's own buttons, as Android numbers them (android.view.KeyEvent).
enum PhoneKey: Int, CaseIterable {
    case home = 3, back = 4, volumeUp = 24, volumeDown = 25, recents = 187
}

extension ADB {
    /// Presses one of the phone's buttons. Only the numbers above can be sent.
    func press(_ key: PhoneKey, serial: String) async -> Bool {
        guard Validation.isSafeSerial(serial) else { return false }
        return await run(["-s", serial, "shell", "input", "keyevent", String(key.rawValue)], timeout: 6).succeeded
    }
}

/// A slim toolbar next to the mirror window: Back, Home, Recent apps, volume, screenshot, record.
/// The mirror belongs to scrcpy, another program, so the toolbar is a small panel of this app that
/// follows it. Where the mirror is comes from macOS's list of windows (position and size only: no
/// picture of the screen, no window titles, no permission needed).
@MainActor
final class MirrorToolbar {
    static let shared = MirrorToolbar()

    private var panel: NSPanel?
    private var timer: Timer?
    private var processID: pid_t = 0
    private var lastFrame = NSRect.zero

    /// Shows or hides the toolbar to match the mirror and the switch.
    func update(mirrorProcess: pid_t?, isOn: Bool) {
        guard isOn, let mirrorProcess else { return hide() }
        processID = mirrorProcess
        if panel == nil { panel = makePanel() }
        fit()
        guard timer == nil else { return }
        // Ten looks a second keeps up with a dragged window; one look takes well under a millisecond.
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { MirrorToolbar.shared.follow() }
        }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// The toolbar has one button more in Pocket mode. SwiftUI needs a moment to know its new size.
    private func fit() {
        DispatchQueue.main.async { [weak self] in
            guard let panel = self?.panel, let size = panel.contentView?.fittingSize, size != panel.frame.size else { return }
            panel.setContentSize(size)
            self?.lastFrame = .zero // put it next to the mirror again
        }
    }

    private func hide() {
        timer?.invalidate()
        timer = nil
        lastFrame = .zero
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true // typing keeps going to the mirror
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
        let host = NSHostingView(rootView: MirrorToolbarView().environmentObject(AppState.shared))
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        return panel
    }

    private func follow() {
        guard let panel else { return }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let mirror = Self.window(of: processID, in: list), let main = NSScreen.screens.first else {
            lastFrame = .zero
            return panel.orderOut(nil) // minimised, hidden or on another Space: so is the toolbar
        }
        // The window list counts from the top of the main screen, AppKit from the bottom.
        let frame = NSRect(x: mirror.frame.minX, y: main.frame.height - mirror.frame.maxY,
                           width: mirror.frame.width, height: mirror.frame.height)
        if frame != lastFrame {
            lastFrame = frame
            let screen = NSScreen.screens.max { Self.overlap($0.frame, frame) < Self.overlap($1.frame, frame) } ?? main
            panel.setFrameOrigin(Self.origin(for: panel.frame.size, beside: frame, on: screen.visibleFrame))
        }
        // Directly in front of the mirror, not in front of everything: another app's window that covers
        // the mirror covers the toolbar too.
        let level = NSWindow.Level(rawValue: mirror.layer)
        if panel.level != level { panel.level = level }
        let numbers = list.compactMap { $0[kCGWindowNumber as String] as? Int }
        let mine = numbers.firstIndex(of: panel.windowNumber), theirs = numbers.firstIndex(of: mirror.number)
        if mine == nil || theirs == nil || mine! + 1 != theirs! { panel.order(.above, relativeTo: mirror.number) }
    }

    // MARK: Pure parts (tested)

    /// scrcpy's biggest window on the screen.
    static func window(of process: pid_t, in list: [[String: Any]]) -> (number: Int, layer: Int, frame: CGRect)? {
        list.compactMap { entry -> (number: Int, layer: Int, frame: CGRect)? in
            guard entry[kCGWindowOwnerPID as String] as? Int == Int(process),
                  let number = entry[kCGWindowNumber as String] as? Int,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.width > 100, frame.height > 100 else { return nil }
            return (number, entry[kCGWindowLayer as String] as? Int ?? 0, frame)
        }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// Right of the mirror; left when there is no room; inside its right edge when it fills the screen.
    static func origin(for size: NSSize, beside mirror: NSRect, on screen: NSRect, gap: CGFloat = 10) -> NSPoint {
        let x: CGFloat
        if mirror.maxX + gap + size.width <= screen.maxX { x = mirror.maxX + gap }
        else if mirror.minX - gap - size.width >= screen.minX { x = mirror.minX - gap - size.width }
        else { x = min(mirror.maxX, screen.maxX) - size.width - gap }
        let y = min(max(mirror.midY - size.height / 2, screen.minY + gap), screen.maxY - size.height - gap)
        return NSPoint(x: x.rounded(), y: y.rounded())
    }

    private static func overlap(_ a: NSRect, _ b: NSRect) -> CGFloat {
        let both = a.intersection(b)
        return both.isNull ? 0 : both.width * both.height
    }
}

extension AppState {
    func updateToolbar() {
        MirrorToolbar.shared.update(mirrorProcess: isMirroring ? scrcpy.processID : nil, isOn: showToolbar && !areas.contains { $0.hidesToolbar })
    }

    func press(_ key: PhoneKey) {
        guard let adb, let serial = mirroredSerial else { return }
        Task {
            if await !adb.press(key, serial: serial) { NSSound.beep() }
        }
    }
}

struct MirrorToolbarView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(spacing: 2) {
            key("Back", "chevron.backward") { state.press(.back) }
            key("Home", "circle") { state.press(.home) }
            key("Recent apps", "square.on.square") { state.press(.recents) }
            line
            key("Volume up", "speaker.plus") { state.press(.volumeUp) }
            key("Volume down", "speaker.minus") { state.press(.volumeDown) }
            line
            ForEach(state.tools(in: .toolbar)) { tool in
                if tool.choices.isEmpty {
                    key(tool.title, tool.symbol, action: tool.action)
                        .foregroundStyle(tool.isOn ? AnyShapeStyle(tool.tint) : AnyShapeStyle(.primary)).disabled(!tool.isEnabled)
                } else {
                    Menu { ToolChoices(tool: tool) } label: { Image(systemName: tool.symbol).font(.system(size: 15, weight: .medium)) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 34, height: 32)
                        .help(tool.title).accessibilityLabel(tool.title).disabled(!tool.isEnabled)
                }
            }
            if state.recordingWanted {
                let paused = state.capture.recording.isPaused
                RecordingTimeLabel(clock: state.capture.recording.clock).font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(paused ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red)).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: 34, height: 16)
                key(paused ? "Go on recording" : "Pause the recording", paused ? "play.fill" : "pause.fill") {
                    paused ? state.resumeRecording() : state.pauseRecording()
                }.disabled(!state.canPauseRecording)
            }
            if state.mirroringInPocketMode {
                line
                key(state.phoneInHand ? "Make the phone’s screen dark again" : "Use the phone itself: light its screen",
                    state.phoneInHand ? "moon.fill" : "sun.max") {
                    Task { if state.phoneInHand { await state.putPhoneAway() } else if await !state.takePhoneInHand() { NSSound.beep() } }
                }.disabled(state.switchingScreen)
            }
            line
            key("Hide this toolbar", "xmark", small: true) { state.showToolbar = false }.foregroundStyle(.secondary)
        }
        .contextMenu { Button("Customize Toolbar…") { PreferencesWindow.shared.show(.tools) } }
        .padding(.vertical, 7).padding(.horizontal, 5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.8))
        .fixedSize()
    }

    private var line: some View { Divider().frame(width: 20).padding(.vertical, 3) }

    private func key(_ title: String, _ symbol: String, small: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: small ? 11 : 15, weight: .medium))
                .frame(width: 34, height: small ? 24 : 32)
        }
        .buttonStyle(ToolbarKeyStyle()).help(title).accessibilityLabel(title)
    }
}

/// Highlights under the pointer and dips when pressed, so it is clear what will be hit.
private struct ToolbarKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Key(configuration: configuration) }

    private final class Hover: ObservableObject { @Published var inside = false }
    private struct Key: View {
        let configuration: Configuration
        @StateObject private var hover = Hover()
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .background(.primary.opacity(configuration.isPressed ? 0.2 : hover.inside ? 0.1 : 0),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.4)
                .onHover { hover.inside = $0 }
        }
    }
}
