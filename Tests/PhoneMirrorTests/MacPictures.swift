import AppKit
import SwiftUI
import Testing
@testable import PhoneMirror

/// Pictures of the windows in this area, for looking at them:
///   PHONEMIRROR_SNAPSHOTS=/some/folder PHONEMIRROR_SNAPSHOT_LOOK=dark swift test --filter pictureOfTheMac
@MainActor
enum MacPictures {
    static var folder: String? { ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"] }

    static let names = ["Chat", "Maps", "Kalender & Termine", "Music", "Photos", "Notes", "Mail", "Banking für Geschäftskunden Plus", "Clock", "Browser", "Radio"]
    static let apps = names.enumerated().map { PhoneApp(name: $1, package: "com.example.app\($0)", builtIn: false) }

    static func state() throws -> AppState {
        let state = AppState(defaults: try #require(UserDefaults(suiteName: "pictures-\(UUID())")), shareOptions: { nil },
                             tools: (ADB(executable: URL(fileURLWithPath: "/usr/bin/false")), URL(fileURLWithPath: "/usr/bin/false")))
        state.presentError = { _ in }
        state.devices = [Device(serial: "PICTURE", state: "device", model: "Pixel_8", connection: .usb)]
        // Most have an icon, some keep their letter.
        for (index, app) in apps.enumerated() where index % 4 != 3 { state.mac.icons.put(icon(index), for: app.package) }
        return state
    }

    /// Made-up icons: a gradient with a white sign, and a round one with a shape of its own.
    static func icon(_ index: Int) -> AppIcons.Picture {
        let colours: [UInt32] = [0xFF1A73E8, 0xFF34A853, 0xFFEA4335, 0xFF8E24AA, 0xFFF9AB00, 0xFF00897B]
        let signs = ["M30,38h48v26h-34l-14,12z", "M54,28c-12,0 -20,9 -20,20c0,14 20,32 20,32s20,-18 20,-32c0,-11 -8,-20 -20,-20z", "M34,34h40v40h-40z",
                     "M54,30a24,24 0 1,0 0.1,0z", "M30,70l16,-24l12,16l8,-10l12,18z"]
        let gradient = IconGradient(stops: [.init(at: 0, color: colours[index % 6]), .init(at: 1, color: colours[(index + 1) % 6])], isRadial: false,
                                    start: nil, end: nil, center: nil, radius: nil, angle: 270)
        var sign = IconVector.Shape(path: IconPath.path(signs[index % 5])!)
        sign.fill = .color(0xFFFFFFFF)
        let front = IconDrawing.vector(.init(size: CGSize(width: 108, height: 108), alpha: 1, tint: nil, parts: [.shape(sign)]))
        let drawing: IconDrawing = index == 5 ? .layers([.init(drawing: .shape(.gradient(gradient), oval: true, radius: 0), edges: IconEdges(left: IconEdge(nil), top: IconEdge(nil), right: IconEdge(nil), bottom: IconEdge(nil)), width: nil, height: nil)])
            : .adaptive(back: .shape(.gradient(gradient), oval: false, radius: 0), front: front)
        let icon = IconPainter.icon(drawing, size: 256)!
        return .init(image: icon.image, fillsSquare: icon.fillsSquare)
    }

    static func save<Content: View>(_ view: Content, _ state: AppState, as name: String, width: CGFloat? = nil, size: NSSize? = nil, wait: Double = 0.4) async throws {
        guard let folder else { return }
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.environmentObject(state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width ?? 400, height: 600), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOT_LOOK"] == "light" ? .aqua : .darkAqua)
        window.contentView = host
        window.setContentSize(size ?? host.fittingSize)
        window.orderBack(nil)
        try await Task.sleep(for: .seconds(wait))
        window.setContentSize(size ?? host.fittingSize)
        host.layoutSubtreeIfNeeded()
        try savePicture(of: window, to: URL(fileURLWithPath: folder).appendingPathComponent(name))
        window.close()
    }
}

@MainActor
@Test(.timeLimit(.minutes(2))) func pictureOfTheMacAppsPage() async throws {
    guard MacPictures.folder != nil else { return }
    let state = try MacPictures.state()
    state.phoneApps = ("PICTURE", MacPictures.apps)
    for app in MacPictures.apps.prefix(3) { state.toggleFavorite(app) }
    try await MacPictures.save(MenuContent(page: .apps), state, as: "mac-apps.png")
    try await MacPictures.save(MenuContent(), state, as: "mac-panel-3.png")
    for app in MacPictures.apps[3..<8] { state.toggleFavorite(app) }
    state.phoneWindows = [PhoneWindow(content: .app(MacPictures.apps[1]), serial: "PICTURE")]
    state.mac.lost = [LostWindow(app: MacPictures.apps[2], serial: "PICTURE", shape: .phone, place: nil, openedAt: Date(), at: Date())]
    try await MacPictures.save(MenuContent(), state, as: "mac-panel-8.png")
}
