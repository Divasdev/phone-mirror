import SwiftUI

/// Mac windows: Mini Mirror, Android apps in the Dock, and workspaces.
@MainActor
final class MacTools: ToolArea {
    let defaults: UserDefaults
    let icons: AppIcons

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
    }

    /// The apps the person chose to keep on this Mac. Only their icons are saved on its disk.
    func keptApps(_ state: AppState) -> Set<String> { Set(state.favorites.map(\.package)) }

    func quit(_ state: AppState) {
        lostMessage?.cancel()
        icons.stop()
    }

    func tools(for state: AppState) -> [Tool] { [] }
}

/// This area's part of the Settings window.
struct MacToolsSettings: View {
    @ObservedObject var mac: MacTools

    var body: some View { EmptyView() }
}
