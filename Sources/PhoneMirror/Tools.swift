import Combine
import SwiftUI

/// Things the app can do besides mirroring. Every one of them is described once, here and in the area it
/// belongs to, and can then be put in the panel, in the toolbar next to the mirror and behind a keyboard
/// shortcut. The areas are MacTools.swift, ShareTools.swift and CaptureTools.swift.
struct Tool: Identifiable {
    /// Saved in the settings by these names, so they never change.
    enum ID: String, CaseIterable, Identifiable {
        // The app itself (PanelTools.swift)
        case files, send, apps, screenshot, record, camera
        // Mac windows
        case miniMirror, workspaces, dockApps
        // Files and sharing
        case recentPhotos, copyFromPhone, pasteToPhone, sendSelection
        // Capture
        case copyText, presentation, screenshotToClipboard, captures, webcam
        var id: Self { self }
    }

    let id: ID
    /// A few words for a button, e.g. "Mini Mirror".
    let title: String
    let symbol: String
    let tint: Color
    /// One plain sentence.
    let help: String
    /// It is running or switched on right now.
    var isOn = false
    /// Possible right now. When not, `help` should say what is missing.
    var isEnabled = true
    /// It opens a window, which the panel would cover.
    var closesPanel = true
    /// When there are several ways to use it, a click offers these in a menu and `action` does nothing.
    var choices: [Choice] = []
    let action: @MainActor () -> Void

    struct Choice: Identifiable {
        let title: String
        var newGroup = false
        let action: @MainActor () -> Void
        var id: String { title }

        init(_ title: String, newGroup: Bool = false, action: @escaping @MainActor () -> Void) {
            self.title = title
            self.newGroup = newGroup
            self.action = action
        }
    }
}

/// One of the app's areas: its tools, and what it has to know about the rest of the app.
@MainActor
protocol ToolArea: ObservableObject where ObjectWillChangePublisher == ObservableObjectPublisher {
    /// The tools as they are right now. Called while drawing: no work, no waiting.
    func tools(for state: AppState) -> [Tool]
    /// The app has started. Nothing may run in the background just because of this.
    func appStarted(_ state: AppState)
    /// The mirror has started or ended (also between the two halves of a restart), or the phone in use is another one.
    func mirrorChanged(_ state: AppState)
    /// Something of this area is in use that an update, a restart or a support card must not interrupt.
    var isBusy: Bool { get }
    /// The toolbar next to the mirror would be in the way (e.g. while presenting).
    var hidesToolbar: Bool { get }
    /// The app is quitting: stop programs, close links, remove temporary files. Must return within a second or two.
    func quit(_ state: AppState)
}

extension ToolArea {
    func appStarted(_ state: AppState) {}
    func mirrorChanged(_ state: AppState) {}
    var isBusy: Bool { false }
    var hidesToolbar: Bool { false }
    func quit(_ state: AppState) {}
}

extension AppState {
    /// All areas, for what concerns every one of them.
    var areas: [any ToolArea] { [mac, share, capture] }

    var tools: [Tool] { coreTools + areas.flatMap { $0.tools(for: self) } }
    func tool(_ id: Tool.ID) -> Tool? { tools.first { $0.id == id } }

    /// From a shortcut or the toolbar. Beeps when it isn't possible right now.
    func use(_ id: Tool.ID) {
        guard let tool = tool(id), tool.isEnabled else { return NSSound.beep() }
        tool.action()
    }

    /// The panel only watches this object, so a change in an area is passed on.
    func connectAreas() {
        areaChanges = [mac.objectWillChange, share.objectWillChange, capture.objectWillChange, placement.objectWillChange].map { changes in
            changes.sink { [weak self] in
                self?.objectWillChange.send()
                DispatchQueue.main.async { self?.updateToolbar() } // once the change is in place
            }
        }
    }

    /// A line of the app's own to the phone in use, not opened yet. nil when there is no phone.
    func newLink(_ options: PhoneLink.Options) -> PhoneLink? {
        guard let adb, let phone = currentPhone, phone.isReady else { return nil }
        return PhoneLink(adb: adb, serial: phone.serial, options: options)
    }
}
