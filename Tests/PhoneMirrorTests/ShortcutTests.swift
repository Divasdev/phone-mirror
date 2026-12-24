import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import PhoneMirror

@Test func shortcutsNeverSwallowNormalTyping() {
    let m = UInt32(kVK_ANSI_M)
    #expect(!KeyCombo(keyCode: m, modifiers: 0).isUsable)
    #expect(!KeyCombo(keyCode: m, modifiers: UInt32(shiftKey)).isUsable)
    #expect(!KeyCombo(keyCode: m, modifiers: UInt32(cmdKey)).isUsable)            // ⌘M is "minimise"
    #expect(!KeyCombo(keyCode: m, modifiers: UInt32(cmdKey | shiftKey)).isUsable)
    #expect(KeyCombo(keyCode: m, modifiers: UInt32(cmdKey | optionKey)).isUsable)
    #expect(!KeyCombo(keyCode: UInt32(kVK_Command), modifiers: UInt32(cmdKey | optionKey)).isUsable)
    let standard = ShortcutAction.allCases.compactMap(\.standard)
    #expect(standard.allSatisfy(\.isUsable) && standard.count >= 3)
    #expect(Set(standard.map(\.saved)).count == standard.count)
    #expect(ShortcutAction.mirror.standard?.label.hasPrefix("⌃⌥⌘") == true)
}

@Test func savedShortcutsAreReadStrictly() throws {
    let combo = try #require(ShortcutAction.record.standard)
    #expect(KeyCombo(saved: combo.saved) == combo)
    for bad in ["", "46", "46-", "-46-6400", "a-b", "46-0", "999-6400"] { #expect(KeyCombo(saved: bad) == nil) }
}

@MainActor
@Test func shortcutsAreRememberedAndNeverSharedByTwoActions() throws {
    let suite = "shortcut-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let shortcuts = Shortcuts(defaults: defaults) // never started: nothing is registered with macOS
    #expect(shortcuts.isOn && shortcuts.combos.count == ShortcutAction.allCases.filter { $0.standard != nil }.count)
    let new = KeyCombo(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(cmdKey | controlKey))
    #expect(shortcuts.set(new, for: .mirror))
    #expect(!shortcuts.set(new, for: .record))
    #expect(shortcuts.set(nil, for: .screenshot))
    shortcuts.setOn(false)

    let again = Shortcuts(defaults: defaults)
    #expect(!again.isOn)
    #expect(again.combos[.mirror] == new && again.combos[.screenshot] == nil && again.combos[.record] == ShortcutAction.record.standard)
    again.reset()
    #expect(Shortcuts(defaults: defaults).combos[.screenshot] == ShortcutAction.screenshot.standard)
}

/// Going to another app in the middle of choosing keys: the shortcuts work there again.
@MainActor
@Test func leavingTheAppEndsTheChoiceOfKeys() throws {
    let suite = "shortcut-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let shortcuts = Shortcuts(defaults: defaults), field = ShortcutField.Recorder() // never started: nothing is registered with macOS
    let before = shortcuts.combos
    for _ in 1...2 {
        field.listen(for: .record, in: shortcuts)
        #expect(field.listening)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
        #expect(!field.listening && shortcuts.combos == before)
    }
}

/// Somebody who updates keeps their own keys, also when a new action would like to have the same ones.
@MainActor
@Test func newActionsNeverTakeKeysThatAreInUse() throws {
    let suite = "shortcut-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let wanted = try #require(ShortcutAction.miniMirror.standard)
    defaults.set(wanted.saved, forKey: ShortcutAction.record.defaultsKey)
    let shortcuts = Shortcuts(defaults: defaults)
    #expect(shortcuts.combos[.record] == wanted && shortcuts.combos[.miniMirror] == nil)
    #expect(ShortcutAction.allCases.map(\.rawValue) == Array(1...UInt32(ShortcutAction.allCases.count))) // saved by number
}

/// ⌃⌥⌘ and a letter are VoiceOver's own keys: ours step aside while it runs, except those that somebody chose.
@MainActor
@Test func theStandardKeysStepAsideForVoiceOver() throws {
    let suite = "shortcut-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let shortcuts = Shortcuts(defaults: defaults) // never started: nothing is registered with macOS
    #expect(shortcuts.active == shortcuts.combos)
    let own = KeyCombo(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey | controlKey))
    #expect(shortcuts.set(own, for: .mirror))
    shortcuts.voiceOverIsOn = true
    #expect(shortcuts.active == [.mirror: own])
    shortcuts.voiceOverIsOn = false
    #expect(shortcuts.active == shortcuts.combos && shortcuts.combos.count > 1)
}
