import SwiftUI

/// Two columns of capsules, or four equally sized round controls.
struct MenuContent: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var appIcon: NSImage = NSApp.applicationIconImage
    private let gap: CGFloat = 12
    private let unit: CGFloat = 70
    private var column: CGFloat { 2 * unit + gap }
    private var width: CGFloat { 2 * column + gap }

    var body: some View {
        ControlGlassGroup {
            VStack(spacing: gap) {
                header
                HStack(spacing: gap) {
                    VStack(spacing: gap) {
                        connection
                        sharing
                    }
                    mirror
                }
                HStack(spacing: gap) {
                    Button { state.pocketMode.toggle() } label: {
                        capsule("Pocket mode", state.pocketMode ? "On" : "Off",
                                "moon.fill", active: state.pocketMode, tint: .indigo)
                    }
                    .help("Keep the phone screen dark. Changing this restarts the mirror.")
                    .accessibilityValue(state.pocketMode ? "On" : "Off")
                    switchButton("Audio", icon: state.audio ? "speaker.wave.2.fill" : "speaker.slash.fill",
                                 active: $state.audio)
                    switchButton("Always on top", icon: "pin.fill", active: $state.alwaysOnTop,
                                 restarts: true)
                }.disabled(!state.canChangeStream)
                actions
                quality
                VStack(spacing: 0) {
                    ViewThatFits(in: .vertical) {
                        notices.fixedSize(horizontal: false, vertical: true)
                        ScrollView { notices }
                    }
                    .frame(maxHeight: 138)
                    footer
                }
            }
            .frame(width: width)
            .buttonStyle(ControlPress())
            .menuStyle(.button)
            .menuIndicator(.hidden)
        }
        .padding(18)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            // The MenuBarExtra window supplies the blurred desktop behind the controls.
            let dark = scheme == .dark
            Color(red: dark ? 0.105 : 0.85, green: dark ? 0.12 : 0.88, blue: dark ? 0.15 : 0.92)
                .opacity(solid ? 1 : 0.72)
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            Image(systemName: "smartphone").font(.system(size: 13, weight: .semibold))
            Text(state.currentPhone?.model ?? (state.currentPhone == nil ? "Phone Mirror" : "Android phone"))
                .font(.system(size: 13, weight: .semibold)).lineLimit(1)
            if let battery = state.battery, state.currentPhone != nil {
                HStack(spacing: 4) {
                    Image(systemName: battery.charging ? "battery.100percent.bolt" :
                            "battery.\(Int((Double(battery.percent) / 25).rounded()) * 25)percent")
                    Text("\(battery.percent)%").font(.system(size: 12, weight: .medium)).monospacedDigit()
                }
                .foregroundStyle(battery.isWarm || battery.percent <= 15 ? Color.orange : Color.secondary)
                .fixedSize().help(battery.menuLine).accessibilityLabel(battery.menuLine)
            }
        }
        .padding(.horizontal, 13).frame(height: 29)
        .controlGlass(Capsule(), interactive: false)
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
            if let target = state.currentPhone {
                let usb = target.connection == .usb
                let hotspot = state.isHotspot(target)
                capsule(usb ? "USB" : hotspot ? "Hotspot" : "Wi-Fi", linkDetail,
                        usb ? "cable.connector" : hotspot ? "personalhotspot" : "wifi", active: true)
            } else {
                capsule("Connect", "Offline", "wifi", active: false)
            }
        }
        .accessibilityLabel("Connection options")
        .accessibilityValue(state.currentPhone == nil ? "Offline" : linkDetail)
        .help("Connect a phone or view connection details")
    }

    private var linkDetail: String {
        guard let quality = state.quality else { return state.isCheckingQuality ? "Checking…" : "Connected" }
        let ping = quality.ping?.medianMs.map { " · \(Int($0.rounded())) ms" } ?? ""
        return quality.rating.rawValue + ping
    }

    private var sharing: some View {
        Menu {
            Picker("Quick Share visibility", selection: Binding(
                get: { state.visibility }, set: { state.setVisibility($0) })) {
                ForEach(ShareVisibility.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.inline)
        } label: {
            capsule("Quick Share", state.visibility.rawValue, "antenna.radiowaves.left.and.right",
                    active: state.visibility != .off)
        }
        .accessibilityLabel("Quick Share visibility")
        .accessibilityValue(state.visibility.rawValue)
        .help("Choose how long this Mac is visible in Quick Share")
    }

    private func capsule(_ title: String, _ detail: String, _ icon: String,
                         active: Bool, tint: Color = .blue) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(active ? tint : .primary)
                .frame(width: 38, height: 38)
                .background(active ? Color.white : Color.primary.opacity(0.15), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.88)
        }
        .padding(.horizontal, 12)
        .frame(width: column, height: unit, alignment: .leading)
        .controlGlass(Capsule())
    }

    private var mirror: some View {
        Button {
            if state.isMirroring { state.stopMirroring() } else { state.mirror() }
        } label: {
            VStack(spacing: 9) {
                if state.isBusy && !state.isMirroring {
                    ProgressView().frame(height: 66)
                } else {
                    Image(nsImage: appIcon)
                        .resizable().interpolation(.high).frame(width: 74, height: 74)
                        .shadow(color: .black.opacity(0.14), radius: 5, y: 2)
                        .accessibilityHidden(true)
                }
                Label(state.isMirroring ? "Stop Mirroring" : "Mirror Phone",
                      systemImage: state.isMirroring ? "stop.fill" : "play.fill")
                    .font(.system(size: 14, weight: .semibold)).lineLimit(1)
            }
            .frame(width: column, height: column)
            .controlGlass(RoundedRectangle(cornerRadius: 36, style: .continuous))
        }
        .keyboardShortcut("m")
        .disabled(!state.isMirroring && (state.isBusy || !state.toolsFound))
    }

    private func switchButton(_ name: String, icon: String, active: Binding<Bool>,
                              restarts: Bool = false) -> some View {
        Button { active.wrappedValue.toggle() } label: {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(active.wrappedValue ? Color.blue : .primary)
                .frame(width: unit, height: unit)
                .background(active.wrappedValue ? Color.white : Color.clear, in: Circle())
                .controlGlass(Circle())
        }
        .accessibilityLabel(name).accessibilityValue(active.wrappedValue ? "On" : "Off")
        .help(name + (active.wrappedValue ? " · On" : " · Off") +
              (restarts ? " · Restarts the mirror" : ""))
    }

    private var actions: some View {
        HStack(alignment: .top, spacing: gap) {
            Button { state.showFiles() } label: { action("Files", "folder.fill") }
                .keyboardShortcut("f").disabled(state.adb == nil)
            Button { state.takeScreenshot() } label: { action("Screenshot", "camera.fill") }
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
            Menu { AppsMenu() } label: { action("Apps", "square.grid.2x2.fill") }
                .disabled(!state.toolsFound || state.isBusy)
        }
    }

    private func action(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 23, weight: .medium))
                .frame(width: unit, height: unit)
                .controlGlass(Circle())
            Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
        }
        .frame(width: unit).contentShape(Rectangle())
    }

    private var quality: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Quality").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(state.preset.summary).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(spacing: 0) {
                ForEach(QualityPreset.panelOrder) { preset in
                    let selected = state.preset == preset
                    Button { state.preset = preset } label: {
                        Text(preset.shortTitle).font(.system(size: 12, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? Color.black : Color.primary)
                            .frame(maxWidth: .infinity).frame(height: 26)
                            .contentShape(Capsule())
                    }
                    .help(preset.title).accessibilityLabel(preset.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .background {
                GeometryReader { proxy in
                    let presets = QualityPreset.panelOrder
                    let index = presets.firstIndex(of: state.preset) ?? 0
                    let step = proxy.size.width / CGFloat(presets.count)
                    Capsule().fill(.white).frame(width: step)
                        .offset(x: step * CGFloat(index))
                        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.9),
                                   value: index)
                }
            }
            .padding(2).background(.black.opacity(scheme == .dark ? 0.21 : 0.09), in: Capsule())
            .accessibilityElement(children: .contain).accessibilityLabel("Quality")
            .disabled(!state.canChangeStream)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .controlGlass(RoundedRectangle(cornerRadius: 30, style: .continuous), interactive: false)
    }

    private var notices: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let update = state.availableUpdate {
                    Button("Update to Phone Mirror \(update.version)…") { state.showUpdateWindow() }
                        .buttonStyle(.link)
                }
                if let message = state.busyMessage { Text(message).lineLimit(2) }
                if !state.toolsFound || (state.currentPhone == nil && state.devices.contains(where: { $0.state == "unauthorized" })) {
                    Text(state.statusText)
                }
                if let battery = state.battery, battery.isWarm, let temperature = battery.temperature {
                    Label("Phone is warm · \(Int(temperature.rounded())) °C", systemImage: "thermometer.high")
                        .foregroundStyle(.orange)
                }
                if state.wirelessActive { Text("Wireless debugging is on. Use a trusted network.") }
                if state.isOnHotspot { Text("This Mac is using your phone’s mobile data.") }
                if let line = state.mirroringLine { Text(line) }
                if let file = state.recordingFile {
                    Label(file.lastPathComponent, systemImage: "record.circle")
                        .foregroundStyle(.red).lineLimit(1).truncationMode(.middle)
                }
                StreamNotice().buttonStyle(.bordered)
                if state.pocketMode { Text("The phone screen stays dark. Stopping the mirror locks the phone.") }
                if state.visibility != .off, let line = state.quickShareLine {
                    Text(line).lineLimit(3)
                    if let end = state.visibleUntil { Text("Visibility ends at \(end, style: .time).") }
                }
                if let file = state.lastCapture {
                    Button("Show “\(file.lastPathComponent)” in Finder") { state.showLastCapture() }
                        .lineLimit(1).truncationMode(.middle).buttonStyle(.link)
                }
            }.padding(.bottom, 7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 8)
    }

    private var footer: some View {
        ZStack {
            HStack {
                Button { state.showSetup() } label: {
                    Image(systemName: "questionmark.circle").frame(width: 34, height: 34).controlGlass(Circle())
                }
                .help("Getting Started").accessibilityLabel("Getting Started")
                Spacer()
                Button { NSApp.terminate(nil) } label: {
                    Image(systemName: "power").frame(width: 34, height: 34).controlGlass(Circle())
                }
                .help("Quit Phone Mirror").accessibilityLabel("Quit Phone Mirror").keyboardShortcut("q")
            }
            Button { PreferencesWindow.shared.show() } label: {
                Label("Settings", systemImage: "gearshape.fill")
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 15).frame(height: 32).controlGlass(Capsule())
            }.keyboardShortcut(",")
        }
    }
}

extension QualityPreset {
    static let panelOrder: [Self] = [.auto, .lowLag, .lowLatency, .smooth, .best]

    var shortTitle: String {
        switch self {
        case .auto: return "Auto"
        case .lowLag: return "Saver"
        case .lowLatency: return "Fast"
        case .smooth: return "Smooth"
        case .best: return "Best"
        }
    }

    var summary: String {
        switch self {
        case .auto: return "Based on connection"
        case .lowLag: return "Data saver · 30 fps"
        case .lowLatency: return "Low latency · 60 fps"
        case .smooth: return "Smooth Wi-Fi · 60 fps"
        case .best: return "Best for USB · 60 fps"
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
