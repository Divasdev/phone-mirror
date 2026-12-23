import Network
import SwiftUI

/// "Send to Phone": files or a text, from this Mac to an Android phone. Two ways:
///  - The phone that is connected to the app gets files straight through that connection: nothing to
///    scan or tap on the phone, so it can stay in a pocket. A link opens in its browser.
///  - Any other phone gets them with its own Quick Share (QuickShareSender.swift), after scanning the
///    code or by being chosen from the list.
/// This file finds the phones and shows the window. Both happen only while the window is open.

/// A device on the same Wi-Fi that is ready to receive with Quick Share.
struct NearbyDevice: Identifiable, Equatable {
    let id: String          // its Bonjour name
    let name: String
    let kind: EndpointInfo.Kind
    /// It scanned the QR code in this Mac's window.
    let scanned: Bool
    let endpoint: NWEndpoint

    /// nil for announcements that aren't Quick Share's, and for devices that hide their name.
    init?(serviceName: String, info encoded: String?, endpoint: NWEndpoint, qr: ShareQRCode) {
        guard let marks = Data(urlSafeBase64: serviceName).map([UInt8].init), marks.count >= 10,
              marks[0] == 0x23, marks[5...7] == [0xFC, 0x9F, 0x5E],
              let encoded, encoded.utf8.count < 1024, let data = Data(urlSafeBase64: encoded),
              let info = EndpointInfo(data) else { return nil }
        let scannedName = qr.recognises(info)
        let name = QuickShareInbound.cleanLabel(scannedName ?? info.name, fallback: "")
        guard !name.isEmpty || scannedName != nil else { return nil }
        id = serviceName
        self.name = name.isEmpty ? "Your phone" : name
        kind = info.kind
        scanned = scannedName != nil
        self.endpoint = endpoint
    }

    var symbol: String {
        switch kind {
        case .tablet:   return "ipad.landscape"
        case .computer: return "laptopcomputer"
        default:        return "smartphone"
        }
    }
}

/// The phone that is connected to the app (cable or Wi-Fi).
struct ConnectedPhone: Equatable {
    let name, serial: String
    var isMirrored = false
    /// Its screen is dark because of Pocket mode.
    var isDark = false

    static func == (a: Self, b: Self) -> Bool {
        a.serial == b.serial && a.name == b.name && a.isMirrored == b.isMirrored && a.isDark == b.isDark
    }
}

/// What another part of the app, Finder or another app hands to this window. It is shown there first, together
/// with the phone's name; nothing is sent before somebody clicks.
enum HandOver: Equatable {
    case files([URL])
    case text(String)
    /// Something that only exists in memory: it becomes a file. `why` is shown, so that nobody wonders.
    case document(Data, name: String, why: String)
}

/// What the window shows, and the transfer behind it.
@MainActor
final class PhoneSending: ObservableObject {
    /// How the window reaches the connected phone. The tests put in their own.
    struct Link {
        var adb: ADB?
        /// Looks again which phone is connected.
        var look: () async -> ConnectedPhone? = { nil }
        /// Lights the phone's screen if Pocket mode keeps it dark.
        var light: () async -> Bool = { true }
        var putAway: () async -> Void = {}
    }

    static let shared = PhoneSending(ownNames: { AppState.shared.quickShare.announcedNames }, link: .init(
        adb: AppState.shared.adb,
        look: {
            await AppState.shared.refresh()
            return AppState.shared.phoneToSendTo
        },
        light: {
            guard AppState.shared.phoneIsDark else { return true }
            return await AppState.shared.takePhoneInHand()
        },
        putAway: { await AppState.shared.putPhoneAway() }))

    enum Kind: String, CaseIterable { case files = "Files", text = "Text or link" }

    enum Step: Equatable {
        case choosing
        case connecting(String)
        case waiting(String, code: String)
        case sending(String, done: Int64, total: Int64)
        case copying(String, String)    // to the connected phone: its name, and what is being copied
        case done(String, SendResult)

        var isBusy: Bool {
            switch self {
            case .choosing, .done: return false
            default:               return true
            }
        }
    }

    @Published var kind = Kind.files
    @Published private(set) var files: [URL] = []
    @Published var text = ""
    @Published private(set) var devices: [NearbyDevice] = []
    @Published private(set) var step = Step.choosing {
        didSet {
            if case .done(_, let result) = step, result == .sent || result == .opened { hasSent = true }
        }
    }
    /// Something reached a phone while this window was open.
    private(set) var hasSent = false
    /// Something worth knowing about what was dropped or about the search.
    @Published private(set) var note: String?
    @Published var dropping = false
    private(set) var qr = ShareQRCode()
    /// The phone that is connected to the app, if any: it needs no scanning.
    @Published private(set) var connected: ConnectedPhone?
    /// "Scan with My Phone" was clicked: its screen is on and its camera is open.
    @Published private(set) var phoneIsScanning = false
    @Published private(set) var preparingPhone = false

    private let ownNames: () -> Set<String>
    private let link: Link
    private let transfers = FileTransfers()
    /// Files the window made itself, from a text or a picture. They go when the window closes.
    private let drafts = PrivateFolder()
    private var watch: Task<Void, Never>?
    /// This window lit the phone's screen, so it also makes it dark again.
    private var litByUs = false
    private let queue = DispatchQueue(label: "phonemirror.quickshare.send", qos: .userInitiated)
    private var browser: NWBrowser?
    private var outbound: QuickShareOutbound?
    /// Each transfer gets a number, so a late word from an earlier one is ignored.
    private var run = 0
    private var autoSend: Task<Void, Never>?
    /// Devices that already got their automatic try: after Stop or a failure it takes a click.
    private var autoTried: Set<String> = []

    init(ownNames: @escaping () -> Set<String> = { [] }, link: Link = Link(), step: Step = .choosing,
         files: [URL] = [], devices: [NearbyDevice] = [], connected: ConnectedPhone? = nil, scanning: Bool = false) {
        self.ownNames = ownNames
        self.link = link
        self.connected = connected
        phoneIsScanning = scanning
        self.step = step
        self.files = files
        self.devices = devices
    }

    // MARK: What to send

    /// The chosen files or the typed text, or nil while there is nothing to send.
    var share: OutgoingShare? {
        switch kind {
        case .files: return files.isEmpty ? nil : .files(files)
        case .text:
            let isBlank = text.allSatisfy(\.isWhitespace)
            return isBlank || text.utf8.count > QuickShareInbound.Limits.text ? nil : .text(text)
        }
    }

    func add(_ urls: [URL]) {
        guard !step.isBusy else { return }
        if case .done = step { step = .choosing }
        kind = .files
        var skipped = 0
        for url in urls where !files.contains(url) {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            if url.isFileURL, values?.isRegularFile == true, files.count < QuickShareInbound.Limits.files {
                files.append(url)
            } else {
                skipped += 1
            }
        }
        note = skipped == 0 ? nil
            : files.count >= QuickShareInbound.Limits.files ? "One share can hold \(QuickShareInbound.Limits.files) files."
            : "Folders can’t be sent. Right-click a folder in Finder and choose Compress first."
        sendIfScanned()
    }

    func remove(_ url: URL) { files.removeAll { $0 == url } }

    func take(_ handed: HandOver) {
        guard !step.isBusy else { return NSSound.beep() }
        switch handed {
        case .files(let urls): add(urls)
        case .text(let text):
            if case .done = step { step = .choosing }
            kind = .text
            self.text = text
        case .document(let data, let name, let why):
            guard let file = drafts.place(for: name),
                  FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                note = "There isn’t enough free space on this Mac."
                return
            }
            add([file])
            note = why
        }
    }

    var totalBytes: Int64 {
        files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: Finding phones

    func windowOpened() {
        guard browser == nil else { return }
        qr = ShareQRCode()
        hasSent = false
        note = nil
        if !step.isBusy { step = .choosing }
        look()
        watchConnectedPhone()
    }

    /// Which phone is connected can change while the window is open.
    private func watchConnectedPhone() {
        watch?.cancel()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                guard let look = self?.link.look else { return }
                let phone = await look()
                guard !Task.isCancelled, let self else { return }
                if self.connected != phone { self.connected = phone }
                try? await Task.sleep(for: .seconds(2.5))
            }
        }
    }

    func windowClosed() {
        watch?.cancel()
        watch = nil
        phoneIsScanning = false
        if litByUs {
            litByUs = false
            Task { await link.putAway() }
        }
        browser?.cancel()
        browser = nil
        autoSend?.cancel()
        autoTried = []
        stop()
        outbound = nil
        drafts.remove()
        devices = []
        files = []
        text = ""
        kind = .files
        step = .choosing
    }

    private func look() {
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: QuickShareReceiver.serviceType, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.found(results) }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            MainActor.assumeIsolated {
                guard let self, let browser, self.browser === browser else { return }
                switch state {
                case .ready:
                    self.note = nil
                case .waiting, .failed:
                    self.note = "macOS isn’t letting Phone Mirror look for phones. Check System Settings → Privacy & Security → Local Network."
                default:
                    break
                }
            }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    private func found(_ results: Set<NWBrowser.Result>) {
        let own = ownNames()
        show(results.compactMap { result in
            guard case .service(let name, _, _, _) = result.endpoint, !own.contains(name),
                  case .bonjour(let record) = result.metadata else { return nil }
            return NearbyDevice(serviceName: name, info: record["n"], endpoint: result.endpoint, qr: qr)
        })
    }

    func show(_ found: [NearbyDevice]) {
        devices = found.sorted { ($0.scanned ? 0 : 1, $0.name, $0.id) < ($1.scanned ? 0 : 1, $1.name, $1.id) }
        sendIfScanned()
    }

    /// A phone that scanned the code gets the files without another click. The short wait and the
    /// "exactly one" matter: what the phone adds to its announcement can be read, and copied, by any
    /// device on the Wi-Fi. If two claim to have scanned the code, the person has to choose.
    private func sendIfScanned() {
        autoSend?.cancel()
        guard step == .choosing, share != nil,
              devices.contains(where: { $0.scanned && !autoTried.contains($0.id) }) else { return }
        autoSend = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self, self.step == .choosing else { return }
            let scanned = self.devices.filter(\.scanned)
            self.autoTried.formUnion(scanned.map(\.id))
            if scanned.count == 1 {
                self.send(to: scanned[0])
            } else if scanned.count > 1 {
                self.note = "More than one device says it scanned the code. Choose yours, and compare the 4-digit code."
            }
        }
    }

    // MARK: Sending

    func send(to device: NearbyDevice) {
        send(to: device.endpoint, name: device.name, qr: device.scanned ? qr : nil)
    }

    func send(to endpoint: NWEndpoint, name: String, qr: ShareQRCode?) {
        guard !step.isBusy, let share else { return }
        autoSend?.cancel()
        run += 1
        let run = run
        func onMain(_ body: @escaping @MainActor (PhoneSending) -> Void) {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.run == run, self.step.isBusy else { return }
                    body(self)
                }
            }
        }
        let prefixes = LocalPeer.ownIPv6Prefixes()
        do {
            let outbound = try QuickShareOutbound(
                share, to: endpoint, queue: queue, macName: QuickShareReceiver.macName(), qr: qr,
                isAllowedPeer: { LocalPeer.isLocal($0, ownIPv6Prefixes: prefixes) },
                events: .init(
                    waiting: { code in onMain { $0.step = .waiting(name, code: code) } },
                    progress: { done, total in onMain { $0.step = .sending(name, done: done, total: total) } },
                    finished: { result in
                        onMain {
                            $0.outbound = nil
                            $0.step = result == .stopped ? .choosing : .done(name, result)
                        }
                    }))
            self.outbound = outbound
            note = nil
            step = .connecting(name)
            queue.async { outbound.start() }
        } catch let unreadable as QuickShareOutbound.Unreadable {
            note = "“\(unreadable.name)” couldn’t be opened. Is it still there?"
        } catch {
            note = "The files couldn’t be opened."
        }
    }

    // MARK: The connected phone

    /// What a click on its button does with the chosen things, or nil when it can't take them.
    enum Direct: Equatable { case copy, openLink }
    var direct: Direct? {
        switch share {
        case .files?:          return .copy
        case .text(let text)?: return Validation.isSafeLink(text.trimmingCharacters(in: .whitespacesAndNewlines)) ? .openLink : nil
        case nil:              return nil
        }
    }

    /// Files go into the phone's Downloads folder, a link opens in its browser. Nothing is replaced.
    func sendToConnectedPhone() {
        guard !step.isBusy, let phone = connected, let adb = link.adb, let share, let direct else { return }
        autoSend?.cancel()
        note = nil
        run += 1
        let run = run
        func finish(_ result: SendResult) {
            guard self.run == run, step.isBusy else { return }
            step = result == .stopped ? .choosing : .done(phone.name, result)
        }
        switch (direct, share) {
        case (.copy, .files(let files)):
            step = .copying(phone.name, files.count == 1 ? files[0].lastPathComponent : "\(files.count) files")
            transfers.onActivity = { [weak self] line in
                MainActor.assumeIsolated {
                    guard let self, self.run == run, case .copying = self.step else { return }
                    self.step = .copying(phone.name, line)
                }
            }
            transfers.onFinished = { summary in
                MainActor.assumeIsolated { finish(Self.result(of: summary)) }
            }
            transfers.send(files, into: .downloads, using: adb, serial: phone.serial)
        case (.openLink, .text(let text)):
            step = .connecting(phone.name)
            Task {
                let opened = await adb.openLink(text.trimmingCharacters(in: .whitespacesAndNewlines), serial: phone.serial)
                finish(opened ? .opened : .failed("the phone didn’t open the link"))
            }
        default: break
        }
    }

    nonisolated static func result(of summary: FileTransfers.Summary) -> SendResult {
        if summary.cancelled { return .stopped }
        guard let first = summary.failures.first else { return .sent }
        let more = summary.failures.count > 1 ? " (and \(summary.failures.count - 1) more)" : ""
        return .failed((summary.copied > 0 ? "\(summary.copied) copied, but " : "") + first + more)
    }

    /// "Scan with My Phone": lights the screen that Pocket mode keeps dark and opens the phone's camera.
    func scanWithConnectedPhone() {
        guard !preparingPhone, let phone = connected, let adb = link.adb else { return }
        preparingPhone = true
        note = nil
        Task {
            defer { preparingPhone = false }
            let wasDark = phone.isDark
            guard await link.light() else {
                note = "The phone’s screen couldn’t be switched on. Press its power button, or switch Pocket mode off."
                return
            }
            guard watch != nil else { return await link.putAway() } // the window was closed meanwhile
            if wasDark { litByUs = true }
            phoneIsScanning = true
            if await !adb.openCameraApp(serial: phone.serial) { note = "Open the camera on your phone and point it at the code." }
        }
    }

    /// The Stop button.
    func stop() {
        transfers.cancel()
        guard let outbound else { return }
        queue.async { outbound.stop() }
    }

    /// Used when the app quits: tells the phone before the connection goes away.
    func stopAndWait() {
        transfers.cancel()
        guard let outbound else { return }
        queue.sync { outbound.stop() }
    }

    /// Back to choosing, after a transfer ended.
    func again(keepingFiles: Bool) {
        guard !step.isBusy else { return }
        if !keepingFiles {
            files = []
            text = ""
        }
        note = nil
        step = .choosing
    }

    // MARK: The words

    var what: String {
        switch share {
        case .files(let files)?: return files.count == 1 ? "“\(files[0].lastPathComponent)”" : "\(files.count) files"
        case .text(let text)?:   return OutgoingShare.isLink(text) ? "the link" : "the text"
        case nil:                return "it"
        }
    }

    static func words(for result: SendResult, name: String, isText: Bool = false) -> (title: String, detail: String) {
        switch result {
        case .opened:           return ("Opened on “\(name)”", "The link is open in the phone’s browser.")
        case .sent:             return ("Sent to “\(name)”", isText ? "The phone is showing it now." : "Look in the phone’s Downloads folder.")
        case .declined:         return ("“\(name)” declined", "Nothing was sent.")
        case .noSpace:          return ("“\(name)” is full", "There isn’t enough free space on the phone. Nothing was sent.")
        case .notSupported:     return ("“\(name)” can’t receive this", "The phone doesn’t take this kind of file with Quick Share.")
        case .unanswered:       return ("No answer from “\(name)”", "Nobody tapped Accept on the phone in time. Nothing was sent.")
        case .cancelledByPhone: return ("Cancelled on “\(name)”", "The phone stopped the transfer.")
        case .stopped:          return ("Stopped", "")
        case .failed(let why):  return ("The transfer didn’t finish", "What happened: \(why).")
        }
    }
}

// MARK: - The window

@MainActor
final class SendWindowController: NSObject, NSWindowDelegate {
    static let shared = SendWindowController()
    private var window: NSWindow?

    func show(_ handed: HandOver? = nil) {
        if window == nil {
            let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 520),
                                     styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Send to Phone"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: SendView().environmentObject(PhoneSending.shared))
            window.center()
            window.delegate = self
            // In front of the mirror too, also when that one is set to stay on top.
            window.level = .floating
            self.window = window
        }
        PhoneSending.shared.windowOpened()
        if let handed { PhoneSending.shared.take(handed) }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// Closing the window ends a running transfer, so ask first.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard PhoneSending.shared.step.isBusy else { return true }
        let alert = NSAlert()
        alert.messageText = "Stop sending?"
        alert.informativeText = "Closing this window stops the transfer to your phone."
        alert.addButton(withTitle: "Keep Sending")
        alert.addButton(withTitle: "Stop")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        PhoneSending.shared.windowClosed()
        if PhoneSending.shared.hasSent { AppState.shared.somethingWorked() }
    }
}

struct SendView: View {
    @EnvironmentObject private var sending: PhoneSending

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch sending.step {
            case .choosing:                             choosing
            case .connecting(let name):                 progress("Connecting to “\(name)”…", detail: sending.what)
            case .waiting(let name, let code):          waiting(name, code)
            case .sending(let name, let done, let total):
                progress("Sending \(sending.what) to “\(name)”…",
                         detail: "\(ShareCard.size(done)) of \(ShareCard.size(total))",
                         fraction: total > 0 ? Double(done) / Double(total) : 1)
            case .copying(let name, let line):          progress("Sending to “\(name)”…", detail: line)
            case .done(let name, let result):           done(name, result)
            }
        }
        .padding(24)
        .frame(width: 566)
        .fixedSize(horizontal: false, vertical: true)
        .mirrorBackground()
        .dropDestination(for: URL.self) { urls, _ in
            sending.add(urls)
            return !sending.step.isBusy
        } isTargeted: { sending.dropping = $0 }
    }

    // MARK: Choosing

    @ViewBuilder private var choosing: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Send to your phone").font(.title.bold())
            Text(sending.connected == nil
                 ? "With the phone’s own Quick Share: same Wi-Fi, no cable, nothing to install."
                 : "Your phone is connected: one click, nothing to scan. It can stay in your pocket.").foregroundStyle(.secondary)
        }
        Picker("What to send", selection: $sending.kind) {
            ForEach(PhoneSending.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented)
        HStack(alignment: .top, spacing: 16) {
            Group {
                if sending.kind == .files { filePicker } else { textEntry }
            }.frame(maxWidth: .infinity).frame(height: 238)
            qrCode
        }
        if let phone = sending.connected { connectedPhone(phone) }
        if sending.connected == nil || !sending.devices.isEmpty { nearby }
        if let note = sending.note {
            Label(note, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var filePicker: some View {
        VStack(spacing: 0) {
            if sending.files.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.up.doc").font(.system(size: 30, weight: .medium)).foregroundStyle(.blue)
                    Text("Drop files here").font(.headline)
                    Button("Choose Files…", action: choose)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(sending.files, id: \.self) { url in fileRow(url) }
                    }
                }
                Divider()
                HStack {
                    Text("\(sending.files.count) \(sending.files.count == 1 ? "file" : "files") · \(ShareCard.size(sending.totalBytes))")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Button("Add…", action: choose)
                }.padding(.horizontal, 12).padding(.vertical, 9)
            }
        }
        .mirrorGroup()
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
            .strokeBorder(.blue, lineWidth: 2).opacity(sending.dropping ? 1 : 0).allowsHitTesting(false))
    }

    private func fileRow(_ url: URL) -> some View {
        HStack(spacing: 9) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 22, height: 22)
                .accessibilityHidden(true)
            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.lastPathComponent)
            Spacer(minLength: 4)
            Button { sending.remove(url) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.plain).accessibilityLabel("Remove \(url.lastPathComponent)")
        }.padding(.horizontal, 12).padding(.vertical, 6)
    }

    private var textEntry: some View {
        TextEditor(text: $sending.text)
            .font(.body).scrollContentBackground(.hidden).padding(10)
            .overlay(alignment: .topLeading) {
                if sending.text.isEmpty {
                    Text("Type or paste a text or a link").foregroundStyle(.tertiary)
                        .padding(.leading, 15).padding(.top, 10).allowsHitTesting(false)
                }
            }
            .accessibilityLabel("Text or link to send")
            .mirrorGroup()
    }

    private var qrCode: some View {
        VStack(spacing: 9) {
            if let image = PairingQRCode.picture(of: sending.qr.text, size: 158) {
                Image(nsImage: image).interpolation(.none).resizable().frame(width: 158, height: 158)
                    .padding(11).background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .opacity(sending.share == nil ? 0.35 : 1)
                    .accessibilityLabel("Quick Share QR code")
            }
            Text(scanHint)
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if sending.connected != nil, !sending.phoneIsScanning, sending.share != nil {
                Button { sending.scanWithConnectedPhone() } label: {
                    if sending.preparingPhone { ProgressView().controlSize(.small) } else { Text("Scan with My Phone") }
                }
                .disabled(sending.preparingPhone)
                .help("Lights your phone’s screen, also in Pocket mode, and opens its camera")
            }
        }.frame(width: 184)
    }

    private var scanHint: String {
        if sending.share == nil { return "Add something to send first." }
        if sending.phoneIsScanning { return "Your phone’s camera is open. Point it at the code." }
        return sending.connected == nil ? "Scan with your phone’s camera and it starts." : "Or scan it with a phone’s camera."
    }

    private func connectedPhone(_ phone: ConnectedPhone) -> some View {
        HStack(spacing: 11) {
            Image(systemName: "smartphone").font(.system(size: 20)).foregroundStyle(.blue).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(phone.name).font(.headline).lineLimit(1)
                Text(directHint(phone)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(sending.direct == .openLink ? "Open Link" : "Send") { sending.sendToConnectedPhone() }
                .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
                .disabled(sending.direct == nil)
                .accessibilityLabel(sending.direct == .openLink ? "Open the link on \(phone.name)" : "Send to \(phone.name)")
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14).mirrorGroup()
    }

    private func directHint(_ phone: ConnectedPhone) -> String {
        if sending.kind == .files { return "Connected · files go to its Downloads folder" }
        if sending.direct == .openLink { return "Connected · opens in the phone’s browser" }
        if sending.share == nil { return "Connected · a link opens on it right away" }
        return phone.isMirrored ? "For a text: copy it here and press ⌘V in the mirror, or scan the code."
                                : "For a text, scan the code."
    }

    private var nearby: some View {
        VStack(alignment: .leading, spacing: 9) {
            if sending.devices.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Looking for phones. If yours has no QR scanner for Quick Share, open Quick Share in the phone’s settings and let everyone nearby share with you: it then shows up here.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Nearby").font(.headline)
                ForEach(sending.devices.prefix(5)) { device in
                    HStack(spacing: 10) {
                        Image(systemName: device.symbol).font(.system(size: 16)).foregroundStyle(.blue).frame(width: 22)
                            .accessibilityHidden(true)
                        Text(device.name).fontWeight(.medium).lineLimit(1)
                        if device.scanned {
                            Label("Scanned the code", systemImage: "qrcode").font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Send") { sending.send(to: device) }.disabled(sending.share == nil)
                            .accessibilityLabel("Send to \(device.name)")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14).mirrorGroup()
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Add"
        panel.message = "Choose the files to send to your phone."
        guard panel.runModal() == .OK else { return }
        sending.add(panel.urls)
    }

    // MARK: Sending and the result

    private func waiting(_ name: String, _ code: String) -> some View {
        VStack(spacing: 16) {
            progress("Tap Accept on “\(name)”", detail: "Your phone is asking about \(sending.what).", stop: false)
            HStack(spacing: 14) {
                Text(code).font(.system(size: 21, weight: .semibold, design: .monospaced)).tracking(2).fixedSize()
                    .accessibilityLabel("Code \(code)")
                Text("If your phone shows a code, check that it is this one.").font(.callout).foregroundStyle(.secondary)
            }.padding(13).mirrorGroup(radius: 12)
            Button("Stop") { sending.stop() }
        }.frame(maxWidth: .infinity)
    }

    private func progress(_ title: String, detail: String, fraction: Double? = nil, stop: Bool = true) -> some View {
        VStack(spacing: 14) {
            PhonePortrait(height: 86)
            Text(title).font(.title2.bold()).multilineTextAlignment(.center).lineLimit(3).truncationMode(.middle)
            Group {
                if let fraction { ProgressView(value: min(1, fraction)) } else { ProgressView().progressViewStyle(.linear) }
            }.frame(maxWidth: 360)
            Text(detail).font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(2)
            if stop { Button("Stop") { sending.stop() } }
        }.frame(maxWidth: .infinity).padding(.top, 14)
    }

    private func done(_ name: String, _ result: SendResult) -> some View {
        let words = PhoneSending.words(for: result, name: name, isText: sending.kind == .text)
        let good = result == .sent || result == .opened
        return VStack(spacing: 14) {
            PhonePortrait(height: 86).overlay(alignment: .bottomTrailing) {
                Image(systemName: good ? "checkmark.circle.fill" : "exclamationmark.circle.fill").font(.title)
                    .foregroundStyle(.white, good ? .green : .orange).offset(x: 10, y: 4)
            }
            Text(words.title).font(.title2.bold()).multilineTextAlignment(.center)
            Text(words.detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 400).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(good ? "Send Something Else" : "Try Again") { sending.again(keepingFiles: !good) }
                Button("Close") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut(.cancelAction)
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 14)
    }
}
