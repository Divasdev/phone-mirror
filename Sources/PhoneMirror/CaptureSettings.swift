import SwiftUI

/// This area's part of the Settings window.
struct CaptureToolsSettings: View {
    @ObservedObject var capture: CaptureTools

    var body: some View {
        CaptureFilesSettings(capture: capture, store: capture.store)
        PresentationSettings(presentation: capture.presentation)
    }
}

/// How the phone is presented. The same choices are in the presentation itself, under Options.
private struct PresentationSettings: View {
    @ObservedObject var presentation: Presentation

    var body: some View {
        SettingsGroup("Presentation", note: "“Present” is under More in the panel. Nothing on the phone is changed for a presentation.") {
            SettingRow("Background", icon: "paintpalette.fill", tint: .purple, first: true) {
                ColorPicker("Background", selection: Binding(get: { Color(nsColor: presentation.background) },
                                                             set: { presentation.background = NSColor($0) }), supportsOpacity: false).labelsHidden()
            }
            SettingSwitch("Frame around the phone", icon: "iphone.gen3", tint: .gray, isOn: $presentation.showsFrame)
            SettingSwitch("Show where I touch", "A ring under the mouse pointer while it presses on the phone.",
                          icon: "hand.tap.fill", tint: .blue, isOn: $presentation.showsTouches)
            SettingSwitch("Highlight the pointer", "A soft yellow light, so people can follow it.",
                          icon: "cursorarrow.rays", tint: .orange, isOn: $presentation.highlightsPointer)
            SettingSwitch("Hide the mirror window while presenting", "It carries on, also with a recording, and comes back afterwards.",
                          icon: "macwindow", tint: .teal, isOn: $presentation.hidesMirror)
        }
    }
}

/// Screenshots and recordings.
private struct CaptureFilesSettings: View {
    @ObservedObject var capture: CaptureTools
    @ObservedObject var store: CaptureStore

    var body: some View {
        SettingsGroup("Screenshots and recordings",
                      note: "The list keeps the kind, the date and a link to each file, for the newest \(CaptureStore.limit). It never contains pictures, and clearing it never deletes your files.") {
            folder(.screenshot, "Save screenshots in", icon: "camera.fill", tint: .green, first: true)
            folder(.recording, "Save recordings in", icon: "record.circle.fill", tint: .red)
            delay("Countdown before a screenshot", icon: "timer", tint: .orange, $capture.screenshotDelay)
            delay("Countdown before a recording", icon: "timer", tint: .orange, $capture.recordingDelay)
            SettingSwitch("Show a preview in the corner", "After a screenshot or a recording. It goes away by itself.",
                          icon: "rectangle.inset.bottomright.filled", tint: .blue, isOn: $capture.showsCard)
            SettingSwitch("Remember recent screenshots and recordings", "Off: the list is empty after you quit Phone Mirror.",
                          icon: "photo.stack.fill", tint: .teal, isOn: $store.isRemembered)
            SettingRow("Recent screenshots and recordings", icon: "clock.fill", tint: .gray) {
                HStack(spacing: 8) {
                    Button("Clear List") { store.clear() }.help("Your files stay where they are.")
                    Button("Show…") { capture.showList() }
                }
            }
        }
    }

    private func delay(_ title: String, icon: String, tint: Color, _ seconds: Binding<Int>) -> some View {
        SettingRow(title, icon: icon, tint: tint) {
            Picker(title, selection: seconds) {
                ForEach(Countdown.choices, id: \.self) { Text(Countdown.title($0)).tag($0) }
            }.labelsHidden().frame(width: 125)
        }
    }

    private func folder(_ kind: CaptureKind, _ title: String, icon: String, tint: Color, first: Bool = false) -> some View {
        let folders = capture.folders, place = folders.place(for: kind)
        let name = place.map { CaptureFolders.name($0.url) } ?? "?"
        return SettingRow(title, place?.note == nil ? name : "The folder you chose can’t be used right now. Using “\(name)”.",
                          icon: icon, tint: tint, first: first) {
            HStack(spacing: 8) {
                if folders.hasChoice(kind) {
                    Button("Use \(folders.usual(kind).map(CaptureFolders.name) ?? "Default")") { capture.setFolder(nil, for: kind) }
                }
                Button("Choose…") { capture.chooseFolder(for: kind) }
            }
        }
    }
}

extension CaptureTools {
    /// macOS's own folder chooser.
    func chooseFolder(for kind: CaptureKind) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = kind == .screenshot ? "Choose where screenshots are saved." : "Choose where recordings are saved."
        panel.directoryURL = folders.place(for: kind)?.url
        NSApp.activate()
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        setFolder(folder, for: kind)
    }

    func setFolder(_ folder: URL?, for kind: CaptureKind) {
        let worked = folders.choose(folder, for: kind)
        objectWillChange.send()
        if !worked {
            FriendlyError.info("This folder can’t be used.", "Phone Mirror isn’t allowed to save files there. Choose another one.")
        }
    }
}
