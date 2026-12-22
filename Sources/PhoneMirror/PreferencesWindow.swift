import SwiftUI

@MainActor
final class PreferencesWindow {
    static let shared = PreferencesWindow()
    private lazy var window: NSWindow = {
        let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 494),
                                 styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Phone Mirror Settings"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: PreferencesView().environmentObject(AppState.shared))
        window.setContentSize(NSSize(width: 500, height: 494))
        window.center()
        return window
    }()
    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}

struct PreferencesView: View {
    enum Page: String, CaseIterable { case mirroring = "Mirroring", shortcuts = "Shortcuts", general = "General", help = "Help" }
    final class Selection: ObservableObject {
        @Published var page: Page
        init(_ page: Page) { self.page = page }
    }

    @EnvironmentObject private var state: AppState
    @StateObject private var selection: Selection

    init(page: Page = .mirroring) {
        _selection = StateObject(wrappedValue: Selection(page))
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $selection.page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 400).padding(.vertical, 18)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch selection.page {
                    case .mirroring: mirroring
                    case .shortcuts: ShortcutsView(shortcuts: state.shortcuts)
                    case .general: general
                    case .help: help
                    }
                }.padding(.horizontal, 22).padding(.bottom, 18)
            }.id(selection.page)
        }
        .toggleStyle(.switch)
        .frame(minWidth: 460, minHeight: 400).mirrorBackground()
    }

    private var mirroring: some View {
        Group {
            VStack(spacing: 0) {
                HStack {
                    Label("Video quality", systemImage: "slider.horizontal.3")
                    Spacer()
                    Picker("Video quality", selection: $state.preset) {
                        ForEach(QualityPreset.panelOrder) { Text($0.title).tag($0) }
                    }.labelsHidden().frame(width: 175)
                }.frame(height: 43)
                setting("Phone audio", "speaker.wave.2", $state.audio)
                setting("Pocket mode", "moon", $state.pocketMode)
                setting("Always on top", "pin", $state.alwaysOnTop)
                setting("Stay awake while charging", "bolt", $state.stayAwake)
                setting("Real keyboard mode", "keyboard", $state.realKeyboard)
                setting("Use the Mac’s game controller on the phone", "gamecontroller", $state.gamepad)
                setting("Reconnect when the connection drops", "arrow.clockwise", $state.autoReconnect)
                setting("Show frame rate in the menu bar", "speedometer", $state.showFPS)
            }.padding(.horizontal, 15).mirrorGroup().disabled(!state.canChangeStream)
            StreamNotice()
            if !state.recordingActive {
                Text("Pocket mode keeps the phone screen dark and locks it when mirroring ends. Changing Pocket mode or Always on top restarts the mirror. Audio uses extra bandwidth over Wi-Fi.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var general: some View {
        Group {
            VStack(spacing: 0) {
                setting("Show the phone’s notifications on this Mac", "bell", state.phoneAlertsSwitch, first: true)
                setting("Include the text of messages", "text.bubble", $state.alertsShowText).disabled(!state.phoneAlertsOn)
                if !state.mutedAlertApps.isEmpty {
                    Divider()
                    HStack {
                        Label("Muted: \(mutedNames)", systemImage: "bell.slash").lineLimit(1)
                        Spacer()
                        Button("Unmute All") { state.mutedAlertApps = [] }
                    }.frame(height: 41)
                }
            }.padding(.horizontal, 15).mirrorGroup()
            Text("While this is on, the phone is asked every 5 seconds what is new. Phone Mirror saves and sends none of it; macOS lists it in Notification Center. Android 11 or later.")
                .font(.callout).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                setting("Launch at login", "power", Binding(get: { state.launchAtLogin }, set: state.setLaunchAtLogin), first: true)
                setting("Turn off wireless debugging on quit", "wifi", $state.autoDisableWirelessOnQuit)
                setting("Notify me about updates", "arrow.down.circle", $state.updateCheckOn)
                setting("Send anonymous usage counts", "chart.bar", $state.usageCountOn)
            }.padding(.horizontal, 15).mirrorGroup()
            Text("Counts installs, opens, mirroring and Quick Share use with a random identifier, app version, macOS version and chip type. No phone or file details.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Text("Phone Mirror \(AppState.appVersion)").foregroundStyle(.secondary)
                Spacer()
                Button("Check for Updates…") { state.checkForUpdatesNow() }.disabled(state.isBusy)
            }.padding(15).mirrorGroup()
        }
    }

    private var mutedNames: String {
        let known = (state.phoneApps?.apps ?? []) + state.favorites
        return state.mutedAlertApps.map { PhoneAlert.appName($0, known: known) }.sorted().joined(separator: ", ")
    }

    private var help: some View {
        VStack(spacing: 0) {
            helpLink("Getting Started", "questionmark.circle") { state.showSetup() }
            Divider()
            helpLink("A Note from Divas", "heart") { ThankYouWindowController.shared.show() }
            Divider()
            helpLink("Show scrcpy output", "terminal") { state.showScrcpyOutput() }
            if state.lastError != nil {
                Divider()
                helpLink("Last error details", "exclamationmark.triangle") { state.showLastErrorDetails() }
            }
        }.padding(.horizontal, 15).mirrorGroup()
    }

    private func setting(_ title: String, _ icon: String, _ binding: Binding<Bool>, first: Bool = false) -> some View {
        VStack(spacing: 0) {
            if !first { Divider() }
            Toggle(isOn: binding) {
                HStack { Label(title, systemImage: icon); Spacer() }
            }.frame(height: 41)
        }
    }

    private func helpLink(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.frame(height: 46).contentShape(Rectangle())
        }.buttonStyle(ControlPress())
    }
}
