import Combine
import SwiftUI

/// App entry point. A MenuBarExtra puts our icon in the menu bar;
/// LSUIElement in Info.plist hides the Dock icon.
@main
struct PhoneMirrorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(AppState.shared)
                .background(PanelVisibility())
        } label: {
            MenuBarIcon()
        }
        .menuBarExtraStyle(.window)
    }
}

/// The icon in the menu bar. It has a model of its own and doesn't listen to the whole app: macOS keeps a copy of the
/// icon for every desktop, and drawing them all again takes a tenth of a second of work each time (measured 2026-12-24).
struct MenuBarIcon: View {
    @ObservedObject private var model = MenuBarIconModel.shared

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: model.look.symbol)
            if let rate = model.look.rate { Text("\(rate)") }
            if model.look.hasUpdate { Image(systemName: "arrow.down.circle.fill") }
        }
    }
}

@MainActor
final class MenuBarIconModel: ObservableObject {
    static let shared = MenuBarIconModel(.shared)

    struct Look: Equatable {
        var symbol: String
        /// With "Show frame rate in the menu bar" on, while mirroring.
        var rate: Int?
        /// A small arrow, which stays until the update is installed (or the check is switched off).
        var hasUpdate: Bool

        @MainActor init(_ state: AppState) {
            symbol = state.menuBarSymbol
            rate = state.showFPS && state.isMirroring ? state.frameRate.reading?.fps : nil
            hasUpdate = state.availableUpdate != nil
        }
    }

    @Published private(set) var look: Look
    private var rateShownAt = Date.distantPast
    private var changes: AnyCancellable?

    init(_ state: AppState) {
        look = Look(state)
        changes = state.objectWillChange.merge(with: state.frameRate.objectWillChange)
            .receive(on: DispatchQueue.main) // both say "will change": the new values are there a moment later
            .sink { [weak self, weak state] in
                MainActor.assumeIsolated { if let state { self?.update(Look(state)) } }
            }
    }

    /// Only news reaches the menu bar, and another number at most every two seconds.
    func update(_ new: Look, now: Date = Date()) {
        var new = new
        if look.rate != nil, new.rate != nil, now.timeIntervalSince(rateShownAt) < 1.9 { new.rate = look.rate }
        guard new != look else { return }
        if new.rate != look.rate { rateShownAt = now }
        look = new
    }
}

/// Handles app launch and quit.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let previous = Updater.previousProcess() else { return AppState.shared.start() }
        // Just updated: the old version is still closing. Wait for it, then say that it worked.
        Task { @MainActor in
            await Updater.waitForPrevious(previous)
            AppState.shared.start()
            FriendlyError.info("Phone Mirror \(AppState.appVersion) is ready.", "Your settings are as you left them.")
        }
    }

    /// A phone app in the Dock was clicked (DockApps.swift). This can come before the app has finished starting.
    func application(_ application: NSApplication, open urls: [URL]) {
        AppState.shared.mac.dock.open(urls, AppState.shared)
    }

    /// Closing the Phone Files window must not quit the app: it lives in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Runs when you click Quit (or log out): kill scrcpy, maybe turn off wireless.
    func applicationWillTerminate(_ notification: Notification) {
        AppState.shared.cleanupForQuit()
    }
}

/// A MenuBarExtra window can stay mounted while hidden. Observe its actual visibility
/// so a closed panel never keeps polling the phone, even across repeated opens.
private struct PanelVisibility: NSViewRepresentable {
    func makeNSView(context: Context) -> Observer { Observer() }
    func updateNSView(_ view: Observer, context: Context) {}

    final class Observer: NSView {
        private var showing = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            visibilityChanged()
        }

        @objc private func visibilityChanged() {
            let visible = window?.occlusionState.contains(.visible) == true
            guard visible != showing else { return }
            showing = visible
            if visible { AppState.shared.menuOpened() } else { AppState.shared.menuClosed() }
        }
    }
}
