import SwiftUI

/// The short lines at the bottom of the panel: what is going on right now, the most important first.
/// At most three are shown; the rest wait under "more". The warning about wireless debugging is never
/// one of those: it is always in sight while it applies.
struct PanelNotice: Identifiable {
    enum Tone { case plain, warning, recording }

    let id: String
    var text: String
    var symbol: String?
    var tone = Tone.plain
    var isBusy = false
    var alwaysShown = false
    /// What a click does, and the button's own title when the text isn't the button.
    var action: (() -> Void)?
    var button: String?
    /// The click opens a window, which the panel would cover: it goes away.
    var opensWindow = false

    /// Splits the notices into those shown as lines and those behind "more".
    static func arrange(_ all: [PanelNotice], room: Int = 3) -> (shown: [PanelNotice], more: [PanelNotice]) {
        guard all.count > room else { return (all, []) }
        // "more" needs a line for itself.
        let free = max(0, room - 1 - all.filter(\.alwaysShown).count)
        let picked = Set(all.filter { !$0.alwaysShown }.prefix(free).map(\.id))
        return (all.filter { $0.alwaysShown || picked.contains($0.id) },
                all.filter { !$0.alwaysShown && !picked.contains($0.id) })
    }
}

extension AppState {
    /// Everything worth saying at the moment, the most urgent first.
    func panelNotices(connected: Bool) -> [PanelNotice] {
        var list: [PanelNotice] = []
        if let message = busyMessage { list.append(.init(id: "busy", text: message, isBusy: true)) }
        if needsApply, !recordingActive {
            list.append(.init(id: "apply", text: "Changes restart the mirror.", action: { [weak self] in self?.applyStreamChanges() },
                              button: "Apply Now"))
        }
        list += mac.notices(for: self)
        if visibility != .off, case .failed = quickShareStatus, let line = quickShareLine {
            list.append(.init(id: "share-problem", text: line, symbol: "exclamationmark.triangle.fill", tone: .warning))
        }
        if phoneAlertsOn, let problem = alertsProblem {
            list.append(.init(id: "alerts", text: problem.words, symbol: "bell.slash", tone: .warning))
        }
        if wirelessActive {
            list.append(.init(id: "wireless", text: "Wireless debugging is on. Use trusted Wi-Fi.", symbol: "lock.open", alwaysShown: true))
        }
        if let line = share.clipboard.panelLine {
            list.append(.init(id: "clipboard", text: line, symbol: "arrow.left.arrow.right",
                              action: { [weak self] in self?.share.clipboard.syncIsWanted = false }, button: "Switch Off"))
        }
        if isOnHotspot {
            list.append(.init(id: "hotspot", text: "Using your phone’s mobile data.", symbol: "personalhotspot"))
        }
        if let file = lastCapture {
            list.append(.init(id: "capture", text: "Show “\(file.lastPathComponent)”", symbol: "photo", action: { [weak self] in self?.showLastCapture() },
                              opensWindow: true))
        }
        if let update = availableUpdate {
            list.append(.init(id: "update", text: "Update to Phone Mirror \(update.version)…", symbol: "arrow.down.circle",
                              action: { [weak self] in self?.showUpdateWindow() }, opensWindow: true))
        }
        if visibility != .off, let line = quickShareLine {
            if case .failed = quickShareStatus {} else {
                let end = visibleUntil.map { " until \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
                list.append(.init(id: "share", text: line + end, symbol: "antenna.radiowaves.left.and.right"))
            }
        }
        if let line = mirroringLine { list.append(.init(id: "mirroring", text: line, symbol: "rectangle.on.rectangle")) }
        if phoneInHand {
            list.append(.init(id: "pocket", text: "Your phone’s screen is on.", symbol: "sun.max",
                              action: { [weak self] in Task { await self?.putPhoneAway() } }, button: "Make It Dark"))
        } else if phoneIsDark {
            list.append(.init(id: "pocket", text: "Your phone is dark (Pocket mode).", symbol: "moon",
                              action: { [weak self] in Task { if await self?.takePhoneInHand() == false { NSSound.beep() } } },
                              button: "Use Phone"))
        } else if pocketMode && connected {
            list.append(.init(id: "pocket", text: "Stopping the mirror locks the phone.", symbol: "moon"))
        }
        return list
    }
}

/// A recording that is running can't be overlooked: a red line at the top of the panel with the time, Pause and Stop.
struct RecordingBanner: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let recording = state.capture.recording, paused = recording.isPaused
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 7) {
            if recording.isJoining {
                ProgressView().controlSize(.small).tint(.white).environment(\.colorScheme, .dark)
                Text("Saving your video…").fontWeight(.semibold)
                Spacer(minLength: 0)
            } else {
                Image(systemName: paused ? "pause.circle.fill" : "record.circle.fill").font(.system(size: 14, weight: .semibold))
                    .symbolEffect(.pulse, options: .repeating, isActive: !still && !paused).accessibilityHidden(true)
                Text(paused ? "Paused" : recording.startedAt == nil ? "Starting to record…" : "Recording").fontWeight(.semibold)
                    .help("While recording, sound, quality and On top can’t be changed.")
                RecordingTimeLabel(clock: recording.clock).font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
                Button { paused ? state.resumeRecording() : state.pauseRecording() } label: {
                    key(Image(systemName: paused ? "play.fill" : "pause.fill").font(.system(size: 10, weight: .bold)))
                }
                .disabled(!state.canPauseRecording)
                .help(paused ? "Go on recording. The mirror restarts for a moment." : "Pause the recording. The mirror restarts for a moment.")
                .accessibilityLabel(paused ? "Resume Recording" : "Pause Recording")
                Button { state.stopRecording() } label: { key(Text("Stop").font(.system(size: 11.5, weight: .bold))) }
                    .disabled(state.isBusy).help("Stop and save the video (⌘R)").accessibilityLabel("Stop Recording")
            }
        }
        .font(.system(size: 11.5)).lineLimit(1).foregroundStyle(.white)
        .padding(.leading, 10).padding(.trailing, 6).frame(height: 32)
        .background((paused ? Color(red: 0.42, green: 0.32, blue: 0.34) : Color(red: 0.75, green: 0.13, blue: 0.18)).gradient, in: shape)
    }

    private func key(_ content: some View) -> some View {
        content.padding(.horizontal, 10).frame(minWidth: 32).frame(height: 21)
            .background(.white.opacity(0.22), in: Capsule()).contentShape(Capsule())
    }
}

struct PanelNotices: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.leavePanel) private var leavePanel
    @ObservedObject var frameRate: FrameRate // its number is in one of the lines
    let connected: Bool
    var room = 3

    var body: some View {
        let (shown, more) = PanelNotice.arrange(state.panelNotices(connected: connected), room: state.recordingActive ? 2 : room)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(shown) { line($0) }
            if !more.isEmpty {
                Menu {
                    ForEach(more) { notice in
                        if let action = action(of: notice) {
                            Button(notice.button.map { "\(notice.text) \($0)" } ?? notice.text, action: action)
                        } else {
                            Text(notice.text)
                        }
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "ellipsis.circle").frame(width: 17)
                        Text("\(more.count) more")
                    }.foregroundStyle(.blue).contentShape(Rectangle())
                }
                .accessibilityLabel("\(more.count) more notes")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 5).padding(.top, shown.isEmpty ? 0 : 11)
    }

    private func action(of notice: PanelNotice) -> (() -> Void)? {
        guard let action = notice.action, notice.opensWindow else { return notice.action }
        return { action(); leavePanel() }
    }

    private func line(_ notice: PanelNotice) -> some View {
        HStack(spacing: 7) {
            if notice.isBusy {
                ProgressView().controlSize(.small).scaleEffect(0.8).frame(width: 17, height: 15)
            } else if let symbol = notice.symbol {
                Image(systemName: symbol).font(.system(size: 11, weight: .medium)).frame(width: 17).accessibilityHidden(true)
            }
            if let action = action(of: notice), notice.button == nil {
                Button(action: action) { Text(notice.text).lineLimit(1).truncationMode(.middle) }.foregroundStyle(.blue)
            } else {
                Text(notice.text).lineLimit(notice.tone == .warning || notice.isBusy ? 2 : 1)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let action = action(of: notice), let title = notice.button {
                Spacer(minLength: 4)
                Button(title, action: action).foregroundStyle(.blue).fontWeight(.semibold).disabled(state.isBusy)
            }
        }
        .foregroundStyle(notice.tone == .warning ? AnyShapeStyle(Color.caution) : notice.tone == .recording ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        .help(notice.text)
    }
}

/// Puts the panel away. It lies above every window, so whatever opens one calls this; outside the panel it does nothing.
private struct LeavePanel: EnvironmentKey { static let defaultValue: @MainActor () -> Void = {} }
extension EnvironmentValues {
    var leavePanel: @MainActor () -> Void {
        get { self[LeavePanel.self] }
        set { self[LeavePanel.self] = newValue }
    }
}
