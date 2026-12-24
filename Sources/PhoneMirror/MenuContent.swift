import SwiftUI

struct MenuContent: View {
    @EnvironmentObject private var state: AppState

    enum Page { case controls, quality, visibility, apps, tools }
    private final class Navigation: ObservableObject {
        @Published var page: Page
        init(_ page: Page) { self.page = page }
    }
    @StateObject private var navigation: Navigation
    /// Puts the panel away. It floats above every normal window, so it would cover what it opened.
    @Environment(\.dismiss) private var dismiss

    init(page: Page = .controls) { _navigation = StateObject(wrappedValue: Navigation(page)) }

    /// The room for the panel on the screen with the menu bar. At its fullest the panel needs about 760 points; on a
    /// smaller screen it leaves out what the Apps page and "More" show as well.
    static var screenHeight: () -> CGFloat = { NSScreen.screens.first?.visibleFrame.height ?? 900 }
    private var isRoomy: Bool { Self.screenHeight() >= 780 }

    private var connected: Bool { state.currentPhone != nil || state.isMirroring }
    private var needsPermission: Bool {
        !connected && state.devices.contains { $0.state == "unauthorized" }
    }

    var body: some View {
        VStack(spacing: 0) {
            connection.padding(.horizontal, 5).padding(.bottom, 13)
            if connected { alarms }
            if connected, navigation.page == .apps {
                AppsPage { navigation.page = .controls }
            } else if connected, navigation.page == .tools {
                MoreToolsPage(back: { navigation.page = .controls }, use: use)
            } else {
                if connected {
                    PhonePicker()
                    mirror
                    SupportButton(support: state.support) { dismiss() }
                    quickTools.padding(.vertical, 6)
                    if !state.favorites.isEmpty {
                        FavoritesRow(rows: isRoomy ? 2 : 1) { navigation.page = .apps }.padding(.bottom, 8)
                    }
                    if isRoomy, !state.mac.workspaces.all.isEmpty {
                        WorkspacesRow(workspaces: state.mac.workspaces) { dismiss() }.padding(.bottom, 9)
                    }
                } else {
                    connect.padding(.bottom, 12)
                }
                controls
                // While recording, these are locked anyway.
                if connected, navigation.page == .controls, !state.recordingActive { switches }
            }
            PanelNotices(frameRate: state.frameRate, connected: connected, room: isRoomy ? 3 : 2)
            footer.padding(.top, 8)
        }
        .frame(width: 310)
        .buttonStyle(ControlPress())
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 8)
        .fixedSize(horizontal: false, vertical: true)
        .background { if connected { panelKeys } }
        .mirrorBackground()
        .environment(\.leavePanel) { dismiss() }
        .onDisappear { navigation.page = .controls }
        .onChange(of: connected) { _, _ in navigation.page = .controls }
    }

    /// The panel's own keys work whether or not their tool stands in the first row.
    private var panelKeys: some View {
        ZStack {
            ForEach([("f", Tool.ID.files), ("s", .screenshot), ("r", .record), ("a", .apps)], id: \.0) { key, id in
                Button("") { if let tool = state.tool(id), tool.isEnabled { use(tool) } }
                    .keyboardShortcut(KeyEquivalent(Character(key)))
            }
        }
        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }

    private func use(_ tool: Tool) {
        if tool.id == .apps { return navigation.page = .apps }
        tool.action()
        if tool.closesPanel { dismiss() }
    }

    /// What must not be missed: a recording that is running, and a phone that needs attention.
    @ViewBuilder private var alarms: some View {
        VStack(spacing: 7) {
            if state.recordingActive { RecordingBanner() }
            if let warning = PanelWarning.current(battery: state.battery, quality: state.quality) { PanelWarningView(warning: warning) }
        }
        .padding(.bottom, state.recordingActive || PanelWarning.current(battery: state.battery, quality: state.quality) != nil ? 9 : 0)
    }

    private var connection: some View {
        Menu {
            Button("Getting Started…") { open(state.showSetup) }
            Button("Pair Without Cable…") { open(state.showPairing) }.disabled(state.adb == nil)
            Button("Go Wireless (home Wi-Fi)") { state.goWireless() }
                .disabled(!state.hasUSBDevice || state.isBusy || state.recordingActive)
            Menu("Hotspot Mode") {
                Text("Turn on your phone’s hotspot and join it on this Mac.")
                Text("This uses the phone’s mobile data. If it fails, connect USB and retry.")
                Button("Connect via Hotspot") { state.connectHotspot() }
                    .disabled(state.isBusy || state.recordingActive)
            }
            Button("Disconnect Wireless") { state.disconnectWireless() }
                .disabled(!state.wirelessActive || state.isBusy)
            if let quality = state.quality {
                Divider()
                Text(quality.summaryLine)
                if let line = quality.bandLine { Text(line) }
                if quality.needsTip { Text("Try 5 GHz or Hotspot Mode.") }
            }
        } label: {
            HStack(spacing: 12) {
                PhonePortrait().saturation(connected ? 1 : 0).opacity(connected ? 1 : 0.6)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(state.currentPhone?.shownName ?? (connected ? "Android phone" : "Phone Mirror"))
                            .font(.system(size: 17, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 5) {
                        Circle().fill(statusColor)
                            .frame(width: 7, height: 7)
                        Text(linkDetail).font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                    }
                }
                Spacer(minLength: 0)
                if let battery = state.battery, connected {
                    HStack(spacing: 4) {
                        Text("\(battery.percent)%").monospacedDigit()
                        Image(systemName: battery.charging ? "battery.100percent.bolt" :
                                "battery.\(Int((Double(battery.percent) / 25).rounded()) * 25)percent")
                            .font(.system(size: 16))
                    }
                    .font(.callout.weight(.medium))
                    .foregroundStyle(battery.isWarm || battery.percent <= 15 ? Color.caution : .secondary)
                    .fixedSize().help(battery.menuLine).accessibilityLabel(battery.menuLine)
                }
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .accessibilityLabel("\(state.currentPhone?.shownName ?? "Phone Mirror"), connection options")
        .accessibilityValue([linkDetail, state.battery?.menuLine].compactMap { $0 }.joined(separator: ", "))
        .help("\(state.currentPhone.map { "\($0.shownName): " } ?? "")Connection options and network details")
    }

    /// Green only while everything is fine.
    private var statusColor: Color {
        guard connected else { return needsPermission ? .orange : .secondary }
        return state.quality?.rating == .poor ? .orange : .green
    }

    private var linkDetail: String {
        guard let phone = state.currentPhone else {
            if !state.toolsFound { return "Mirroring tools missing" }
            return needsPermission ? "Tap Allow on your phone" : "No phone connected"
        }
        let link = phone.connection == .usb ? "USB" : state.isHotspot(phone) ? "Hotspot" : "Wi-Fi"
        guard let quality = state.quality else {
            return link + (state.isCheckingQuality ? " · Checking…" : " · Connected")
        }
        let ping = quality.ping?.medianMs.map { " · \(Int($0.rounded())) ms" } ?? ""
        return "\(link) · \(quality.rating.rawValue)" + ping
    }

    @ViewBuilder private var connect: some View {
        if state.reconnecting != nil { cancelReconnect } else { connectButtons }
    }

    @ViewBuilder private var connectButtons: some View {
        if !state.toolsFound {
            Button { open(state.showSetup) } label: { Label("Open Setup", systemImage: "wrench.and.screwdriver") }
                .buttonStyle(MirrorButtonStyle())
        } else if needsPermission {
            permission
        } else {
            VStack(spacing: 10) {
                // Whoever has used a phone over Wi-Fi before most likely wants that one back.
                if state.savedIP != nil || state.settingsModel != nil {
                    reconnect.buttonStyle(MirrorButtonStyle())
                } else {
                    Button { open(state.showSetup) } label: { Label("Connect Phone", systemImage: "plus") }
                        .buttonStyle(MirrorButtonStyle())
                }
                VStack(spacing: 0) {
                    Button { open(state.showSetup) } label: { row("Use a cable", "cable.connector", value: "Best picture") }
                    divider
                    Button { open(state.showPairing) } label: { row("Pair without a cable", "qrcode", value: "Android 11+") }
                        .disabled(state.adb == nil)
                    if state.savedIP == nil, state.settingsModel == nil {
                        divider
                        reconnect.help("Look for a phone that was connected before (⌘M)")
                    }
                }
                .buttonStyle(PanelPress(radius: 9, spread: 8))
                .padding(.horizontal, 13).padding(.vertical, 2).mirrorGroup()
            }
        }
    }

    @ViewBuilder private var reconnect: some View {
        let known = state.savedIP != nil || state.settingsModel != nil
        Button { state.mirror() } label: {
            if known { Label("Reconnect and Mirror", systemImage: "arrow.clockwise") }
            else { row("Look for my phone", "arrow.clockwise", value: "Used before") }
        }
        .keyboardShortcut("m").disabled(state.isBusy)
    }

    /// The phone is there but asks its owner first.
    private var permission: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Your phone asks for permission", systemImage: "hand.raised.fill")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.caution)
            PermissionSteps()
            Text("No question on the phone? Unplug the cable and plug it in again.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13).mirrorGroup()
    }

    /// Opens a window and puts the panel away, which would cover it.
    private func open(_ show: () -> Void) {
        show()
        dismiss()
    }

    @ViewBuilder private var mirror: some View {
        if state.reconnecting != nil {
            cancelReconnect
        } else {
            HStack(spacing: 8) {
                mirrorButton
                if let mini = state.tool(.miniMirror) {
                    Button { use(mini) } label: { Image(systemName: mini.symbol) }
                        .buttonStyle(SideButtonStyle(isOn: mini.isOn)).disabled(!mini.isEnabled)
                        .help(mini.help).accessibilityLabel(mini.title).accessibilityValue(mini.isOn ? "On" : "")
                }
            }
        }
    }

    private var cancelReconnect: some View {
        Button { state.cancelReconnect() } label: { Label("Cancel Reconnecting", systemImage: "xmark") }
            .buttonStyle(MirrorButtonStyle(stopping: true))
    }

    private var mirrorButton: some View {
        Button {
            if state.isMirroring { state.stopMirroring() } else { state.mirror() }
        } label: {
            Label(state.isMirroring ? "Stop Mirroring" : "Mirror Phone",
                  systemImage: state.isMirroring ? "stop.fill" : "rectangle.on.rectangle")
                .frame(maxWidth: .infinity)
                .overlay(alignment: .trailing) {
                    Text("⌘M").font(.callout.weight(.medium)).opacity(0.85)
                        .padding(.trailing, 13).accessibilityHidden(true)
                }
        }
        .buttonStyle(MirrorButtonStyle(stopping: state.isMirroring, quiet: state.recordingActive))
        .keyboardShortcut("m")
        .disabled(!state.isMirroring && (state.isBusy || !state.toolsFound))
    }

    /// The four tools the person chose, and the way to all the others.
    private var quickTools: some View {
        HStack(alignment: .top, spacing: 2) {
            ForEach(state.tools(in: .panel)) { ToolTile(tool: $0, use: use) }
            ToolTile(tool: Tool(id: .apps, title: "More", symbol: "ellipsis.circle", tint: .blue,
                                help: "All tools, and which of them the panel shows") {}) { _ in navigation.page = .tools }
                .contextMenu { Button("Customize…") { PreferencesWindow.shared.show(.tools); dismiss() } }
        }
        .buttonStyle(PanelPress())
    }

    private var controls: some View {
        VStack(spacing: 0) {
            switch navigation.page {
            case .controls, .apps, .tools:
                Button { navigation.page = .visibility } label: {
                    row("Quick Share", "antenna.radiowaves.left.and.right", value: state.visibility.rawValue)
                }
                .help("Choose how long this Mac is visible in Quick Share")
                divider
                Button {
                    state.showSend()
                    dismiss()
                } label: { row("Send to Phone", "paperplane", value: "Files or text") }
                    .keyboardShortcut("d").help("Send files, a text or a link to your phone (⌘D)")
                if connected {
                    Group {
                        divider
                        Button { navigation.page = .quality } label: {
                            row("Video quality", "slider.horizontal.3", value: state.preset.shortTitle)
                        }
                    }
                    .disabled(!state.canChangeStream)
                }
            case .quality:
                back("Video quality")
                ForEach(QualityPreset.panelOrder) { preset in
                    choice(preset.shortTitle, detail: preset.detail, selected: state.preset == preset) {
                        state.preset = preset
                    }.disabled(!state.canChangeStream)
                }
            case .visibility:
                back("Quick Share visibility")
                ForEach(ShareVisibility.allCases) { visibility in
                    choice(visibility.rawValue, selected: state.visibility == visibility) {
                        state.setVisibility(visibility)
                    }
                }
            }
        }
        .buttonStyle(PanelPress(radius: 9, spread: 8))
        .padding(.horizontal, 13).padding(.vertical, 2).mirrorGroup()
    }

    /// The on/off choices, as round buttons that fill with colour while they are on.
    private var switches: some View {
        HStack(alignment: .top, spacing: 0) {
            SwitchTile("Audio", "speaker.wave.2.fill", $state.audio, help: "Play the phone’s sound on this Mac")
                .disabled(!state.canChangeStream)
            SwitchTile("Pocket", "moon.fill", $state.pocketMode,
                       help: "Pocket mode: the phone’s own screen stays dark while you use it here. On and off at any time; the mirror carries on.")
            SwitchTile("On top", "pin.fill", $state.alwaysOnTop,
                       help: "Keep the mirror above other windows. Changing this restarts the mirror.")
                .disabled(!state.canChangeStream)
            SwitchTile("Toolbar", "ellipsis.rectangle.fill", $state.showToolbar,
                       help: "Show Back, Home, Recents, volume and capture buttons next to the mirror")
            SwitchTile("Alerts", "bell.fill", state.phoneAlertsSwitch, help: "Show the phone’s notifications on this Mac")
        }
        .padding(.top, 8)
    }

    private func back(_ title: String) -> some View {
        Button { navigation.page = .controls } label: {
            Label(title, systemImage: "chevron.left")
                .font(.headline).frame(maxWidth: .infinity, alignment: .leading).frame(height: 35)
                .contentShape(Rectangle())
        }.keyboardShortcut(.cancelAction).accessibilityLabel("Back from \(title)")
    }

    private func choice(_ title: String, detail: String? = nil, selected: Bool,
                        action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                action()
                navigation.page = .controls
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark").font(.callout.bold()).foregroundStyle(.blue)
                        .opacity(selected ? 1 : 0).frame(width: 18).accessibilityHidden(true)
                    Text(title).fontWeight(selected ? .semibold : .regular)
                    Spacer()
                    if let detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
                }.frame(height: 33).contentShape(Rectangle())
            }.accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private var divider: some View { Divider().padding(.leading, 29) }

    private func row(_ title: String, _ symbol: String, value: String? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .frame(width: 19).accessibilityHidden(true)
            Text(title).font(.system(size: 13, weight: .medium))
            Spacer(minLength: 4)
            if let value {
                HStack(spacing: 6) {
                    Text(value)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
                }.foregroundStyle(.secondary).font(.callout)
            }
        }.frame(height: 34).contentShape(Rectangle())
    }

    private var footer: some View {
        HStack(spacing: 16) {
            Button { open { PreferencesWindow.shared.show() } } label: {
                Label("Settings", systemImage: "gearshape").frame(height: 28)
            }.keyboardShortcut(",")
            Spacer()
            Button { open(state.showSetup) } label: {
                Image(systemName: "questionmark.circle").font(.system(size: 15)).frame(width: 28, height: 28)
            }.accessibilityLabel("Getting Started").help("Getting Started")
            Button { NSApp.terminate(nil) } label: { Text("Quit").frame(height: 28) }.keyboardShortcut("q")
        }
        .font(.callout.weight(.medium)).foregroundStyle(.secondary).padding(.horizontal, 6)
    }
}

extension QualityPreset {
    static let panelOrder: [Self] = [.auto, .lowLag, .lowLatency, .smooth, .sharp, .best]

    var detail: String {
        switch self {
        case .auto: return "Match the connection"
        case .lowLag: return "Less data · 30 fps"
        case .lowLatency: return "Quickest · less sharp"
        case .smooth: return "Clear · any Wi-Fi"
        case .sharp: return "Fast Wi-Fi · 5 GHz"
        case .best: return "Sharpest · USB cable"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: return "Auto"
        case .lowLag: return "Data saver"
        case .lowLatency: return "Low latency"
        case .smooth: return "Smooth"
        case .sharp: return "Sharp"
        case .best: return "Best"
        }
    }
}

struct StreamNotice: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        if state.recordingActive {
            Text("Stop recording before changing mirror settings to keep your video in one file.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if state.needsApply {
            HStack {
                Text("Changes restart the mirror.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Apply Now") { state.applyStreamChanges() }.disabled(state.isBusy)
            }
        }
    }
}

struct ShareControl: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("Quick Share", systemImage: "arrow.down.circle")
                Spacer()
                Picker("Quick Share visibility", selection: Binding(
                    get: { state.visibility }, set: { state.setVisibility($0) })) {
                    ForEach(ShareVisibility.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 154, alignment: .trailing)
            }
            if let line = state.quickShareLine, state.visibility != .off {
                Text(line).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                if let end = state.visibleUntil { Text("Visibility ends at \(end, style: .time).").font(.callout).foregroundStyle(.secondary) }
            }
        }
    }
}
