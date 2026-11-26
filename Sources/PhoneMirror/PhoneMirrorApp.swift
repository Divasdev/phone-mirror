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
        .menuBarExtraStyle(.menu) // a normal dropdown menu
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

/// The dropdown menu itself.
struct MenuContent: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        // --- A newer version: first thing in the menu, until it is installed ---
        if let update = state.availableUpdate {
            Button("⬆️ Update to Phone Mirror \(update.version)…") { state.showUpdateWindow() }
            Divider()
        }

        // --- Status ---
        Text(state.statusText)
        if let battery = state.battery {
            Text(battery.menuLine)
        }
        if let mirroring = state.mirroringLine {
            Text(mirroring)
        }
        if let recording = state.recordingFile {
            Text("🔴 Recording into Movies: \(recording.lastPathComponent)")
        }
        if state.mirroringInPocketMode {
            Text("🌙 Pocket mode: the phone’s screen is off. Don’t press its power button.")
            Text("     Stopping the mirror locks the phone.")
        }
        if state.wirelessActive {
            Text("⚠️ Wireless debugging is ON – only use on your home Wi-Fi")
        }
        if state.isOnHotspot {
            Text("📶 Mac is using your phone’s data while on hotspot")
        }

        // --- Connection quality (measured only while this menu is open) ---
        if let quality = state.quality {
            Text(quality.summaryLine)
            if let bandLine = quality.bandLine {
                Text(bandLine)
            }
            if quality.needsTip {
                Text("💡 Switch to 5 GHz or use Hotspot mode")
            }
        } else if state.isCheckingQuality {
            Text("Connection: checking…")
        }
        if let busy = state.busyMessage {
            Text("⏳ \(busy)")
        }

        Divider()

        // --- Main actions ---
        Button(state.isMirroring ? "Mirroring…" : "Mirror Phone") { state.mirror() }
            .keyboardShortcut("m")
            .disabled(state.isMirroring || state.isBusy || !state.toolsFound)
        Button("Stop Mirroring") { state.stopMirroring() }
            .disabled(!state.isMirroring)
        // Copy files both ways. (Files can also be dropped straight onto the mirror window.)
        Button("Phone Files (drag & drop)…") { state.showFiles() }
            .keyboardShortcut("f")
            .disabled(state.adb == nil)

        Divider()

        // --- The phone's screen and apps ---
        Button("Take Screenshot") { state.takeScreenshot() }
            .keyboardShortcut("s")
            .disabled(state.adb == nil || state.isBusy)
        if state.recordingWanted {
            Button("Stop Recording") { state.stopRecording() }
                .keyboardShortcut("r")
        } else {
            Button("Record the Phone’s Screen") { state.startRecording() }
                .keyboardShortcut("r")
                .disabled(!state.toolsFound || state.isBusy)
        }
        if let capture = state.lastCapture {
            Button("Show “\(capture.lastPathComponent)” in Finder") { state.showLastCapture() }
        }
        Menu("Open an App on the Phone") {
            AppsMenu()
        }
        .disabled(!state.toolsFound)

        Divider()

        // --- Wireless ---
        Button("Pair Without Cable (Android 11+)…") { state.showPairing() }
            .disabled(state.adb == nil)
        Button("Go Wireless (home Wi-Fi)") { state.goWireless() }
            .disabled(!state.hasUSBDevice || state.isBusy)
        Menu("Hotspot Mode (direct link)") {
            Text("Fastest wireless option: phone → Mac directly.")
            Text("1. On your phone, turn on Hotspot (5 GHz band if available)")
            Text("2. On this Mac, join the phone’s hotspot Wi-Fi")
            Text("3. Click “Connect via Hotspot” below")
            Text("   If it fails: plug in the USB cable once and click it again")
            Divider()
            Button("Connect via Hotspot") { state.connectHotspot() }
                .disabled(state.isBusy)
            Divider()
            Text("Note: your Mac uses the phone’s mobile data while on its hotspot.")
        }
        Button("Disconnect Wireless") { state.disconnectWireless() }
            .disabled(!state.wirelessActive || state.isBusy)

        Divider()

        // --- Quick Share (phone → Mac, no cable and no USB debugging needed) ---
        Toggle("Receive with Quick Share", isOn: $state.quickShareOn)
        if let line = state.quickShareLine {
            Text(line)
        }

        Divider()

        // --- Quality (radio choices) ---
        Picker("Quality", selection: $state.preset) {
            ForEach(QualityPreset.allCases) { preset in
                Text(preset.title).tag(preset)
            }
        }
        .pickerStyle(.inline)

        Divider()

        // --- Options (checkmarks) ---
        Toggle("Pocket mode (phone screen off, use it from the Mac)", isOn: $state.pocketMode)
        Toggle("Mirror window always on top", isOn: $state.alwaysOnTop)
        Toggle("Stay awake while charging", isOn: $state.stayAwake)
        Toggle("Real keyboard mode", isOn: $state.realKeyboard)
        Toggle("Audio", isOn: $state.audio)
        Toggle("Show FPS (menu bar + menu)", isOn: $state.showFPS)

        Divider()

        Toggle("Auto-disable wireless when I quit", isOn: $state.autoDisableWirelessOnQuit)
        Toggle("Launch at login", isOn: Binding(
            get: { state.launchAtLogin },
            set: { state.setLaunchAtLogin($0) }))
        // Once a day: "a copy of Phone Mirror was used", the app and macOS version. See UsageCount.swift.
        Toggle("Send anonymous usage count", isOn: $state.usageCountOn)
        // Once a day: reads phonemirror.in/version.json, sends nothing about you. See UpdateCheck.swift.
        Toggle("Tell me about new versions", isOn: $state.updateCheckOn)

        Divider()

        Button("Getting Started…") { state.showSetup() }
        Button("A Note from Divas…") { ThankYouWindowController.shared.show() }
        if state.lastError != nil {
            Button("Show details of last error…") { state.showLastErrorDetails() }
        }
        Button("Show scrcpy output…") { state.showScrcpyOutput() }

        Divider()

        // Looks at phonemirror.in right now. Nothing is downloaded or installed by the app: the
        // update window's button opens the download page in the browser.
        Text("Phone Mirror \(AppState.appVersion)")
        Button("Check for Updates…") { state.checkForUpdatesNow() }
            .disabled(state.isBusy)

        Divider()

        Button("Quit Phone Mirror") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// "Open an App on the Phone": the phone's apps, once they have been loaded. Loading is a
/// click, not automatic, because it asks the phone for every app's name (a few seconds).
struct AppsMenu: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        if state.isLoadingApps {
            Text("⏳ Reading the phone’s apps…")
        } else if let apps = state.appsForCurrentPhone {
            let installed = apps.filter { !$0.builtIn }
            let builtIn = apps.filter(\.builtIn)
            ForEach(installed) { app in
                Button(app.name) { state.openApp(app) }
            }
            if !builtIn.isEmpty {
                if !installed.isEmpty { Divider() }
                Menu("Came with the phone") {
                    ForEach(builtIn) { app in
                        Button(app.name) { state.openApp(app) }
                    }
                }
            }
            Divider()
            Text(state.isMirroring ? "The app opens in the mirror." : "The mirror starts with the app on screen.")
            Button("Read the List Again") { state.loadApps() }
        } else if state.currentPhone == nil {
            Text("Connect your phone first.")
        } else {
            Button("Load the Phone’s Apps") { state.loadApps() }
            Text("Takes a few seconds; the list stays until you quit.")
        }
    }
}
