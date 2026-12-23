import SwiftUI

@MainActor
final class PreferencesWindow {
    static let shared = PreferencesWindow()
    private lazy var window: NSWindow = {
        let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
                                 styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Phone Mirror Settings"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: PreferencesView(selection: selection).environmentObject(AppState.shared))
        window.setContentSize(NSSize(width: 520, height: 600))
        window.center()
        return window
    }()
    private let selection = PreferencesView.Selection(.mirroring)

    /// Opens at a page, or where it was left.
    func show(_ page: PreferencesView.Page? = nil) {
        if let page { selection.page = page }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}

struct PreferencesView: View {
    enum Page: String, CaseIterable { case mirroring = "Mirroring", tools = "Tools", shortcuts = "Shortcuts", general = "General", help = "Help" }
    final class Selection: ObservableObject {
        @Published var page: Page
        init(_ page: Page) { self.page = page }
    }

    @EnvironmentObject private var state: AppState
    @StateObject private var selection: Selection

    init(page: Page = .mirroring) { self.init(selection: Selection(page)) }
    init(selection: Selection) { _selection = StateObject(wrappedValue: selection) }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $selection.page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 440).padding(.vertical, 18)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch selection.page {
                    case .mirroring: mirroring
                    case .tools:
                        ToolPlacementSettings(placement: state.placement)
                        // Each area draws its own groups (MacTools.swift, ShareTools.swift, CaptureTools.swift).
                        MacToolsSettings(mac: state.mac)
                        ShareToolsSettings(share: state.share)
                        CaptureToolsSettings(capture: state.capture)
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
        VStack(alignment: .leading, spacing: 18) {
            if state.recordingActive || state.needsApply { StreamNotice().padding(.horizontal, 4) }
            Group {
                SettingsGroup("Picture and sound") {
                    SettingRow("Video quality", icon: "slider.horizontal.3", tint: .blue, first: true) {
                        Picker("Video quality", selection: $state.preset) {
                            ForEach(QualityPreset.panelOrder) { Text($0.title).tag($0) }
                        }.labelsHidden().frame(width: 175)
                    }
                    SettingSwitch("Phone audio", "Uses extra bandwidth over Wi-Fi.", icon: "speaker.wave.2.fill", tint: .pink, isOn: $state.audio)
                    SettingSwitch("Show frame rate in the menu bar", icon: "speedometer", tint: .gray, isOn: $state.showFPS)
                }
                SettingsGroup("The phone") {
                    SettingSwitch("Pocket mode", "Keeps the phone’s screen dark and locks it when mirroring ends. Changing it restarts the mirror.",
                                  icon: "moon.fill", tint: .indigo, isOn: $state.pocketMode, first: true)
                    SettingSwitch("Stay awake while charging", icon: "bolt.fill", tint: .orange, isOn: $state.stayAwake)
                    SettingSwitch("Reconnect when the connection drops", "Tries for a short while. You can cancel it in the panel.",
                                  icon: "arrow.clockwise", tint: .green, isOn: $state.autoReconnect)
                }
                SettingsGroup("Window and controls") {
                    SettingSwitch("Always on top", "Changing it restarts the mirror.", icon: "pin.fill", tint: .blue, isOn: $state.alwaysOnTop, first: true)
                    SettingSwitch("Real keyboard mode", "The Mac’s keyboard acts like one plugged into the phone.",
                                  icon: "keyboard.fill", tint: .gray, isOn: $state.realKeyboard)
                    SettingSwitch("Use the Mac’s game controller on the phone", icon: "gamecontroller.fill", tint: .purple, isOn: $state.gamepad)
                }
            }.disabled(!state.canChangeStream)
        }
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsGroup("Phone notifications", note: "While this is on, the phone is asked every 5 seconds what is new. Phone Mirror saves and sends none of it; macOS lists it in Notification Center. Android 11 or later.") {
                SettingSwitch("Show the phone’s notifications on this Mac", icon: "bell.fill", tint: .red, isOn: state.phoneAlertsSwitch, first: true)
                SettingSwitch("Include the text of messages", icon: "text.bubble.fill", tint: .green, isOn: $state.alertsShowText)
                    .disabled(!state.phoneAlertsOn)
                if !state.mutedAlertApps.isEmpty {
                    SettingRow("Muted apps", mutedNames, icon: "bell.slash.fill", tint: .gray) {
                        Button("Unmute All") { state.mutedAlertApps = [] }
                    }
                }
            }
            SettingsGroup("Phone Mirror") {
                SettingSwitch("Launch at login", icon: "power", tint: .green,
                              isOn: Binding(get: { state.launchAtLogin }, set: state.setLaunchAtLogin), first: true)
                SettingSwitch("Turn off wireless debugging on quit", "Otherwise it stays on after Phone Mirror has closed.",
                              icon: "wifi", tint: .blue, isOn: $state.autoDisableWirelessOnQuit)
            }
            SettingsGroup("Updates and privacy") {
                SettingRow("Phone Mirror \(AppState.appVersion)", icon: "arrow.down", tint: .blue, first: true) {
                    Button("Check for Updates…") { state.checkForUpdatesNow() }.disabled(state.isBusy)
                }
                SettingSwitch("Notify me about updates", "Looks once a day on phonemirror.in.", icon: "app.badge.fill", tint: .orange, isOn: $state.updateCheckOn)
                SettingSwitch("Send anonymous usage counts",
                              "Counts installs, opens, mirroring and Quick Share use with a random identifier, app version, macOS version and chip type. No phone or file details.",
                              icon: "chart.bar.fill", tint: .teal, isOn: $state.usageCountOn)
            }
        }
    }

    private var mutedNames: String {
        let known = (state.phoneApps?.apps ?? []) + state.favorites
        return state.mutedAlertApps.map { PhoneAlert.appName($0, known: known) }.sorted().joined(separator: ", ")
    }

    private var help: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsGroup("Getting going") {
                SettingLink("Getting Started", "Connect a phone by cable or Wi-Fi.", icon: "sparkles", tint: .blue, first: true) { state.showSetup() }
                SettingLink("Setup guide", "Steps for each phone brand, on phonemirror.in.", icon: "book.fill", tint: .orange) {
                    NSWorkspace.shared.open(ThankYouNote.website.appendingPathComponent("setup", isDirectory: true))
                }
            }
            SettingsGroup("The person behind it") {
                SettingLink("A Note from Divas", icon: "heart.fill", tint: .pink, first: true) { ThankYouWindowController.shared.show() }
                SettingLink("Write to Divas", "Something doesn’t work, or you wish for something.", icon: "envelope.fill", tint: .blue) {
                    NSWorkspace.shared.open(ThankYouNote.contact)
                }
            }
            SettingsGroup("If something went wrong") {
                SettingLink("Show scrcpy output", "The technical log of the last mirror.", icon: "terminal.fill", tint: .gray, first: true) { state.showScrcpyOutput() }
                if state.lastError != nil {
                    SettingLink("Last error details", icon: "exclamationmark.triangle.fill", tint: .red) { state.showLastErrorDetails() }
                }
            }
        }
    }
}

// MARK: - The parts of a settings page

/// A small title, a card with rows, and perhaps a note under it.
struct SettingsGroup<Rows: View>: View {
    let title: String, note: String?
    let rows: Rows

    init(_ title: String, note: String? = nil, @ViewBuilder rows: () -> Rows) {
        self.title = title
        self.note = note
        self.rows = rows()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 13, weight: .semibold)).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { rows }.padding(.horizontal, 13).padding(.vertical, 3).mirrorGroup()
            if let note {
                Text(note).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The icon and the words of one row. The icon always has the same width, so that all the words line up.
struct SettingLabel: View {
    let title: String, detail: String?, icon: String, tint: Color
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(spacing: 11) {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tint.gradient)
                .overlay { Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white) }
                .frame(width: 24, height: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
        }.padding(.vertical, 8).frame(minHeight: 42).opacity(enabled ? 1 : 0.5)
    }
}

/// A row with something of its own on the right.
struct SettingRow<Control: View>: View {
    let label: SettingLabel, first: Bool
    let control: Control

    init(_ title: String, _ detail: String? = nil, icon: String, tint: Color, first: Bool = false, @ViewBuilder control: () -> Control) {
        label = SettingLabel(title: title, detail: detail, icon: icon, tint: tint)
        self.first = first
        self.control = control()
    }

    var body: some View {
        VStack(spacing: 0) {
            if !first { Divider().padding(.leading, 35) }
            HStack(spacing: 0) { label; control }
        }
    }
}

struct SettingSwitch: View {
    let label: SettingLabel, first: Bool
    @Binding var isOn: Bool

    init(_ title: String, _ detail: String? = nil, icon: String, tint: Color, isOn: Binding<Bool>, first: Bool = false) {
        label = SettingLabel(title: title, detail: detail, icon: icon, tint: tint)
        self.first = first
        _isOn = isOn
    }

    var body: some View {
        VStack(spacing: 0) {
            if !first { Divider().padding(.leading, 35) }
            Toggle(isOn: $isOn) { label }.controlSize(.small)
        }
    }
}

struct SettingLink: View {
    let label: SettingLabel, first: Bool
    let action: () -> Void

    init(_ title: String, _ detail: String? = nil, icon: String, tint: Color, first: Bool = false, action: @escaping () -> Void) {
        label = SettingLabel(title: title, detail: detail, icon: icon, tint: tint)
        self.first = first
        self.action = action
    }

    var body: some View {
        VStack(spacing: 0) {
            if !first { Divider().padding(.leading, 35) }
            Button(action: action) {
                HStack(spacing: 0) {
                    label
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }.contentShape(Rectangle())
            }.buttonStyle(ControlPress())
        }
    }
}
