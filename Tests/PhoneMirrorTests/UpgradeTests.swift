import Foundation
import Testing
@testable import PhoneMirror

/// Version 1.6.2 is what people have. They come straight to 2.0, so their choices must still be there.
/// The names and values below are the ones 1.6.2 (build 17) wrote; they never change here.
@MainActor
@Suite struct UpgradeTests {
    private func started(from saved: [String: Any]) throws -> (state: AppState, defaults: UserDefaults, done: () -> Void) {
        let suite = "upgrade-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        saved.forEach { defaults.set($1, forKey: $0) }
        return (AppState(defaults: defaults, shareOptions: { nil }), defaults, { defaults.removePersistentDomain(forName: suite) })
    }

    @Test func everyChoiceOf162SurvivesTheUpgrade() throws {
        let id = UUID().uuidString
        let (state, defaults, done) = try started(from: [
            "settingsVersion": 2, "preset": "smooth", "pocketMode": true, "stayAwake": false, "realKeyboard": true,
            "audio": true, "showFPS": true, "alwaysOnTop": true, "autoDisableWirelessOnQuit": false,
            "quickShareReceive": true, "lastPhoneIP": "192.168.1.23", "lastWasHotspot": true,
            "usageCountOn": false, "updateCheckOn": false, "usageCountID": id, "usageCountInstallSent": true, "thankYouShown": true,
        ])
        defer { done() }
        #expect(state.preset == .smooth && state.pocketMode && !state.stayAwake && state.realKeyboard)
        #expect(state.audio && state.showFPS && state.alwaysOnTop && !state.autoDisableWirelessOnQuit)
        #expect(state.visibility == .always && state.savedIP == "192.168.1.23" && state.lastWasHotspot)
        // Whoever said no to counting and to update checks has still said no.
        #expect(!state.usageCountOn && !state.updateCheckOn)
        #expect(!state.isFirstLaunch) // no setup window for somebody who already uses the app
        #expect(defaults.string(forKey: "usageCountID") == id || defaults.string(forKey: "usageCountID") == nil)
        #expect(defaults.bool(forKey: ThankYouNote.shownKey))
    }

    /// 1.6.3 only added a note about the next big version. The last three are what 1.7 saved on the Mac it was tried on.
    @Test func everyChoiceOf163SurvivesTheUpgrade() throws {
        let today = UsageCount.day(Date())
        let (state, defaults, done) = try started(from: [
            "settingsVersion": 2, "preset": "best", "pocketMode": true, "bigUpdateNoteShown": true, "thankYouShown": true, "updateSnoozedBuild": 18,
            "supportAskedDay": today, "supportPageOpened": true,
            "favoriteApps": (1...5).map { ["name": "App \($0)", "package": "com.example.app\($0)"] },
        ])
        defer { done() }
        #expect(state.preset == .best && state.pocketMode && !state.isFirstLaunch)
        #expect(state.favorites.map(\.package) == (1...5).map { "com.example.app\($0)" })
        #expect(!state.support.isDue && defaults.bool(forKey: SupportAsk.openedKey)) // asked today: a week of quiet
        #expect(state.support.isOffered && !state.support.isSupporter)
    }

    @Test func whoeverHasSupportedIsNotAskedAgainAfterTheUpgrade() throws {
        let (state, _, done) = try started(from: ["settingsVersion": 2, "preset": "auto", "thankYouShown": true, "supporter": true, "supportAskedDay": "2026-01-01"])
        defer { done() }
        #expect(state.support.isSupporter && !state.support.isDue)
    }

    @Test(arguments: ["auto", "lowLatency", "smooth", "lowLag", "best"])
    func everyVideoQualityOf162StillExists(_ saved: String) throws {
        let (state, _, done) = try started(from: ["settingsVersion": 2, "preset": saved])
        defer { done() }
        #expect(state.preset.rawValue == saved)
    }

    @Test func theUpgradeSwitchesOnNothingThatReadsPrivateThings() throws {
        let (state, _, done) = try started(from: ["settingsVersion": 2, "preset": "auto"])
        defer { done() }
        #expect(!state.phoneAlertsOn)             // the phone's notifications
        #expect(state.visibility == .off)         // Quick Share
        #expect(!state.areas.contains { $0.isBusy })
        // The panel and the toolbar start with the usual tools.
        #expect(state.placement[.panel] == ToolPlacement.Place.panel.standard)
    }

    @Test func aDamagedSettingsFileDoesNotStopTheApp() throws {
        let (state, _, done) = try started(from: [
            "settingsVersion": "two", "preset": 7, "pocketMode": "perhaps", "lastPhoneIP": "8.8.8.8", "favoriteApps": ["x"],
            "phoneProfiles": [1, 2], "panelTools": "files", "shortcut.1": "🙂", "phoneAlertsMuted": 3, "usageCountSentDays": "never",
        ])
        defer { done() }
        #expect(state.preset == .auto && state.savedIP == nil && state.favorites.isEmpty)
        #expect(state.placement[.panel] == ToolPlacement.Place.panel.standard)
        #expect(state.shortcuts.combos[.mirror] == ShortcutAction.mirror.standard)
    }
}
