import Combine
import SwiftUI

/// Files and sharing: recent photos, the clipboard, and sending from Finder and other apps.
@MainActor
final class ShareTools: ToolArea {
    private let defaults: UserDefaults
    let clipboard: SmartClipboard
    private var changes: AnyCancellable?
    private var telling: Task<Void, Never>?
    /// "Send to Android" in Finder and other apps (FinderShare.swift).
    private let services = SendServices { SendWindowController.shared.show($0) }

    /// Until 1.6 the mirror passed every copied text on by itself. People who used it then are told once that this
    /// is a switch now.
    static let toldKey = "clipboardChangeTold"
    var tellAfter: Duration = .seconds(6) // the mirror first
    /// Shows a notice with a button. Nothing, until the app has really started: the tests make areas, too.
    var tell: (ActionNotice, @escaping () -> Void) -> Void = { _, _ in }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        clipboard = SmartClipboard(defaults: defaults)
        // Somebody new has nothing to be told. (AppState writes this mark right after making its areas.)
        if defaults.object(forKey: "settingsVersion") == nil { defaults.set(true, forKey: Self.toldKey) }
        changes = clipboard.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    func tools(for state: AppState) -> [Tool] {
        let phone = state.phoneToSendTo
        let shared = clipboard.isSyncing ? " The clipboard is shared automatically right now." : ""
        return [
            Tool(id: .recentPhotos, title: "Recent Photos", symbol: "photo.on.rectangle.angled", tint: .orange,
                 help: phone == nil ? "Connect your phone to see its newest photos and screenshots."
                                    : "Your phone’s newest photos and screenshots, to drag, copy or save.",
                 isEnabled: phone != nil) { RecentPhotosWindow.shared.show() },
            Tool(id: .copyFromPhone, title: "Copy from Phone", symbol: "doc.on.clipboard", tint: .orange,
                 help: phone == nil ? "Connect your phone to copy texts from it."
                                    : "Copies the text that is selected on your phone to this Mac." + shared,
                 isOn: clipboard.isSyncing, isEnabled: phone != nil, closesPanel: false) { [weak self, weak state] in
                self?.clipboard.copyFromPhone(state?.clipboardPhone)
            },
            Tool(id: .pasteToPhone, title: "Paste to Phone", symbol: "arrow.right.doc.on.clipboard", tint: .orange,
                 help: phone == nil ? "Connect your phone to give it a text from this Mac."
                                    : "Puts the text you copied on this Mac on your phone." + shared,
                 isOn: clipboard.isSyncing, isEnabled: phone != nil, closesPanel: false) { [weak self, weak state] in
                self?.clipboard.pasteToPhone(state?.clipboardPhone)
            },
        ]
    }

    func appStarted(_ state: AppState) {
        // Only what a copy of the app that was killed left behind.
        DispatchQueue.global(qos: .utility).async { PrivateFolder.removeLeftovers() }
        clipboard.makeLink = { [weak state] options, serial in
            state?.adb.map { PhoneLink(adb: $0, serial: serial, options: options) }
        }
        clipboard.tell = { ActionNoticePanel.shared.show($0) }
        clipboard.handOver = { SendWindowController.shared.show($0) }
        clipboard.worked = { [weak state] in state?.somethingWorked() }
        tell = { ActionNoticePanel.shared.show($0, action: $1) }
        services.register(defaults: defaults)
    }

    func mirrorChanged(_ state: AppState) {
        // Only the phone that is in the mirror: while a mirror starts, its number comes a moment later, and while
        // a lost phone is being looked for, the number stays although no mirror runs.
        let phone = state.clipboardPhone.flatMap { $0.isMirrored ? $0 : nil }
        clipboard.follow(phone)
        if phone != nil { tellAboutTheChange() } else { telling?.cancel() }
    }

    private func tellAboutTheChange() {
        guard !defaults.bool(forKey: Self.toldKey), !clipboard.syncIsWanted else { return }
        telling?.cancel()
        telling = Task { [weak self, tellAfter] in
            try? await Task.sleep(for: tellAfter)
            guard !Task.isCancelled, let self else { return }
            self.defaults.set(true, forKey: Self.toldKey)
            self.tell(.clipboardChange) { [weak self] in self?.clipboard.syncIsWanted = true }
        }
    }

    var isBusy: Bool { RecentPhotos.shared.transfers.isBusy || clipboard.isWorking }

    func quit(_ state: AppState) {
        telling?.cancel()
        clipboard.quit()
        RecentPhotos.shared.quit()
        FileBrowser.shared.windowClosed()
        PhoneSending.shared.windowClosed()
    }
}

extension AppState {
    var clipboardPhone: SmartClipboard.Phone? {
        phoneToSendTo.map { SmartClipboard.Phone(serial: $0.serial, name: $0.name, isMirrored: $0.isMirrored) }
    }
}

extension ActionNotice {
    static let clipboardChange = ActionNotice(
        symbol: "clipboard", title: "Your clipboard is no longer shared by itself",
        detail: "Before, every text you copied on the phone or the Mac went to the other one. ⌘C and ⌘V in the mirror still work. You can switch sharing on in Settings → Tools.",
        button: "Share Automatically")
}

/// This area's part of the Settings window.
struct ShareToolsSettings: View {
    @ObservedObject var share: ShareTools

    var body: some View {
        ClipboardSettings(clipboard: share.clipboard)
        FinderSettings()
    }
}

struct FinderSettings: View {
    static let keyboard = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!

    var body: some View {
        SettingsGroup("Finder and other apps", note: "Right-click files in Finder and choose Send to Android. In other apps, select a text or a link, right-click and choose Send Text to Android. Both may be under Services. The Send to Phone window opens then, and nothing is sent before you click there.") {
            SettingLink("Change the menu entries", "Give them keys or hide them: Keyboard → Keyboard Shortcuts → Services.",
                        icon: "contextualmenu.and.cursorarrow", tint: .gray, first: true) { NSWorkspace.shared.open(Self.keyboard) }
        }
    }
}

struct ClipboardSettings: View {
    @ObservedObject var clipboard: SmartClipboard

    var body: some View {
        SettingsGroup("Clipboard", note: "Only texts, up to \(SmartClipboard.longestSynced.formatted()) characters. What password managers mark as secret stays on this Mac. Android doesn’t say when a text on the phone is secret, so switch this off before you copy passwords there. Nothing is kept or written down.") {
            SettingSwitch("Share the clipboard while mirroring",
                          clipboard.statusLine ?? "What you copy on the phone or this Mac is on both. ⌘C and ⌘V in the mirror work without this.",
                          icon: "arrow.left.arrow.right", tint: .orange, isOn: $clipboard.syncIsWanted, first: true)
            SettingSwitch("Paste where the cursor is", "Paste to Phone also pastes the text into the mirrored phone. Off: it only goes on the phone’s clipboard.",
                          icon: "text.cursor", tint: .orange, isOn: $clipboard.pastesAtCursor)
        }
    }
}
