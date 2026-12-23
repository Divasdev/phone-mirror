import SwiftUI

/// App entry point. A MenuBarExtra puts our icon in the menu bar;
/// LSUIElement in Info.plist hides the Dock icon.
@main
struct PhoneMirrorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var state = AppState.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(state)
                .background(PanelVisibility())
        } label: {
            // With "Show FPS" on, the live frame rate appears next to the icon. A newer version adds
            // a small arrow, which stays until the update is installed (or the check is switched off).
            HStack(spacing: 3) {
                Image(systemName: state.menuBarSymbol)
                if state.showFPS, state.isMirroring, let fps = state.fps {
                    Text("\(fps.fps)")
                }
                if state.availableUpdate != nil {
                    Image(systemName: "arrow.down.circle.fill")
                }
            }
        }
        .menuBarExtraStyle(.window)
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
