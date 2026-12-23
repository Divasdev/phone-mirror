import SwiftUI

/// Files and sharing: recent photos, the clipboard, and sending from Finder.
@MainActor
final class ShareTools: ToolArea {
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func tools(for state: AppState) -> [Tool] {
        let phone = state.currentPhone.flatMap { $0.isReady ? $0 : nil }
        return [
            Tool(id: .recentPhotos, title: "Recent Photos", symbol: "photo.on.rectangle.angled", tint: .orange,
                 help: phone == nil ? "Connect your phone to see its newest photos and screenshots."
                                    : "Your phone’s newest photos and screenshots, to drag, copy or save.",
                 isEnabled: phone != nil) { RecentPhotosWindow.shared.show() },
        ]
    }

    func appStarted(_ state: AppState) {
        // Only what a copy of the app that was killed left behind. Nothing else happens at the start.
        DispatchQueue.global(qos: .utility).async { PrivateFolder.removeLeftovers() }
    }

    var isBusy: Bool { RecentPhotos.shared.transfers.isBusy }

    func quit(_ state: AppState) {
        RecentPhotos.shared.quit()
        FileBrowser.shared.windowClosed()
    }
}

/// This area's part of the Settings window.
struct ShareToolsSettings: View {
    @ObservedObject var share: ShareTools

    var body: some View { EmptyView() }
}
