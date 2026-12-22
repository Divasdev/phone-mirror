import SwiftUI

struct MenuContent: View {
    @EnvironmentObject private var state: AppState

    private final class Navigation: ObservableObject {
        enum Page { case controls, quality, visibility, apps }
        @Published var page = Page.controls
    }
    @StateObject private var navigation = Navigation()

    private var connected: Bool { state.currentPhone != nil || state.isMirroring }
    private var needsPermission: Bool {
        !connected && state.devices.contains { $0.state == "unauthorized" }
    }

    var body: some View {
        VStack(spacing: 0) {
            connection.padding(.horizontal, 5).padding(.bottom, 15)
            if connected, navigation.page == .apps {
                AppsPage { navigation.page = .controls }
            } else {
                if connected {
                    PhonePicker()
                    mirror
                    actions.padding(.vertical, 10)
                    FavoritesRow { navigation.page = .apps }.padding(.bottom, 12)
                } else {
                    connect.padding(.bottom, 12)
                }
                controls
                if connected, navigation.page == .controls { switches }
            }
            ViewThatFits(in: .vertical) {
                notices.fixedSize(horizontal: false, vertical: true)
                compactNotices
            }.frame(maxHeight: 104, alignment: .top)
            footer.padding(.top, 9)
        }
        .frame(width: 310)
        .buttonStyle(ControlPress())
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 9)
        .fixedSize(horizontal: false, vertical: true)
        .mirrorBackground()
        .onDisappear { navigation.page = .controls }
        .onChange(of: connected) { _, _ in navigation.page = .controls }
    }

    private var connection: some View {
        Menu {
            Button("Getting Started…") { state.showSetup() }
            Button("Pair Without Cable…") { state.showPairing() }.disabled(state.adb == nil)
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
                PhonePortrait()
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(state.currentPhone?.model ?? (connected ? "Android phone" : "Phone Mirror"))
                            .font(.system(size: 17, weight: .semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 5) {
                        Circle().fill(connected ? Color.green : needsPermission ? .orange : .secondary)
                            .frame(width: 7, height: 7)
                        Text(linkDetail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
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
                    .foregroundStyle(battery.isWarm || battery.percent <= 15 ? Color.orange : .secondary)
                    .fixedSize().help(battery.menuLine).accessibilityLabel(battery.menuLine)
                }
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .accessibilityLabel("\(state.currentPhone?.model ?? "Phone Mirror"), connection options")
        .accessibilityValue([linkDetail, state.battery?.menuLine].compactMap { $0 }.joined(separator: ", "))
        .help("Connection options and network details")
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

    private var connectButtons: some View {
        VStack(spacing: 10) {
            Button { state.showSetup() } label: {
                Label(state.toolsFound ? "Connect Phone" : "Open Setup", systemImage: "plus")
            }
            .buttonStyle(MirrorButtonStyle())
            if state.toolsFound {
                Button { state.mirror() } label: {
                    Label("Reconnect and Mirror", systemImage: "arrow.clockwise")
                        .font(.callout.weight(.medium))
                }
                .keyboardShortcut("m").disabled(state.isBusy)
                .help("Look for a previously connected phone (⌘M)")
            }
        }
    }

    @ViewBuilder private var mirror: some View {
        if state.reconnecting != nil { cancelReconnect } else { mirrorButton }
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
        .buttonStyle(MirrorButtonStyle(stopping: state.isMirroring))
        .keyboardShortcut("m")
        .disabled(!state.isMirroring && (state.isBusy || !state.toolsFound))
    }

    private var actions: some View {
        HStack(spacing: 0) {
            Button { state.showFiles() } label: { action("Files", "folder") }
                .keyboardShortcut("f").disabled(state.adb == nil)
            Button { state.takeScreenshot() } label: { action("Capture", "viewfinder") }
                .accessibilityLabel("Take Screenshot").help("Screenshot to the Desktop (⌘S)")
                .keyboardShortcut("s").disabled(state.adb == nil || state.isBusy)
            Button {
                if state.recordingWanted { state.stopRecording() } else { state.startRecording() }
            } label: {
                action(state.recordingWanted ? "Stop" : "Record",
                       state.recordingWanted ? "stop.circle.fill" : "record.circle")
                    .foregroundStyle(state.recordingWanted ? Color.red : Color.primary)
            }
            .keyboardShortcut("r")
            .accessibilityLabel(state.recordingWanted ? "Stop Recording" : "Record Screen")
            .disabled(!state.toolsFound || state.isBusy || (!state.recordingWanted && state.recordingActive))
            camera
            Button { navigation.page = .apps } label: { action("Apps", "square.grid.2x2") }
                .keyboardShortcut("a").disabled(!state.toolsFound)
        }
    }

    private var camera: some View {
        Menu {
            if state.cameraWindow != nil {
                Button(state.cameraRecording != nil ? "Stop Camera Recording" : "Close Camera") { state.closeCamera() }
            } else {
                Button("Back Camera") { state.openCamera(.back) }
                Button("Front Camera") { state.openCamera(.front) }
                Divider()
                Button("Record Back Camera") { state.openCamera(.back, recording: true) }
                Button("Record Front Camera") { state.openCamera(.front, recording: true) }
                Text("Videos go to your Movies folder, with sound.")
            }
        } label: {
            action("Camera", state.cameraRecording != nil ? "video.circle.fill" : "video")
                .foregroundStyle(state.cameraRecording != nil ? Color.red : state.cameraWindow != nil ? .blue : .primary)
        }
        .disabled(!state.toolsFound || state.isBusy)
        .accessibilityLabel("Phone camera")
    }

    private func action(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(height: 23).accessibilityHidden(true)
            Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
        }
        .frame(maxWidth: .infinity).frame(height: 54).contentShape(Rectangle())
    }

    private var controls: some View {
        VStack(spacing: 0) {
            switch navigation.page {
            case .controls, .apps:
                Button { navigation.page = .visibility } label: {
                    row("Quick Share", "antenna.radiowaves.left.and.right", value: state.visibility.rawValue)
                }
                .help("Choose how long this Mac is visible in Quick Share")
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
        .padding(.horizontal, 13).padding(.vertical, 2).mirrorGroup()
    }

    /// The on/off choices, as round buttons that fill with colour while they are on.
    private var switches: some View {
        HStack(alignment: .top, spacing: 0) {
            Group {
            SwitchTile("Audio", "speaker.wave.2.fill", $state.audio, help: "Play the phone’s sound on this Mac")
            SwitchTile("Pocket", "moon.fill", $state.pocketMode,
                       help: "Pocket mode: keep the phone screen dark. Changing this restarts the mirror.")
            SwitchTile("On top", "pin.fill", $state.alwaysOnTop,
                       help: "Keep the mirror above other windows. Changing this restarts the mirror.")
            }.disabled(!state.canChangeStream)
            SwitchTile("Toolbar", "ellipsis.rectangle.fill", $state.showToolbar,
                       help: "Show Back, Home, Recents, volume and capture buttons next to the mirror")
        }
        .padding(.top, 12)
    }

    private func back(_ title: String) -> some View {
        Button { navigation.page = .controls } label: {
            Label(title, systemImage: "chevron.left")
                .font(.headline).frame(maxWidth: .infinity, alignment: .leading).frame(height: 35)
                .contentShape(Rectangle())
        }.accessibilityLabel("Back from \(title)")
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
        }.frame(height: 36).contentShape(Rectangle())
    }

    private var notices: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let message = state.busyMessage {
                    HStack { ProgressView().controlSize(.small); Text(message).lineLimit(2) }
                }
                if let file = state.recordingFile {
                    Label(file.lastPathComponent, systemImage: "record.circle")
                        .foregroundStyle(.red).lineLimit(1).truncationMode(.middle)
                }
                StreamNotice().buttonStyle(.bordered)
                if let battery = state.battery, battery.isWarm, let temperature = battery.temperature {
                    Label("Phone is warm · \(Int(temperature.rounded())) °C", systemImage: "thermometer.high")
                        .foregroundStyle(.orange)
                }
                if state.isOnHotspot { Text("This Mac is using your phone’s mobile data.") }
                if state.wirelessActive { Text("Wireless debugging is on. Use a trusted network.") }
                if let line = state.mirroringLine { Text(line) }
                if state.pocketMode && connected { Text("The phone screen stays dark. Stopping the mirror locks the phone.") }
                if state.visibility != .off, let line = state.quickShareLine {
                    Text(line).lineLimit(3)
                    if let end = state.visibleUntil { Text("Visibility ends at \(end, style: .time).") }
                }
                if let file = state.lastCapture {
                    Button("Show “\(file.lastPathComponent)” in Finder") { state.showLastCapture() }
                        .lineLimit(1).truncationMode(.middle).buttonStyle(.link)
                }
                if let update = state.availableUpdate {
                    Button("Update to Phone Mirror \(update.version)…") { state.showUpdateWindow() }
                        .buttonStyle(.link)
                }
            }.padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 5)
    }

    /// Keep urgent messages visible, with every other item available in the status menu.
    private var compactNotices: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let message = state.busyMessage { Text(message).lineLimit(1) }
            if state.recordingActive {
                Label("Recording · Mirror settings locked", systemImage: "record.circle").foregroundStyle(.red)
            } else if state.needsApply {
                StreamNotice().buttonStyle(.bordered)
            }
            if let battery = state.battery, battery.isWarm, let temperature = battery.temperature {
                Label("Phone is warm · \(Int(temperature.rounded())) °C", systemImage: "thermometer.high")
                    .foregroundStyle(.orange)
            }
            if state.isOnHotspot { Text("This Mac is using your phone’s mobile data.") }
            if state.wirelessActive { Text("Wireless debugging is on. Use a trusted network.") }
            if state.pocketMode && connected { Text("Stopping the mirror locks the phone.") }
            Menu {
                if let line = state.mirroringLine { Text(line) }
                if let file = state.recordingFile { Text(file.lastPathComponent) }
                if state.visibility != .off, let line = state.quickShareLine {
                    Text(line)
                    if let end = state.visibleUntil { Text("Visible until \(end, style: .time)") }
                }
                if let file = state.lastCapture {
                    Button("Show “\(file.lastPathComponent)” in Finder") { state.showLastCapture() }
                }
                if let update = state.availableUpdate {
                    Button("Update to Phone Mirror \(update.version)…") { state.showUpdateWindow() }
                }
            } label: {
                Label("Session details", systemImage: "ellipsis.circle").foregroundStyle(.blue)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 5).padding(.top, 8)
    }

    private var footer: some View {
        HStack(spacing: 16) {
            Button { PreferencesWindow.shared.show() } label: {
                Label("Settings", systemImage: "gearshape").frame(height: 28)
            }.keyboardShortcut(",")
            Spacer()
            Button { state.showSetup() } label: {
                Image(systemName: "questionmark.circle").font(.system(size: 15)).frame(width: 28, height: 28)
            }.accessibilityLabel("Getting Started").help("Getting Started")
            Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
        }
        .font(.callout.weight(.medium)).foregroundStyle(.secondary).padding(.horizontal, 6)
    }
}

extension QualityPreset {
    static let panelOrder: [Self] = [.auto, .lowLag, .lowLatency, .smooth, .best]

    var detail: String {
        switch self {
        case .auto: return "Match the connection"
        case .lowLag: return "Less data · 30 fps"
        case .lowLatency: return "Fast response · 60 fps"
        case .smooth: return "Wi-Fi · 60 fps"
        case .best: return "USB · 60 fps"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: return "Auto"
        case .lowLag: return "Data saver"
        case .lowLatency: return "Low latency"
        case .smooth: return "Smooth"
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
