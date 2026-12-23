import SwiftUI

/// Mac windows: Mini Mirror, Android apps in the Dock, and workspaces.
@MainActor
final class MacTools: ToolArea {
    let defaults: UserDefaults
    let icons: AppIcons
    let mini: MiniMirror
    let dock: DockApps

    // App windows (PhoneWindows.swift, WindowPlaces.swift)
    /// The windows whose picture has arrived.
    var shownWindows: Set<UUID> = []
    /// Why a window is being closed by the app itself.
    var refusals: [UUID: AppRefusal] = [:]
    /// How long after its start an app is looked for on the phone's displays.
    var lookAfter = Duration.seconds(5)
    /// Windows the phone took with it, to be offered again.
    @Published var lost: [LostWindow] = []
    var lastFrames: [UUID: WindowPlace] = [:]
    var lostMessage: Task<Void, Never>?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        // Tests have settings of their own, and must not write into the person's folders either.
        let caches = defaults === UserDefaults.standard ? AppIcons.cacheFolder
            : FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-icons-\(UUID().uuidString)")
        icons = AppIcons(folder: caches) { PhoneProfiles(defaults: defaults).id(for: $0) }
        mini = MiniMirror(defaults: defaults)
        dock = DockApps(defaults: defaults)
        mini.onChange = { [weak self] in self?.objectWillChange.send() }
    }

    /// The apps the person chose to keep on this Mac. Only their icons are saved on its disk.
    func keptApps(_ state: AppState) -> Set<String> { Set(state.favorites.map(\.package) + dock.launchers.map(\.app.package)) }

    func quit(_ state: AppState) {
        lostMessage?.cancel()
        mini.quit()
        dock.quit()
        icons.stop()
    }

    func tools(for state: AppState) -> [Tool] {
        let hasPhone = state.isMirroring || state.currentPhone?.isReady == true
        return [
            Tool(id: .miniMirror, title: "Mini Mirror", symbol: "pip", tint: .indigo,
                 help: mini.isOpen ? (mini.withMirror ? "Go back to the big mirror" : "Close Mini Mirror")
                     : hasPhone ? "Your phone in a small window that stays in a corner" : "Connect your phone first",
                 isOn: mini.isOpen, isEnabled: mini.isOpen || (state.adb != nil && hasPhone && !state.isBusy)) { [weak self, weak state] in
                if let state { self?.mini.toggle(state) }
            },
            Tool(id: .dockApps, title: "Dock Apps", symbol: "dock.arrow.down.rectangle", tint: .purple,
                 help: "Phone apps with their own icon in the Dock and in Spotlight") { [weak self, weak state] in
                if let state { self?.dock.show(state) }
            },
        ]
    }

    func appStarted(_ state: AppState) { dock.started(state) }
    func mirrorChanged(_ state: AppState) { mini.mirrorChanged(state) }
    var isBusy: Bool { mini.isOpen || dock.opening.isBusy || dock.adding != nil }
    var hidesToolbar: Bool { mini.hidesMirror }
}

/// This area's part of the Settings window.
struct MacToolsSettings: View {
    @ObservedObject var mac: MacTools

    var body: some View { EmptyView() }
}
