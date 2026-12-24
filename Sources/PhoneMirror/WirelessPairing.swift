import SwiftUI
import CoreImage

/// "Pair Without Cable": Android 11's own wireless debugging, set up with a QR code the phone
/// scans from the Mac's screen (or with the 6-digit code it shows). No USB cable, ever.
///
/// How it works (the same way Android Studio does it):
///  1. The app makes up a name and a password and shows them as a QR code.
///  2. The phone scans it and announces a pairing service under that name on the Wi-Fi.
///  3. adb sees the announcement (`adb mdns services`) and the app runs `adb pair` with the password.
///  4. adb then connects to the phone by itself; the phone shows up like any Wi-Fi phone.
/// The pairing is remembered on both sides, so this is needed only once per phone.

/// What goes into the QR code: a name and a password, new every time the window opens.
struct PairingQRCode: Equatable {
    /// Every name this app makes starts with this.
    static let prefix = "phone-mirror-"

    let name: String
    let password: String

    /// The format Android's Wireless debugging screen reads (like a Wi-Fi QR code, type "ADB").
    var text: String { "WIFI:T:ADB;S:\(name);P:\(password);;" }

    /// Letters and digits only, from the system's secure random number generator.
    static func random() -> PairingQRCode {
        PairingQRCode(name: prefix + randomString(8, from: "abcdefghijkmnpqrstuvwxyz23456789"),
                      password: randomString(12, from: "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789"))
    }

    private static func randomString(_ length: Int, from characters: String) -> String {
        let pool = Array(characters)
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in pool.randomElement(using: &generator)! })
    }

    func image(size: CGFloat) -> NSImage? { Self.picture(of: text, size: size) }

    /// Any text as a sharp black-on-white QR code, `size` points wide.
    static func picture(of text: String, size: CGFloat) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let code = filter.outputImage, code.extent.width > 0 else { return nil }
        // Whole-number scaling keeps every square sharp (2× for Retina screens).
        let scale = max(1, (size * 2 / code.extent.width).rounded(.down))
        let scaled = code.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let picture = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: picture, size: NSSize(width: size, height: size))
    }
}

/// The pairing, step by step. Runs only while its window is open.
@MainActor
final class WirelessPairing: ObservableObject {
    static let shared = WirelessPairing(adb: { AppState.shared.adb },
                                        onConnected: { Task { await AppState.shared.refresh() } },
                                        mayRestartServer: { !AppState.shared.isMirroring })

    enum Step: Equatable {
        case looking              // waiting for the phone to scan the code (or show its code screen)
        case pairing(String)      // talking to the phone at this address
        case connecting           // paired; waiting for adb to connect
        case connected(String)    // done, with the phone's name
        case pairedNotConnected   // paired, but the phone wasn't found to connect to
        case failed(String)       // what went wrong, in plain words
        case gaveUp               // nothing came from the phone for ten minutes

        /// The steps after which nothing more happens by itself.
        var isOver: Bool {
            switch self {
            case .connected, .pairedNotConnected, .failed, .gaveUp: return true
            case .looking, .pairing, .connecting: return false
            }
        }

        var words: String {
            switch self {
            case .looking:            return "Waiting for your phone…"
            case .pairing(let ip):    return "Pairing with your phone (\(ip))…"
            case .connecting:         return "Paired. Connecting…"
            case .connected(let name): return "Connected to \(name)."
            case .pairedNotConnected: return "Paired, but the Mac couldn’t find your phone. Enter the IP address and port shown on the Wireless debugging screen."
            case .failed(let message): return message
            case .gaveUp:             return "Nothing came from the phone. Check that it is on the same Wi-Fi as this Mac (not a guest network), then try again."
            }
        }
    }

    @Published private(set) var step = Step.looking
    @Published private(set) var qr = PairingQRCode.random()
    /// A phone showing "Pair device with pairing code", if adb found one.
    @Published private(set) var codeScreen: MDNSService?
    /// What went wrong with a typed code or address (the code screen stays usable).
    @Published private(set) var codeProblem: String?
    @Published var typedCode = ""
    /// "192.168.1.23:41443": typed when the Mac doesn't find the phone by itself.
    @Published var typedAddress = ""
    /// adb's own words, for "Show Details".
    @Published private(set) var details = ""
    /// "Use a pairing code" is open: the person is pairing with the six digits, not the QR code.
    @Published var codeMode = false

    private let adbProvider: () -> ADB?
    private let onConnected: () -> Void
    /// Restarting adb would end a running mirror, so it is only done when this says yes.
    private let mayRestartServer: () -> Bool
    private var loop: Task<Void, Never>?
    private var busy = false
    private var restartedServer = false
    /// How many looks in a row found nothing at all on the network.
    private var emptyLooks = 0
    /// Pairing screens announced under the phone's own name that were already tried with the QR
    /// code's password (see `lookOnce`).
    private var triedWithQRPassword: Set<String> = []
    /// How long to wait between two looks, and for the phone to connect after pairing.
    var lookInterval: Duration = .milliseconds(1500)
    var connectRounds = 15

    /// - step: where to start (pictures of the window start further along).
    init(adb: @escaping () -> ADB?, onConnected: @escaping () -> Void = {},
         mayRestartServer: @escaping () -> Bool = { true }, step: Step = .looking) {
        adbProvider = adb
        self.onConnected = onConnected
        self.mayRestartServer = mayRestartServer
        self.step = step
    }

    func windowOpened() { startOver() }

    func windowClosed() {
        loop?.cancel()
        loop = nil
    }

    /// A new QR code, and looking for the phone again ("Try Again").
    func startOver() {
        loop?.cancel()
        qr = .random()
        step = .looking
        codeScreen = nil
        codeProblem = nil
        typedCode = ""
        details = ""
        restartedServer = false
        emptyLooks = 0
        triedWithQRPassword = []
        loop = Task { [weak self] in
            let deadline = Date().addingTimeInterval(600)
            while !Task.isCancelled, Date() < deadline {
                guard let self else { return }
                if await self.lookOnce() { return }
                try? await Task.sleep(for: self.lookInterval)
            }
            if !Task.isCancelled, let self, !self.step.isOver { self.step = .gaveUp }
        }
    }

    /// One look at what adb has found on the network. Returns true once the pairing is over.
    @discardableResult
    func lookOnce() async -> Bool {
        if step.isOver { return true }
        guard step == .looking, !busy, let adb = adbProvider() else { return false }

        // Already paired (now, or some time before) and connected without a cable: done.
        if let phone = await adb.devices().first(where: {
            $0.isReady && $0.connection == .wifi && $0.serial.contains("._adb-tls-connect._tcp")
        }) {
            step = .connected(phone.model.map { $0.replacingOccurrences(of: "_", with: " ") } ?? "your phone")
            onConnected()
            return true
        }

        let services = await adb.mdnsServices()
        guard step == .looking, !busy else { return step.isOver }
        await restartServerIfBlind(adb, foundNothing: services.isEmpty)

        if let scanned = services.first(where: { $0.kind == .pairing && $0.name == qr.name }) {
            await pair(adb, ip: scanned.ip, port: scanned.port, secret: qr.password, byCode: false)
            return step.isOver
        }
        let phoneNamed = services.first { $0.kind == .pairing && !$0.name.hasPrefix(PairingQRCode.prefix) }
        codeScreen = phoneNamed
        // Standard Android announces the QR pairing screen under the name in the QR code, but some
        // phones use their own name instead (seen on HyperOS, 2026-11-26: the phone spun on "Pairing
        // device" and announced "adb-<serial>-…"). So while the code section is closed, such a
        // screen is tried once with the QR code's password. If it really is the 6-digit screen, that
        // try simply fails and the window keeps waiting.
        if let phoneNamed, !codeMode, !triedWithQRPassword.contains(phoneNamed.name) {
            triedWithQRPassword.insert(phoneNamed.name)
            await pair(adb, ip: phoneNamed.ip, port: phoneNamed.port, secret: qr.password, byCode: false, quietly: true)
            return step.isOver
        }
        return false
    }

    /// adb lists nothing at all for a while, not even a phone with wireless debugging on: its server
    /// may be one macOS doesn't let onto the network (a leftover of an earlier run or version, or
    /// another program's). Start a fresh one, once per window, and never while a mirror runs (it would
    /// end it).
    private func restartServerIfBlind(_ adb: ADB, foundNothing: Bool) async {
        emptyLooks = foundNothing ? emptyLooks + 1 : 0
        guard emptyLooks >= 6, !restartedServer, mayRestartServer() else { return }
        restartedServer = true
        _ = await adb.run(["kill-server"])
        await adb.startServer()
    }

    /// The 6-digit code, ready to send: digits only (spaces typed in between are ignored).
    var cleanCode: String { typedCode.filter { $0.isASCII && $0.isNumber } }

    /// "Pair", next to the 6-digit code.
    func pairWithCode() {
        Task { await pairWithCodeNow() }
    }

    func pairWithCodeNow() async {
        let code = cleanCode
        guard Validation.isPairingCode(code), !busy, step == .looking, let adb = adbProvider() else { return }
        let typed = Validation.privateHostPort(typedAddress.trimmingCharacters(in: .whitespaces))
        guard let address = codeScreen.map({ (ip: $0.ip, port: $0.port) }) ?? typed else {
            codeProblem = "The Mac hasn’t found the phone yet. Type the “IP address & Port” the phone shows under the code, like 192.168.1.23:41443."
            return
        }
        await pair(adb, ip: address.ip, port: address.port, secret: code, byCode: true)
    }

    /// "Connect", after pairing worked but the phone wasn't found: the address under
    /// "IP address & Port" on the phone's Wireless debugging screen.
    func connectTyped() {
        guard !busy, let adb = adbProvider() else { return }
        guard let address = Validation.privateHostPort(typedAddress.trimmingCharacters(in: .whitespaces)) else {
            codeProblem = "Type the address like this: 192.168.1.23:37199"
            return
        }
        Task {
            busy = true
            defer { busy = false }
            let attempt = await adb.connect(ip: address.ip, port: address.port)
            details = attempt.output
            guard attempt.ok else {
                codeProblem = "That address didn’t answer. Check it on the phone and try again."
                return
            }
            codeProblem = nil
            step = .connecting
            await waitForConnection(adb, ip: address.ip, name: nil)
        }
    }

    // MARK: The steps

    /// - quietly: a guess (the QR password on a screen announced under the phone's own name): if it
    ///   fails, keep waiting without a word.
    private func pair(_ adb: ADB, ip: String, port: Int, secret: String, byCode: Bool, quietly: Bool = false) async {
        busy = true
        defer { busy = false }
        step = .pairing(ip)
        codeProblem = nil
        var attempt = await adb.pair(ip: ip, port: port, secret: secret)

        // An adb started by another program (Android Studio, a Terminal window) can't reach the
        // phone: macOS lets only Phone Mirror's own adb onto the local network. Start ours, once.
        if !attempt.ok, FriendlyError.looksBlockedByMacOS(attempt.output), !restartedServer, mayRestartServer() {
            restartedServer = true
            _ = await adb.run(["kill-server"])
            await adb.startServer()
            try? await Task.sleep(for: .seconds(2))
            attempt = await adb.pair(ip: ip, port: port, secret: secret)
        }
        details = attempt.output

        guard attempt.ok else {
            if quietly, !FriendlyError.looksBlockedByMacOS(attempt.output) {
                step = .looking
                return
            }
            if FriendlyError.looksBlockedByMacOS(attempt.output) {
                step = .failed("macOS is blocking the connection. Open System Settings → Privacy & Security → Local Network, switch Phone Mirror on, then click Try Again.")
            } else if byCode {
                step = .looking // the phone's code screen is still open: let them type it again
                codeProblem = "That didn’t work. Check the six digits on the phone (a new code appears each time) and try again."
            } else {
                step = .failed("The phone didn’t accept the pairing. On the phone, go back and tap “Pair device with QR code” again, then click Try Again here.")
            }
            return
        }
        step = .connecting
        await waitForConnection(adb, ip: ip, name: ADB.pairedName(attempt.output))
    }

    /// After pairing, adb connects to the phone by itself as soon as it sees the phone's
    /// "ready to connect" announcement. Wait for that, helping it along with `adb connect`.
    private func waitForConnection(_ adb: ADB, ip: String, name: String?) async {
        for round in 0..<connectRounds {
            let phone = await adb.devices().first { device in
                guard device.isReady, device.connection == .wifi else { return false }
                if let name, device.serial.hasPrefix(name) { return true }
                return ADB.ipAddress(ofSerial: device.serial) == ip
            }
            if let phone {
                step = .connected(phone.model.map { $0.replacingOccurrences(of: "_", with: " ") } ?? "your phone")
                onConnected()
                return
            }
            // Only at the address that just proved it knew the pairing secret: an announcement
            // alone proves nothing, any device on the Wi-Fi can make one.
            if round % 3 == 1 {
                for service in await adb.mdnsServices() where service.kind == .connect && service.ip == ip {
                    _ = await adb.connect(ip: service.ip, port: service.port)
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
        step = .pairedNotConnected
    }
}

// MARK: - The window

@MainActor
final class PairingWindowController: NSObject, NSWindowDelegate {
    static let shared = PairingWindowController()
    private var window: NSWindow?

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        if window == nil {
            let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 600),
                                     styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Pair Without Cable"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(
                rootView: PairingView().environmentObject(WirelessPairing.shared))
            window.center()
            window.delegate = self
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        WirelessPairing.shared.windowOpened()
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        WirelessPairing.shared.windowClosed()
    }
}

struct PairingView: View {
    @EnvironmentObject private var pairing: WirelessPairing

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if case .connected(let name) = pairing.step {
                success(name)
            } else {
                Text("Pair over Wi-Fi").font(.title.bold())
                if !pairing.step.isOver {
                    Text("Connect this Mac and your Android 11 or later phone to the same Wi-Fi.")
                        .foregroundStyle(.secondary)
                    Picker("Pairing method", selection: $pairing.codeMode) {
                        Text("QR code").tag(false)
                        Text("Pairing code").tag(true)
                    }.labelsHidden().pickerStyle(.segmented)
                        .disabled(pairing.step != .looking)
                    if pairing.codeMode {
                        codeEntry.frame(maxWidth: .infinity, alignment: .leading).padding(16).mirrorGroup()
                    } else {
                        HStack(spacing: 20) {
                            qrCode
                            VStack(alignment: .leading, spacing: 14) {
                                GuideStep(1, "Open Settings → Developer options on your phone.")
                                GuideStep(2, "Turn on Wireless debugging and tap Allow.")
                                GuideStep(3, "Tap Pair device with QR code and scan this code.")
                            }
                        }
                    }
                    Text("No Developer options? Tap Build number seven times in About phone (Samsung: under Software information; Xiaomi, POCO and Redmi: tap OS version). Then search for them in the phone’s Settings.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                status.frame(maxWidth: .infinity, alignment: .leading).padding(14).mirrorGroup()
            }
            Divider()
            Label("Wireless debugging stays on until you switch it off on your phone or click the phone name in Phone Mirror and choose Disconnect Wireless.",
                  systemImage: "lock.shield")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 566)
        .fixedSize(horizontal: false, vertical: true)
        .mirrorBackground()
        // The person is looking at the phone, or doesn't look at all.
        .onChange(of: pairing.step) { _, step in Announcement.say(step.words) }
        .onChange(of: pairing.codeProblem) { _, problem in if let problem { Announcement.say(problem) } }
    }

    private func success(_ name: String) -> some View {
        VStack(spacing: 14) {
            PhonePortrait(height: 86)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "checkmark.circle.fill").font(.title)
                        .foregroundStyle(.white, .green).offset(x: 10, y: 4)
                }
            Text("\(name) connected").font(.title.bold()).multilineTextAlignment(.center)
            Text("This Mac remembers your phone. Next time, turn on Wireless debugging and choose Reconnect and Mirror in the panel.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 370)
            Button("Mirror Phone") {
                PairingWindowController.shared.close()
                AppState.shared.mirror()
            }
            .buttonStyle(MirrorButtonStyle()).keyboardShortcut(.defaultAction).frame(width: 220)
        }.frame(maxWidth: .infinity).padding(.vertical, 14)
    }

    private var qrCode: some View {
        Group {
            if let image = pairing.qr.image(size: 180) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 180, height: 180)
                    .accessibilityLabel("QR code for pairing")
            } else {
                Text("The QR code couldn’t be drawn. Select Pairing code above.")
                    .frame(width: 180, height: 180)
            }
        }
        .padding(14)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
        .opacity(pairing.step == .looking ? 1 : 0.35)
    }

    @ViewBuilder private var status: some View {
        switch pairing.step {
        case .looking:
            line(pairing.step.words, busy: true)
        case .pairing:
            line(pairing.step.words, busy: true)
        case .connecting:
            line(pairing.step.words, busy: true)
        case .connected:
            EmptyView()
        case .pairedNotConnected:
            VStack(alignment: .leading, spacing: 8) {
                line(pairing.step.words, icon: "exclamationmark.triangle.fill")
                HStack {
                    TextField("192.168.1.23:37199", text: $pairing.typedAddress)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                    Button("Connect") { pairing.connectTyped() }
                }
                problemLine
            }
        case .failed:
            VStack(alignment: .leading, spacing: 8) {
                line(pairing.step.words, icon: "exclamationmark.triangle.fill")
                buttonsAfterProblem
            }
        case .gaveUp:
            VStack(alignment: .leading, spacing: 8) {
                line(pairing.step.words, icon: "exclamationmark.triangle.fill")
                buttonsAfterProblem
            }
        }
    }

    private var buttonsAfterProblem: some View {
        HStack {
            Button("Try Again") { pairing.startOver() }
            if !pairing.details.isEmpty {
                Button("Show Details") { FriendlyError.showDetails(pairing.details) }
            }
        }
    }

    private var codeEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Open Developer options → Wireless debugging. Turn it on, tap Allow and choose Pair device with pairing code.")
            if let screen = pairing.codeScreen {
                Text("Found your phone at \(screen.ip). Enter the six digits below.").fontWeight(.medium)
            } else {
                Text("If your phone isn’t detected, enter the IP address and port shown with the code.")
                    .foregroundStyle(.secondary)
                TextField("192.168.1.23:41443", text: $pairing.typedAddress)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
            }
            HStack {
                TextField("6-digit code", text: $pairing.typedCode)
                    .accessibilityLabel("Six-digit pairing code")
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 120)
                    .onSubmit { pairing.pairWithCode() }
                Button("Pair") { pairing.pairWithCode() }
                    .disabled(!Validation.isPairingCode(pairing.cleanCode) || pairing.step != .looking)
            }
            problemLine
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var problemLine: some View {
        if let problem = pairing.codeProblem {
            Text(problem).foregroundStyle(Color.caution).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func line(_ text: String, busy: Bool = false, icon: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if busy {
                ProgressView().controlSize(.small)
            } else if let icon {
                Image(systemName: icon).foregroundStyle(Color.caution)
            }
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
