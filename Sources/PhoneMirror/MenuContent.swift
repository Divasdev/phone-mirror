import SwiftUI

struct MenuContent: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(spacing: 12) {
            if let version = state.availableUpdate {
                Button { state.showUpdateWindow() } label: {
                    Label("Update to Phone Mirror \(version.version)…", systemImage: "arrow.down.circle")
                }.buttonStyle(.link)
            }
            phone
            actions
            Divider()
            VStack(spacing: 10) {
                HStack {
                    Label("Pocket mode", systemImage: "moon")
                    Spacer()
                    Toggle("Pocket mode", isOn: $state.pocketMode)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .disabled(!state.canChangeStream)
                        .help("Keep the phone screen dark. Changing this restarts the mirror.")
                }
                if state.pocketMode {
                    caption("The phone screen stays dark. Stopping the mirror locks the phone.")
                }
                HStack {
                    Label("Quality", systemImage: "slider.horizontal.3")
                    Spacer()
                    Picker("Quality", selection: $state.preset) {
                        ForEach(QualityPreset.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().frame(width: 154, alignment: .trailing).disabled(!state.canChangeStream)
                }
                StreamNotice()
                ShareControl()
            }
            Divider()
            HStack(spacing: 14) {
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
                } label: { Label("Connect", systemImage: "cable.connector") }
                .menuStyle(.borderlessButton).fixedSize()
                Spacer()
                Button("Settings…") { PreferencesWindow.shared.show() }.keyboardShortcut(",")
                Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }.buttonStyle(.borderless)
        }
        .padding(16)
        .frame(width: 348)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var phone: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "smartphone").font(.system(size: 25, weight: .medium))
                    .foregroundStyle(state.currentPhone == nil ? Color.secondary : Color.accentColor)
                    .frame(width: 34, height: 40)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.currentPhone?.model ?? (state.currentPhone == nil ? "Phone Mirror" : "Android phone"))
                        .font(.headline).lineLimit(1)
                    if let target = state.currentPhone {
                        let link = target.connection == .usb ? "USB" : state.isHotspot(target) ? "Hotspot" : "Wi-Fi"
                        HStack(spacing: 4) {
                            Text(link)
                            if let quality = state.quality {
                                Text("· \(quality.rating.rawValue)")
                                if let ms = quality.ping?.medianMs { Text("· \(Int(ms.rounded())) ms") }
                            } else if state.isCheckingQuality { Text("· Checking…") }
                        }.font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text(state.statusText).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let battery = state.battery, state.currentPhone != nil {
                    Label("\(battery.percent)%", systemImage: battery.charging ? "bolt.fill" : "battery.\(Int((Double(battery.percent) / 25).rounded()) * 25)percent")
                        .labelStyle(.titleAndIcon).fixedSize().help(battery.menuLine)
                        .foregroundStyle(battery.isWarm || battery.percent <= 15 ? Color.orange : Color.primary)
                }
            }
            if let battery = state.battery, battery.isWarm { caption(battery.menuLine) }
            if let line = state.mirroringLine { caption(line) }
            if let file = state.recordingFile {
                Label(file.lastPathComponent, systemImage: "record.circle")
                    .foregroundStyle(.red).font(.callout).lineLimit(1).truncationMode(.middle)
            }
            if state.wirelessActive { caption("Wireless debugging is on. Use a trusted network.") }
            if state.isOnHotspot { caption("This Mac is using your phone’s mobile data.") }
            if let message = state.busyMessage {
                HStack { ProgressView().controlSize(.small); Text(message).lineLimit(1) }
            }
        }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            Button {
                if state.isMirroring { state.stopMirroring() } else { state.mirror() }
            } label: {
                Label(state.isMirroring ? "Stop Mirroring" : "Mirror Phone",
                      systemImage: state.isMirroring ? "stop.fill" : "rectangle.on.rectangle")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 3)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut("m")
            .disabled(!state.isMirroring && (state.isBusy || !state.toolsFound))
            HStack(spacing: 6) {
                Button { state.showFiles() } label: { action("Files", "folder") }
                    .keyboardShortcut("f").disabled(state.adb == nil)
                Button { state.takeScreenshot() } label: { action("Screenshot", "camera") }
                    .keyboardShortcut("s").disabled(state.adb == nil || state.isBusy)
                Button {
                    if state.recordingWanted { state.stopRecording() } else { state.startRecording() }
                } label: {
                    action(state.recordingWanted ? "Stop" : "Record", state.recordingWanted ? "stop.circle.fill" : "record.circle")
                        .foregroundStyle(state.recordingWanted ? Color.red : Color.primary)
                }.keyboardShortcut("r").disabled(!state.toolsFound || state.isBusy || (!state.recordingWanted && state.recordingActive))
                Menu { AppsMenu() } label: { action("Apps", "square.grid.2x2") }
                    .menuStyle(.button).menuIndicator(.hidden).disabled(!state.toolsFound || state.isBusy)
            }.buttonStyle(.plain)
            if let file = state.lastCapture {
                Button("Show “\(file.lastPathComponent)” in Finder") { state.showLastCapture() }
                    .lineLimit(1).truncationMode(.middle).buttonStyle(.link).font(.callout)
            }
            if state.currentPhone == nil && !state.isBusy {
                Button("Getting Started…") { state.showSetup() }.buttonStyle(.link)
            }
        }
    }

    private func action(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 16)).frame(height: 18)
            Text(title).font(.caption).lineLimit(1)
        }.frame(width: 74, height: 52)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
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
