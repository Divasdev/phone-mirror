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
        AppState.shared.start()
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

/// "Open an App on the Phone": the phone's apps, once they have been loaded. Loading is a
/// click, not automatic, because it asks the phone for every app's name (a few seconds).
struct AppsMenu: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        if state.isLoadingApps {
            Text("Loading apps…")
        } else if let apps = state.appsForCurrentPhone {
            let installed = apps.filter { !$0.builtIn }
            let builtIn = apps.filter(\.builtIn)
            ForEach(installed) { app in
                Button(app.name) { state.launchApp(app) }
            }
            if !builtIn.isEmpty {
                if !installed.isEmpty { Divider() }
                Menu("System Apps") {
                    ForEach(builtIn) { app in
                        Button(app.name) { state.launchApp(app) }
                    }
                }
            }
            Divider()
            Picker("Open Apps In", selection: $state.appsInOwnWindow) {
                Text("Their Own Mac Window").tag(true)
                Text("The Mirror").tag(false)
            }
            Picker("Window Shape", selection: $state.appWindowShape) {
                ForEach(AppWindowShape.allCases) { Text($0.title).tag($0) }
            }.disabled(!state.appsInOwnWindow)
            if !state.phoneWindows.isEmpty {
                Button("Close All App Windows") { state.closeAllPhoneWindows() }
            }
            Button("Refresh Apps") { state.loadApps() }
        } else if state.currentPhone == nil {
            Text("Connect your phone first.")
        } else {
            Button("Load Phone Apps") { state.loadApps() }
            Text("The list loads once and stays until you quit.")
        }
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
