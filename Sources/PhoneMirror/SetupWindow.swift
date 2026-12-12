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
                Button {
                    guide.windowOpened()
                } label: { Label("All options", systemImage: "chevron.left") }
                .buttonStyle(.link)
            }
            switch guide.route {
            case .choose: choices
            case .usb: usb
            case .share: sharing
            }
            Spacer(minLength: 0)
            Divider()
            Text("Find Phone Mirror in the menu bar. In Settings, you can turn off anonymous usage counting and the daily update check.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 510, height: 440, alignment: .topLeading)
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set up Phone Mirror").font(.title.bold())
            Text("How would you like to connect?").foregroundStyle(.secondary).padding(.bottom, 6)
            choice("Connect with Wi-Fi", "Scan a QR code on Android 11 or newer.", "qrcode.viewfinder") {
                SetupWindowController.shared.close()
                AppState.shared.showPairing()
            }.disabled(!guide.engineFound)
            choice("Connect with USB", "Mirror and control your phone with a cable.", "cable.connector") {
                guide.startUSB()
            }.disabled(!guide.engineFound)
            choice("Receive files only", "Use Quick Share without USB debugging.", "arrow.down.circle") {
                guide.route = .share
            }
            if !guide.engineFound {
                Button("Mirroring tools missing. Download Phone Mirror again…") { AppState.shared.openDownloadPage() }
                    .buttonStyle(.link)
            }
        }
    }

    private func choice(_ title: String, _ detail: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 23)).foregroundStyle(Color.accentColor).frame(width: 32)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.padding(10).contentShape(Rectangle())
        }.buttonStyle(.bordered)
    }

    private var sharing: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Receive with Quick Share").font(.title.bold())
            Text("Join the same Wi-Fi on your phone and Mac. Choose how long nearby phones can see this Mac.")
            ShareControl().environmentObject(AppState.shared)
            Text("On your phone, select a file and tap Share → Quick Share. Pick this Mac, check the code if shown and click Accept here.")
            Text("Files go to Downloads. Text and links go to your clipboard.")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Done") { SetupWindowController.shared.close() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private var usb: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect with USB").font(.title.bold())
            if guide.phone.isReady {
                Label("Your phone is connected.", systemImage: "checkmark.circle.fill")
                    .font(.headline).foregroundStyle(.green)
                Text("You can use your Mac’s keyboard and pointer in the mirror. To go wireless later, choose Connect → Go Wireless before unplugging.")
                Button("Mirror Phone") {
                    SetupWindowController.shared.close()
                    AppState.shared.mirror()
                }.controlSize(.large).keyboardShortcut(.defaultAction)
            } else if guide.phone == .waitingForAllow {
                Label("Allow this Mac on your phone", systemImage: "lock.open").font(.headline)
                Text("Unlock your phone and tap Allow on the USB debugging prompt. Only choose “Always allow” on a Mac you trust.")
            } else {
                Text("1. Enable Developer options").font(.headline)
                Text("Open Settings → About phone and tap Build number seven times. On Xiaomi, POCO or Redmi, tap OS version instead.")
                Text("2. Turn on USB debugging and plug in").font(.headline)
                Text("Open Settings → System → Developer options. On Xiaomi, POCO or Redmi, look in Additional settings and also enable USB debugging (Security settings) for clicks and typing.")
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Waiting for your phone. Use a data cable and unlock it.")
                }.foregroundStyle(.secondary)
            }
            Text(guide.engineLine).font(.caption).foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true)
    }
}
