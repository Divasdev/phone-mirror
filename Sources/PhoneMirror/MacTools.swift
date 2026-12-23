import SwiftUI

/// Mac windows: Mini Mirror, Android apps in the Dock, and workspaces.
@MainActor
final class MacTools: ToolArea {
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func tools(for state: AppState) -> [Tool] { [] }
}

/// This area's part of the Settings window.
struct MacToolsSettings: View {
    @ObservedObject var mac: MacTools

    var body: some View { EmptyView() }
}
