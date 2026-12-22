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
    for action in ShortcutAction.allCases { #expect(action.standard.isUsable) }
    #expect(Set(ShortcutAction.allCases.map(\.standard.saved)).count == ShortcutAction.allCases.count)
    #expect(ShortcutAction.mirror.standard.label.hasPrefix("⌃⌥⌘"))
}

@Test func savedShortcutsAreReadStrictly() {
    let combo = ShortcutAction.record.standard
    #expect(KeyCombo(saved: combo.saved) == combo)
    for bad in ["", "46", "46-", "-46-6400", "a-b", "46-0", "999-6400"] { #expect(KeyCombo(saved: bad) == nil) }
}

@MainActor
@Test func shortcutsAreRememberedAndNeverSharedByTwoActions() throws {
    let suite = "shortcut-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let shortcuts = Shortcuts(defaults: defaults) // never started: nothing is registered with macOS
    #expect(shortcuts.isOn && shortcuts.combos.count == 3)
    let new = KeyCombo(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(cmdKey | controlKey))
    #expect(shortcuts.set(new, for: .mirror))
    #expect(!shortcuts.set(new, for: .record))
    #expect(shortcuts.set(nil, for: .screenshot))
    shortcuts.setOn(false)

    let again = Shortcuts(defaults: defaults)
    #expect(!again.isOn)
    #expect(again.combos == [.mirror: new, .record: ShortcutAction.record.standard])
    again.reset()
    #expect(Shortcuts(defaults: defaults).combos[.screenshot] == ShortcutAction.screenshot.standard)
}
