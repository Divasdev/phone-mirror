import SwiftUI

/// Files and sharing: recent photos, the clipboard, and sending from Finder.
@MainActor
final class ShareTools: ToolArea {
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func tools(for state: AppState) -> [Tool] { [] }
}

/// This area's part of the Settings window.
struct ShareToolsSettings: View {
    @ObservedObject var share: ShareTools

    var body: some View { EmptyView() }
}
