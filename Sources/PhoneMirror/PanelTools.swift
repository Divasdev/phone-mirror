import SwiftUI

/// Where the tools appear. The person chooses which four stand in the panel and which ones the toolbar
/// next to the mirror has. Everything else waits on the panel's "More" page.
@MainActor
final class ToolPlacement: ObservableObject {
    enum Place: String, CaseIterable {
        case panel = "panelTools", toolbar = "toolbarTools" // the names in the settings

        var limit: Int { self == .panel ? 4 : 6 }
        var standard: [Tool.ID] { self == .panel ? [.files, .screenshot, .record, .apps] : [.screenshot, .record] }
        var title: String { self == .panel ? "Panel" : "Toolbar" }

        /// The list of apps is a page of the panel, so it has no place in the toolbar.
        func takes(_ id: Tool.ID) -> Bool { self == .panel || id != .apps }
    }

    @Published private var chosen: [Place: [Tool.ID]] = [:]
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        for place in Place.allCases {
            // Names this version doesn't know are left out; an empty list is a choice too.
            guard let saved = defaults.stringArray(forKey: place.rawValue) else { chosen[place] = place.standard; continue }
            var seen = Set<Tool.ID>()
            chosen[place] = Array(saved.compactMap(Tool.ID.init(rawValue:))
                .filter { place.takes($0) && seen.insert($0).inserted }.prefix(place.limit))
        }
    }

    subscript(place: Place) -> [Tool.ID] { chosen[place] ?? [] }
    func has(_ id: Tool.ID, in place: Place) -> Bool { self[place].contains(id) }
    func canToggle(_ id: Tool.ID, in place: Place) -> Bool {
        place.takes(id) && (has(id, in: place) || self[place].count < place.limit)
    }

    func toggle(_ id: Tool.ID, in place: Place) {
        guard canToggle(id, in: place) else { return }
        if has(id, in: place) { chosen[place]?.removeAll { $0 == id } } else { chosen[place]?.append(id) }
        defaults.set(self[place].map(\.rawValue), forKey: place.rawValue)
    }

    func reset() {
        for place in Place.allCases {
            chosen[place] = place.standard
            defaults.removeObject(forKey: place.rawValue)
        }
    }
}

extension Tool {
    /// How the "More" page and the settings sort the tools.
    enum Section: String, CaseIterable {
        case windows = "Your phone on this Mac", files = "Files and clipboard", capture = "Capture"

        var ids: [Tool.ID] {
            switch self {
            case .windows: return [.miniMirror, .apps, .workspaces, .dockApps, .camera, .webcam, .presentation]
            case .files:   return [.files, .send, .recentPhotos, .copyFromPhone, .pasteToPhone]
            case .capture: return [.screenshot, .screenshotToClipboard, .record, .copyText, .captures]
            }
        }
    }
}

extension AppState {
    /// The tools that belong to the app itself and not to one of its areas.
    var coreTools: [Tool] {
        let ready = toolsFound && !isBusy
        return [
            Tool(id: .files, title: "Files", symbol: "folder", tint: .blue,
                 help: "Browse the phone’s files and copy them both ways (⌘F)", isEnabled: adb != nil) { [weak self] in self?.showFiles() },
            Tool(id: .send, title: "Send", symbol: "paperplane", tint: .blue,
                 help: "Send files, a text or a link to your phone (⌘D)") { [weak self] in self?.showSend() },
            Tool(id: .apps, title: "Apps", symbol: "square.grid.2x2", tint: .purple,
                 help: "Open a phone app, or pin the ones you use most (⌘A)", isEnabled: toolsFound, closesPanel: false) {},
            Tool(id: .screenshot, title: "Screenshot", symbol: "viewfinder", tint: .green,
                 help: "Save the phone’s screen as a picture (⌘S)", isEnabled: adb != nil && !isBusy,
                 closesPanel: false) { [weak self] in self?.takeScreenshot() },
            Tool(id: .record, title: recordingWanted ? "Stop" : "Record",
                 symbol: recordingWanted ? "stop.circle.fill" : "record.circle", tint: .red,
                 help: recordingWanted ? "Stop recording (⌘R)" : "Record the phone’s screen (⌘R)", isOn: recordingWanted,
                 isEnabled: ready && (recordingWanted || !recordingActive), closesPanel: false) { [weak self] in self?.perform(.record) },
            Tool(id: .camera, title: "Camera", symbol: cameraRecording != nil ? "video.circle.fill" : "video",
                 tint: cameraRecording != nil ? .red : .blue, help: "Show or record the phone’s camera in a window",
                 isOn: cameraWindow != nil, isEnabled: ready, choices: cameraChoices) {},
        ]
    }

    private var cameraChoices: [Tool.Choice] {
        if cameraWindow != nil {
            return [.init(cameraRecording != nil ? "Stop Camera Recording" : "Close Camera") { [weak self] in self?.closeCamera() }]
        }
        return [
            .init("Back Camera") { [weak self] in self?.openCamera(.back) },
            .init("Front Camera") { [weak self] in self?.openCamera(.front) },
            .init("Record Back Camera", newGroup: true) { [weak self] in self?.openCamera(.back, recording: true) },
            .init("Record Front Camera") { [weak self] in self?.openCamera(.front, recording: true) },
        ]
    }

    func tools(in place: ToolPlacement.Place) -> [Tool] {
        let all = tools
        return placement[place].compactMap { id in all.first { $0.id == id } }
    }
}

// MARK: - The panel

/// One tool as an icon with a word under it. The menu of a right click puts it elsewhere.
struct ToolTile: View {
    @EnvironmentObject private var state: AppState
    let tool: Tool
    var lines = 1
    let use: (Tool) -> Void

    var body: some View {
        Group {
            if tool.choices.isEmpty {
                Button { use(tool) } label: { label }
            } else {
                Menu { ToolChoices(tool: tool) } label: { label }
            }
        }
        .disabled(!tool.isEnabled)
        .help(tool.help).accessibilityLabel(tool.title).accessibilityHint(tool.help)
        .accessibilityValue(tool.isOn ? "On" : "")
        .contextMenu { PlacementMenu(placement: state.placement, id: tool.id) }
    }

    private var label: some View {
        VStack(spacing: 4) {
            Image(systemName: tool.symbol).font(.system(size: 17, weight: .medium)).frame(height: 22)
                .foregroundStyle(tool.isOn ? AnyShapeStyle(tool.tint) : AnyShapeStyle(.primary)).accessibilityHidden(true)
            Text(tool.title).font(.system(size: 10.5, weight: .medium)).multilineTextAlignment(.center)
                .foregroundStyle(tool.isOn ? AnyShapeStyle(tool.tint) : AnyShapeStyle(.primary))
                .lineLimit(lines).minimumScaleFactor(0.85)
                .frame(height: lines > 1 ? 27 : 14, alignment: .top)
        }
        .padding(.top, 6).padding(.bottom, 4)
        .frame(maxWidth: .infinity)
        .background(tool.tint.opacity(tool.isOn ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }
}

struct ToolChoices: View {
    let tool: Tool
    var body: some View {
        ForEach(tool.choices) { choice in
            if choice.newGroup { Divider() }
            Button(choice.title, action: choice.action)
        }
    }
}

private struct PlacementMenu: View {
    @ObservedObject var placement: ToolPlacement
    let id: Tool.ID

    var body: some View {
        ForEach(ToolPlacement.Place.allCases, id: \.self) { place in
            if place.takes(id) {
                Toggle("Show in the \(place.title)", isOn: Binding(get: { placement.has(id, in: place) },
                                                                  set: { _ in placement.toggle(id, in: place) }))
                    .disabled(!placement.canToggle(id, in: place))
            }
        }
    }
}

/// All tools, on a page of the panel.
struct MoreToolsPage: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.leavePanel) private var leavePanel
    let back: () -> Void
    let use: (Tool) -> Void

    var body: some View {
        let all = state.tools
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Button(action: back) {
                    Label("All tools", systemImage: "chevron.left").font(.headline).contentShape(Rectangle())
                }.keyboardShortcut(.cancelAction).accessibilityLabel("Back from All tools")
                Spacer()
                Button("Customize…") { PreferencesWindow.shared.show(.tools); leavePanel() }
                    .font(.callout).foregroundStyle(.blue).help("Choose what the panel and the toolbar show")
            }.frame(height: 26)
            ForEach(Tool.Section.allCases, id: \.self) { section in
                let tools = section.ids.compactMap { id in all.first { $0.id == id } }
                if !tools.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(section.rawValue).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.leading, 5).accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2, alignment: .top), count: 5), spacing: 2) {
                            ForEach(tools) { ToolTile(tool: $0, lines: 2, use: use) }
                        }
                    }
                }
            }
        }
        .buttonStyle(PanelPress())
    }
}

// MARK: - What must not be missed

/// A coloured line at the top of the panel: the battery, the phone's temperature or the connection
/// needs attention. Never behind "more".
struct PanelWarning: Equatable {
    var symbol: String, title: String, advice: String

    static func current(battery: PhoneBattery?, quality: ConnectionQuality?) -> PanelWarning? {
        var all: [PanelWarning] = []
        if let battery {
            if battery.percent <= 15, !battery.charging, !battery.full {
                all.append(.init(symbol: "battery.25percent", title: "Phone battery \(battery.percent)%", advice: "Plug it in soon."))
            }
            if battery.isWarm, let temperature = battery.temperature {
                all.append(.init(symbol: "thermometer.high", title: "Phone is warm, \(Int(temperature.rounded())) °C",
                                 advice: "Give it a break or some air."))
            }
        }
        if let quality, quality.link != .usb, quality.rating == .poor {
            all.append(.init(symbol: "wifi.exclamationmark", title: "Weak connection", advice: "Move closer or use a cable."))
        }
        guard var first = all.first else { return nil }
        if all.count > 1 { // no room for advice then
            first.title = all.map(\.title).joined(separator: " · ")
            first.advice = ""
        }
        return first
    }
}

struct PanelWarningView: View {
    let warning: PanelWarning
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 8) {
            Image(systemName: warning.symbol).font(.system(size: 13, weight: .semibold)).frame(width: 18)
            Text(warning.title).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Text(warning.advice).lineLimit(1).opacity(0.85)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(Color.caution)
        .padding(.horizontal, 10).frame(height: 30)
        .background(.orange.opacity(scheme == .dark ? 0.17 : 0.16), in: shape)
        .overlay(shape.strokeBorder(.orange.opacity(0.35), lineWidth: 0.8))
        .accessibilityElement(children: .ignore).accessibilityLabel("Warning: \(warning.title). \(warning.advice)")
        .help([warning.title, warning.advice].filter { !$0.isEmpty }.joined(separator: ". "))
    }
}

// MARK: - Settings

/// Every tool with two ticks: in the panel, in the toolbar.
struct ToolPlacementSettings: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject var placement: ToolPlacement

    var body: some View {
        let all = state.tools
        SettingsGroup("Where the tools appear",
                      note: "Up to \(ToolPlacement.Place.panel.limit) tools in the panel and \(ToolPlacement.Place.toolbar.limit) in the toolbar next to the mirror. All of them are under More in the panel.") {
            HStack(spacing: 0) {
                Button("Reset") { placement.reset() }.controlSize(.small)
                Spacer()
                ForEach(ToolPlacement.Place.allCases, id: \.self) { place in
                    Text("\(place.title) \(placement[place].count)/\(place.limit)").monospacedDigit().frame(width: 84)
                }
            }.font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.vertical, 7)
            ForEach(Tool.Section.allCases.flatMap(\.ids).compactMap { id in all.first { $0.id == id } }) { tool in
                let title = tool.id == .record ? "Record" : tool.title
                SettingRow(title, icon: tool.symbol, tint: tool.tint) {
                    ForEach(ToolPlacement.Place.allCases, id: \.self) { place in
                        Toggle("\(title) in the \(place.title.lowercased())",
                               isOn: Binding(get: { placement.has(tool.id, in: place) }, set: { _ in placement.toggle(tool.id, in: place) }))
                            .toggleStyle(.checkbox).labelsHidden()
                            .disabled(!placement.canToggle(tool.id, in: place))
                            .opacity(place.takes(tool.id) ? 1 : 0)
                            .frame(width: 84)
                    }
                }
            }
        }
    }
}
