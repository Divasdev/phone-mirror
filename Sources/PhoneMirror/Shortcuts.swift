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
    var id: Self { self }

    var title: String {
        switch self {
        case .mirror:     return "Start or stop mirroring"
        case .screenshot: return "Take a screenshot"
        case .record:     return "Start or stop recording"
        }
    }
    var symbol: String {
        switch self {
        case .mirror:     return "rectangle.on.rectangle"
        case .screenshot: return "camera"
        case .record:     return "record.circle"
        }
    }
    var tint: Color {
        switch self {
        case .mirror:     return .blue
        case .screenshot: return .green
        case .record:     return .red
        }
    }
    var defaultsKey: String { "shortcut.\(rawValue)" }

    var standard: KeyCombo {
        let modifiers = UInt32(controlKey | optionKey | cmdKey)
        switch self {
        case .mirror:     return KeyCombo(keyCode: UInt32(kVK_ANSI_M), modifiers: modifiers)
        case .screenshot: return KeyCombo(keyCode: UInt32(kVK_ANSI_S), modifiers: modifiers)
        case .record:     return KeyCombo(keyCode: UInt32(kVK_ANSI_R), modifiers: modifiers)
        }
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
            case nil:             combos[action] = action.standard
            }
        }
    }

    func start() {
        started = true
        register()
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
        for (action, combo) in combos {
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
                  systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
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
        private var monitor: Any?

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
        .accessibilityValue(shortcuts.combos[action]?.label ?? "None")
        .onDisappear { recorder.stop(shortcuts) }
    }
}
