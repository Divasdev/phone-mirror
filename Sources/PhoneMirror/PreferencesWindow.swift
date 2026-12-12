import SwiftUI

@MainActor
final class PreferencesWindow {
    static let shared = PreferencesWindow()
    private lazy var window: NSWindow = {
        let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 570),
                                 styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Phone Mirror Settings"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: PreferencesView().environmentObject(AppState.shared))
        window.setContentSize(NSSize(width: 480, height: 570))
        window.center()
        return window
    }()
    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}

struct PreferencesView: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        Form {
            Section("Mirroring") {
                Group {
                    Toggle("Mirror window always on top", isOn: $state.alwaysOnTop)
                    Toggle("Stay awake while charging", isOn: $state.stayAwake)
                    Toggle("Real keyboard mode", isOn: $state.realKeyboard)
                    Toggle("Audio", isOn: $state.audio)
                    Toggle("Show FPS in the menu bar", isOn: $state.showFPS)
                }.disabled(!state.canChangeStream)
                StreamNotice()
                if !state.recordingActive {
                    Text("Always on top and Pocket mode restart a running mirror immediately. Audio uses extra bandwidth over Wi-Fi.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("General") {
                Toggle("Launch at login", isOn: Binding(get: { state.launchAtLogin }, set: state.setLaunchAtLogin))
                Toggle("Auto-disable wireless when I quit", isOn: $state.autoDisableWirelessOnQuit)
                Toggle("Send anonymous usage count", isOn: $state.usageCountOn)
                Text("Counts installs, opens, mirroring and Quick Share use with a random identifier, app version, macOS version and chip type. No phone or file details.")
                    .font(.callout).foregroundStyle(.secondary)
                Toggle("Tell me about new versions", isOn: $state.updateCheckOn)
                HStack {
                    Text("Phone Mirror \(AppState.appVersion)").foregroundStyle(.secondary)
                    Spacer()
                    Button("Check for Updates…") { state.checkForUpdatesNow() }.disabled(state.isBusy)
                }
            }
            Section("Help") {
                HStack {
                    Button("Getting Started…") { state.showSetup() }
                    Button("A Note from Divas…") { ThankYouWindowController.shared.show() }
                }
                HStack {
                    Button("Show scrcpy output…") { state.showScrcpyOutput() }
                    if state.lastError != nil {
                        Button("Last error details…") { state.showLastErrorDetails() }
                    }
                }
            }
        }.formStyle(.grouped).frame(minWidth: 460, minHeight: 430)
    }
}
