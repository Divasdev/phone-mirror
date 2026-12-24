import SwiftUI

/// What the "Getting Started" window shows. It looks for the phone every two seconds, but
/// only while the window is open.
@MainActor
final class SetupGuide: ObservableObject {
    static let shared = SetupGuide()

    enum Route { case choose, usb, share }
    @Published var route = Route.choose

    enum PhoneStatus: Equatable {
        case looking          // first check not finished yet
        case notFound
        case waitingForAllow  // plugged in, but the popup on the phone wasn't answered
        case ready(String)    // how it is connected, e.g. "USB cable"

        /// Reads the status off adb's list of phones.
        static func from(_ devices: [Device]) -> PhoneStatus {
            let ready = devices.filter(\.isReady)
            if ready.contains(where: { $0.connection == .usb }) { return .ready("USB cable") }
            if ready.contains(where: { $0.connection == .wifi }) { return .ready("Wi-Fi") }
            if devices.contains(where: { $0.state == "unauthorized" }) { return .waitingForAllow }
            return .notFound
        }

        var isReady: Bool {
            if case .ready = self { return true }
            return false
        }
        /// A phone that answers at all has USB debugging switched on.
        var debuggingIsOn: Bool { isReady || self == .waitingForAllow }
    }

    @Published private(set) var phone = PhoneStatus.looking
    @Published private(set) var engineLine = "Checking…"
    let engineFound: Bool

    private var timer: Timer?

    private init() {
        engineFound = AppState.shared.toolsFound
    }

    /// A fixed state, for pictures of the window (nothing is looked up).
    init(engineFound: Bool, engineLine: String, phone: PhoneStatus) {
        self.engineFound = engineFound
        self.engineLine = engineLine
        self.phone = phone
    }

    func windowOpened() {
        windowClosed()
        route = .choose
    }

    func startUSB() {
        route = .usb
        phone = .looking
        describeEngine()
        check()
        timer?.invalidate()
        let timer = Timer(timeInterval: 2, repeats: true) { _ in
            Task { @MainActor in SetupGuide.shared.check() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func windowClosed() {
        timer?.invalidate()
        timer = nil
    }

    private func check() {
        guard let adb = AppState.shared.adb else {
            phone = .notFound
            return
        }
        Task {
            let devices = await adb.devices()
            guard route == .usb else { return }
            phone = PhoneStatus.from(devices.filter { $0.connection == .usb })
        }
    }

    /// e.g. "scrcpy 5.0, included in the app"
    private func describeEngine() {
        guard let scrcpy = AppState.shared.scrcpyURL, let adb = AppState.shared.adb else {
            engineLine = "Not found on this Mac"
            return
        }
        let place = ToolLocator.usesBuiltInScrcpy ? "included in the app" : "from Homebrew"
        engineLine = "Found, \(place)"
        Task {
            let output = await ProcessRunner.run(scrcpy, ["--version"], environment: adb.environment, timeout: 5).stdout
            // First line: "scrcpy 5.0 <https://github.com/Genymobile/scrcpy>"
            let words = output.split(separator: "\n").first?.split(separator: " ") ?? []
            if words.count >= 2, words[0] == "scrcpy" { engineLine = "scrcpy \(words[1]), \(place)" }
        }
    }
}

/// Opens the "Getting Started" window.
@MainActor
final class SetupWindowController: NSObject, NSWindowDelegate {
    static let shared = SetupWindowController()
    private var window: NSWindow?

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        SetupGuide.shared.windowOpened()
        if window == nil {
            let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 560),
                                     styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Getting Started"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(
                rootView: SetupView().environmentObject(SetupGuide.shared))
            window.center()
            window.delegate = self
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        SetupGuide.shared.windowClosed()
    }
}

struct SetupView: View {
    @EnvironmentObject private var guide: SetupGuide

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if guide.route != .choose {
                Button { guide.windowOpened() } label: {
                    Label("Connection options", systemImage: "chevron.left")
                }.buttonStyle(.link)
            }
            switch guide.route {
            case .choose: choices
            case .usb: usb
            case .share: sharing
            }
            Spacer(minLength: 0)
            Divider()
            Label("Open Phone Mirror from the menu bar. You can turn off anonymous usage counts and daily update checks in Settings.",
                  systemImage: "menubar.arrow.up.rectangle")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(26)
        .frame(width: 514, height: 540, alignment: .topLeading)
        .mirrorBackground()
        .onChange(of: guide.phone) { _, phone in
            if phone.isReady { Announcement.say("Phone connected") }
            if phone == .waitingForAllow { Announcement.say("Your phone asks for permission. Unlock it and tap Allow.") }
        }
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                PhonePortrait(height: 62)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Connect your phone").font(.title.bold())
                    Text("Control your Android phone from this Mac or just receive files.")
                        .foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 5)
            VStack(spacing: 0) {
                choice("Pair over Wi-Fi", "Scan a QR code on Android 11 or later.", "qrcode.viewfinder") {
                    SetupWindowController.shared.close()
                    AppState.shared.showPairing()
                }.disabled(!guide.engineFound)
                Divider().padding(.leading, 58)
                choice("Use a USB cable", "Mirror with a wired connection.", "cable.connector") {
                    guide.startUSB()
                }.disabled(!guide.engineFound)
                Divider().padding(.leading, 58)
                choice("Receive with Quick Share", "Transfer files without USB debugging.", "arrow.down.circle") {
                    guide.route = .share
                }
            }.mirrorGroup()
            if !guide.engineFound {
                Button("Mirroring tools missing. Download Phone Mirror again…") { AppState.shared.openDownloadPage() }
                    .buttonStyle(.link)
            }
        }
    }

    private func choice(_ title: String, _ detail: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 21, weight: .medium)).foregroundStyle(.blue).frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    Text(detail).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.callout.bold()).foregroundStyle(.secondary)
            }.padding(.horizontal, 16).frame(height: 69).contentShape(Rectangle())
        }.buttonStyle(ControlPress())
    }

    private var sharing: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Receive with Quick Share").font(.title.bold())
            GuideStep(1, "Join the same Wi-Fi on both devices. Choose how long this Mac stays visible.")
            ShareControl().environmentObject(AppState.shared).padding(14).mirrorGroup()
            GuideStep(2, "On your phone, select a file, tap Share → Quick Share and choose this Mac.")
            GuideStep(3, "Check the code if shown, then click Accept. Files go to Downloads. Text and links go to the clipboard.")
            HStack {
                Spacer()
                Button("Done") { SetupWindowController.shared.close() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func tip(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(.blue).frame(width: 20).accessibilityHidden(true)
            Text(text).foregroundStyle(.secondary)
        }
    }

    private var usb: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect with USB").font(.title.bold())
            if guide.phone.isReady {
                HStack(spacing: 16) {
                    PhonePortrait(height: 64)
                    VStack(alignment: .leading, spacing: 6) {
                        Label { Text("Phone connected") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }.font(.headline)
                        Text("Use your Mac’s keyboard and pointer to control the phone. To switch to Wi-Fi, click the phone name in the menu bar panel and choose Go Wireless before unplugging.")
                    }
                }.padding(18).mirrorGroup()
                Button("Mirror Phone") {
                    SetupWindowController.shared.close()
                    AppState.shared.mirror()
                }.buttonStyle(MirrorButtonStyle()).keyboardShortcut(.defaultAction)
                VStack(alignment: .leading, spacing: 9) {
                    Text("Worth trying next").font(.headline)
                    tip("square.grid.2x2", "Open a phone app in its own Mac window: Apps in the panel.")
                    tip("paperplane", "Send files, a text or a link to the phone: Send to Phone.")
                    tip("keyboard", "Mirror from any app with \(ShortcutAction.mirror.standard?.label ?? "").")
                }.padding(.top, 4)
            } else if guide.phone == .waitingForAllow {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Your phone asks for permission", systemImage: "hand.raised.fill").font(.headline).foregroundStyle(Color.caution)
                    PermissionSteps()
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16).mirrorGroup()
                Text("No question on the phone? Unplug the cable and plug it in again.").font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    GuideStep(1, "Open Settings → About phone and tap Build number seven times. On a Samsung it is under Software information; on Xiaomi, POCO or Redmi, tap OS version instead.")
                    GuideStep(2, "Open Developer options and turn on USB debugging. They are at the end of Settings, or under System or Additional settings.")
                    GuideStep(3, "Use a USB data cable to connect your phone to this Mac. Unlock the phone.")
                }.padding(16).mirrorGroup()
                VStack(alignment: .leading, spacing: 8) {
                    // Auto Blocker is on by default on a Samsung with One UI 6.1.1 or later.
                    Text("On a Samsung, is USB debugging greyed out? Switch off Settings → Security and privacy → Auto Blocker first.")
                    Text("On Xiaomi, POCO or Redmi, also turn on USB debugging (Security settings) for clicks and typing. Can’t find something? Search for it in the phone’s Settings.")
                }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Waiting for your phone…").font(.headline)
                }
                Text(guide.engineLine).font(.caption).foregroundStyle(.secondary)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }
}
