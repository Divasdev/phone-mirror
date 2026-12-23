import SwiftUI

/// Capture: text on the screen, presentations, screenshots and recordings, and the phone as a camera.
@MainActor
final class CaptureTools: ToolArea {
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func tools(for state: AppState) -> [Tool] { [] }
}

/// This area's part of the Settings window.
struct CaptureToolsSettings: View {
    @ObservedObject var capture: CaptureTools

    var body: some View { EmptyView() }
}
