import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Keyboard shortcuts that work in every app, e.g. ⌃⌥⌘M to start or stop the mirror.
///
/// They use macOS's own "hot key" service: macOS tells the app that exactly these keys were pressed.
/// The app can't see anything else that is typed, and needs no Accessibility or Input Monitoring
/// permission for it.
enum ShortcutAction: UInt32, CaseIterable, Identifiable {
    case mirror = 1, screenshot, record
    // The numbers are saved in the settings: new ones only at the end.
    case miniMirror, copyFromPhone, pasteToPhone, recentPhotos, copyText, presentation, captures, screenshotToClipboard
    var id: Self { self }

    var title: String {
        switch self {
        case .mirror:     return "Start or stop mirroring"
        case .screenshot: return "Take a screenshot"
        case .record:     return "Start or stop recording"
        case .miniMirror: return "Show or hide the Mini Mirror"
        case .copyFromPhone: return "Copy from the phone"
        case .pasteToPhone:  return "Paste to the phone"
        case .recentPhotos:  return "Show recent photos"
        case .copyText:      return "Copy text from the screen"
        case .presentation:  return "Start or stop presenting"
        case .captures:      return "Show screenshots and recordings"
        case .screenshotToClipboard: return "Screenshot to the clipboard"
        }
    }
    var symbol: String {
        switch self {
        case .mirror:     return "rectangle.on.rectangle"
        case .screenshot: return "camera"
        case .record:     return "record.circle"
        case .miniMirror: return "pip"
        case .copyFromPhone: return "arrow.down.doc"
        case .pasteToPhone:  return "arrow.up.doc"
        case .recentPhotos:  return "photo.on.rectangle.angled"
        case .copyText:      return "text.viewfinder"
        case .presentation:  return "play.rectangle"
        case .captures:      return "photo.stack"
        case .screenshotToClipboard: return "camera.on.rectangle"
        }
    }
    var tint: Color {
        switch self {
        case .mirror:     return .blue
        case .screenshot: return .green
        case .record:     return .red
        case .miniMirror, .copyText: return .indigo
        case .copyFromPhone, .pasteToPhone: return .orange
        case .recentPhotos, .captures: return .teal
        case .presentation: return .purple
        case .screenshotToClipboard: return .green
        }
    }
    var defaultsKey: String { "shortcut.\(rawValue)" }

    /// The tool behind it; nil for the three that belong to the mirror itself.
    var tool: Tool.ID? {
        switch self {
        case .mirror, .screenshot, .record: return nil
        case .miniMirror: return .miniMirror
        case .copyFromPhone: return .copyFromPhone
        case .pasteToPhone: return .pasteToPhone
        case .recentPhotos: return .recentPhotos
        case .copyText: return .copyText
        case .presentation: return .presentation
        case .captures: return .captures
        case .screenshotToClipboard: return .screenshotToClipboard
        }
    }

    /// The keys it has until somebody chooses others. Only what is used often gets some: every one of
    /// these is taken away from all other apps.
    var standard: KeyCombo? {
        let key: Int
        switch self {
        case .mirror:        key = kVK_ANSI_M
        case .screenshot:    key = kVK_ANSI_S
        case .record:        key = kVK_ANSI_R
        case .miniMirror:    key = kVK_ANSI_I
        case .copyFromPhone: key = kVK_ANSI_C
        case .pasteToPhone:  key = kVK_ANSI_V
        case .copyText:      key = kVK_ANSI_T
        case .presentation:  key = kVK_ANSI_P
        case .recentPhotos, .captures, .screenshotToClipboard: return nil
        }
        return KeyCombo(keyCode: UInt32(key), modifiers: UInt32(controlKey | optionKey | cmdKey))
    }
}

/// One key with its modifier keys.
struct KeyCombo: Equatable {
    let keyCode: UInt32
    let modifiers: UInt32 // Carbon's cmdKey, optionKey, controlKey, shiftKey

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init(event: NSEvent) {
        var modifiers = 0
        if event.modifierFlags.contains(.command) { modifiers |= cmdKey }
        if event.modifierFlags.contains(.option)  { modifiers |= optionKey }
        if event.modifierFlags.contains(.control) { modifiers |= controlKey }
        if event.modifierFlags.contains(.shift)   { modifiers |= shiftKey }
        self.init(keyCode: UInt32(event.keyCode), modifiers: UInt32(modifiers))
    }

    /// A shortcut that works everywhere must not swallow normal typing (a plain letter, Shift + a
    /// letter, ⌥ + a letter) or the usual ⌘ commands of other apps: two of ⌘ ⌥ ⌃ are needed.
    var isUsable: Bool {
        let strong = [cmdKey, optionKey, controlKey].filter { modifiers & UInt32($0) != 0 }.count
        return strong >= 2 && keyCode < 128 && !Self.modifierKeyCodes.contains(Int(keyCode))
    }
    private static let modifierKeyCodes = Set(kVK_RightCommand...kVK_Function)

    // MARK: Saving ("46-6400")

    var saved: String { "\(keyCode)-\(modifiers)" }

    init?(saved: String) {
        let parts = saved.split(separator: "-", omittingEmptySubsequences: false).map { UInt32($0) }
        guard parts.count == 2, let code = parts[0], let modifiers = parts[1] else { return nil }
        self.init(keyCode: code, modifiers: modifiers)
        guard isUsable else { return nil }
    }

    // MARK: Showing (⌃⌥⌘M)

    var label: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0  { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0   { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0     { text += "⌘" }
        return text + keyName
    }

    private var keyName: String {
        let named: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_Escape: "⎋",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        ]
        if let name = named[Int(keyCode)] { return name }
        // What this key types on the keyboard layout in use (an M is somewhere else in France).
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "?" }
        let layout = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layout.withUnsafeBytes { bytes in
            UCKeyTranslate(bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress, UInt16(keyCode),
                           UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                           OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return "?" }
        return String(utf16CodeUnits: characters, count: length).uppercased()
    }
}

/// Registers the shortcuts with macOS and remembers the person's own choice of keys.
@MainActor
final class Shortcuts: ObservableObject {
    @Published private(set) var isOn: Bool
    @Published private(set) var combos: [ShortcutAction: KeyCombo] = [:]
    /// Keys that macOS wouldn't give us, because another app has them.
    @Published private(set) var taken: Set<ShortcutAction> = []
    /// VoiceOver uses ⌃⌥⌘ and a letter to move around, and people who can't see the screen need those keys.
    @Published var voiceOverIsOn = false {
        didSet { if voiceOverIsOn != oldValue { register() } }
    }
    private var voiceOver: NSKeyValueObservation?
    /// The phone is being looked for: the same keys pressed again do nothing more.
    var isLooking = false

    var perform: (ShortcutAction) -> Void = { _ in }
    private let defaults: UserDefaults
    private var registered: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var started = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
        isOn = defaults.object(forKey: "shortcutsOn") as? Bool ?? true
        for action in ShortcutAction.allCases {
            switch defaults.string(forKey: action.defaultsKey) {
            case "none":          break                                   // cleared by the person
            case let saved?:      combos[action] = KeyCombo(saved: saved) ?? action.standard
            case nil:             break
            }
        }
        // The others get their standard keys, unless somebody has already given those to something else.
        for action in ShortcutAction.allCases where defaults.string(forKey: action.defaultsKey) == nil {
            if let keys = action.standard, !combos.values.contains(keys) { combos[action] = keys }
        }
    }

    func start() {
        started = true
        voiceOver = NSWorkspace.shared.observe(\.isVoiceOverEnabled, options: [.initial]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.voiceOverIsOn = NSWorkspace.shared.isVoiceOverEnabled }
        }
        register()
    }

    /// The keys to ask macOS for. While VoiceOver runs, the app's standard keys step aside; keys that somebody
    /// chose themselves stay.
    var active: [ShortcutAction: KeyCombo] {
        voiceOverIsOn ? combos.filter { defaults.string(forKey: $0.key.defaultsKey) != nil } : combos
    }

    func setOn(_ on: Bool) {
        isOn = on
        defaults.set(on, forKey: "shortcutsOn")
        register()
    }

    /// nil removes the shortcut. Returns false when these keys can't be used.
    @discardableResult
    func set(_ combo: KeyCombo?, for action: ShortcutAction) -> Bool {
        if let combo {
            guard combo.isUsable, !combos.contains(where: { $0.key != action && $0.value == combo }) else { return false }
        }
        combos[action] = combo
        defaults.set(combo?.saved ?? "none", forKey: action.defaultsKey)
        register()
        return true
    }

    func reset() {
        for action in ShortcutAction.allCases {
            combos[action] = action.standard
            defaults.removeObject(forKey: action.defaultsKey)
        }
        register()
    }

    /// While new keys are being typed, the old ones must not fire.
    func pause() { unregister() }
    func resume() { register() }

    private func unregister() {
        for key in registered { UnregisterEventHotKey(key) }
        registered = []
    }

    private func register() {
        unregister()
        taken = []
        guard started, isOn else { return }
        installHandler()
        for (action, combo) in active {
            var key: EventHotKeyRef?
            let id = EventHotKeyID(signature: 0x504D4952, id: action.rawValue) // "PMIR"
            let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, id, GetApplicationEventTarget(), 0, &key)
            if status == noErr, let key { registered.append(key) } else { taken.insert(action) }
        }
    }

    private func installHandler() {
        guard handler == nil else { return }
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, let context, let action = ShortcutAction(rawValue: id.id) else { return noErr }
            let shortcuts = Unmanaged<Shortcuts>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { shortcuts.perform(action) } // Carbon calls this on the main thread
            return noErr
        }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}

extension AppState {
    func connectShortcuts() {
        shortcuts.perform = { [weak self] action in self?.perform(action) }
        shortcuts.start()
    }

    func perform(_ action: ShortcutAction) {
        switch action {
        case .mirror:
            if reconnecting != nil { cancelReconnect() }
            else if isMirroring { stopMirroring() }
            else { mirror() }
        case .screenshot:
            takeScreenshot()
        case .record:
            if recordingWanted { stopRecording() } else { startRecording() }
        default:
            guard let tool = action.tool, !shortcuts.isLooking else { return }
            // Without the panel or a mirror, nobody has looked which phone is there now. Ending something needs no phone,
            // and neither does the window with the captures.
            guard tool != .captures, mirroredSerial == nil, self.tool(tool)?.isOn == false else { return use(tool) }
            shortcuts.isLooking = true
            Task {
                await adbStart?.value // the app may have started a moment ago
                await refresh()
                shortcuts.isLooking = false
                use(tool)
            }
        }
    }
}

// MARK: - Settings

struct ShortcutsView: View {
    @ObservedObject var shortcuts: Shortcuts

    var body: some View {
        SettingsGroup("Keys that work in every app") {
            SettingSwitch("Use shortcuts in every app", "Also while the panel is closed.", icon: "keyboard.fill", tint: .gray,
                          isOn: Binding(get: { shortcuts.isOn }, set: shortcuts.setOn), first: true)
            ForEach(ShortcutAction.allCases) { action in
                SettingRow(action.title, icon: action.symbol, tint: action.tint) {
                    ShortcutField(shortcuts: shortcuts, action: action)
                }.disabled(!shortcuts.isOn)
            }
        }
        if !shortcuts.taken.isEmpty {
            Label("Another app already uses \(shortcuts.taken.compactMap { shortcuts.combos[$0]?.label }.sorted().joined(separator: ", ")). Choose different keys.",
                  systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Color.caution)
        }
        if shortcuts.voiceOverIsOn, shortcuts.isOn, shortcuts.active != shortcuts.combos {
            Label("VoiceOver is on and needs the standard keys, so they are paused here. Keys you choose yourself work.",
                  systemImage: "accessibility").font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        HStack(alignment: .top) {
            Text("Click a shortcut, then press the new keys, with at least two of ⌘ ⌥ ⌃. Press Delete to remove it. Phone Mirror only notices these keys and can’t see what you type.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Reset") { shortcuts.reset() }
        }
    }
}

/// Shows the keys; after a click it waits for new ones.
struct ShortcutField: View {
    @ObservedObject var shortcuts: Shortcuts
    let action: ShortcutAction
    @StateObject private var recorder = Recorder()

    @MainActor
    final class Recorder: ObservableObject {
        @Published var listening = false
            // Whoever goes to another app has forgotten about it, and the shortcuts have to work there.
            leaving = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop(shortcuts) }
            }
        private var monitor: Any?, leaving: NSObjectProtocol?

        func listen(for action: ShortcutAction, in shortcuts: Shortcuts) {
            guard !listening else { return stop(shortcuts) }
            shortcuts.pause()
            listening = true
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
                guard let self else { return event }
                guard event.type == .keyDown else { // a click anywhere else: never mind
                    self.stop(shortcuts)
                    return event
                }
                let plain = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
                if plain, Int(event.keyCode) == kVK_Escape { self.stop(shortcuts); return nil }
                if plain, Int(event.keyCode) == kVK_Delete { shortcuts.set(nil, for: action); self.stop(shortcuts); return nil }
                if shortcuts.set(KeyCombo(event: event), for: action) { self.stop(shortcuts) } else { NSSound.beep() }
                return nil
            if let leaving { NotificationCenter.default.removeObserver(leaving) }
            leaving = nil
            }
        }

        func stop(_ shortcuts: Shortcuts) {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard listening else { return }
            listening = false
            shortcuts.resume()
        }
    }

    var body: some View {
        Button { recorder.listen(for: action, in: shortcuts) } label: {
            Text(recorder.listening ? "Press keys…" : shortcuts.combos[action]?.label ?? "None")
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(recorder.listening ? Color.accentColor : .primary)
                .frame(minWidth: 88).frame(height: 25)
                .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Color.accentColor.opacity(recorder.listening ? 0.9 : 0), lineWidth: 1.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(ControlPress())
        .accessibilityLabel("Shortcut to \(action.title.lowercased())")
        .accessibilityValue(recorder.listening ? "Press keys…" : shortcuts.combos[action]?.label ?? "None")
        .onDisappear { recorder.stop(shortcuts) }
    }
}
