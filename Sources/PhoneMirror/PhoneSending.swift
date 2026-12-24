import AppKit
import Network

/// "Send to Phone": files or a text, from this Mac to an Android phone. Two ways:
///  - The phone that is connected to the app gets them straight through that connection: nothing to scan or
///    tap on the phone, so it can stay in a pocket. Files go into its Downloads folder, a link opens in its
///    browser, a text goes on its clipboard.
///  - Any other phone gets them with its own Quick Share (QuickShareSender.swift), after scanning the
///    code or by being chosen from the list.
/// This file is what the window (SendWindow.swift) shows and does. It looks for phones only while the window is open.
///
/// Things go to the phone whose name was on the button: its serial number is kept, and if that phone
/// disappears no other one takes its place by itself.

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

/// A phone that is connected to the app (cable or Wi-Fi).
struct ConnectedPhone: Equatable, Identifiable {
    let name, serial: String
    var isMirrored = false
    /// Its screen is dark because of Pocket mode.
    var isDark = false
    var isWireless = false
    var id: String { serial }
}

/// What another part of the app, Finder or another app hands to this window. It is shown there first, together
/// with the phone's name; nothing is sent before somebody clicks.
enum HandOver: Equatable {
    case files([URL])
    case text(String)
    /// Something that only exists in memory: it becomes a file. `why` is shown, so that nobody wonders.
    case document(Data, name: String, why: String)
}

@MainActor
final class PhoneSending: ObservableObject {
    /// How the window reaches the connected phones. The tests put in their own.
    struct Link {
        var adb: ADB?
        /// The phone the app is using, as far as it knows without looking.
        var known: () -> ConnectedPhone? = { nil }
        /// Looks again which phones are connected, and says which one the app is using.
        var look: () async -> ConnectedPhone? = { nil }
        /// All that are connected, as they were just found by `look`.
        var all: () -> [ConnectedPhone] = { [] }
        /// Lights the mirrored phone's screen if Pocket mode keeps it dark.
        var light: () async -> Bool = { true }
        var putAway: () async -> Void = {}
        /// Puts a text on the clipboard of the phone with this serial number.
        var putText: (String, String) async -> Bool = { _, _ in false }
    }

    static let shared = PhoneSending(ownNames: { AppState.shared.quickShare.announcedNames }, link: .init(
        adb: AppState.shared.adb,
        known: { AppState.shared.phoneToSendTo },
        look: {
            await AppState.shared.refresh()
            return AppState.shared.phoneToSendTo
        },
        all: { AppState.shared.phonesToSendTo },
        light: {
            guard AppState.shared.phoneIsDark else { return true }
            return await AppState.shared.takePhoneInHand()
        },
        putAway: { await AppState.shared.putPhoneAway() },
        putText: { await AppState.shared.share.clipboard.putOnPhone($0, serial: $1) }))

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
        var wentWell: Bool {
            guard case .done(_, let result) = self else { return false }
            return [.sent, .opened, .onClipboard].contains(result)
        }
    }

    @Published var kind = Kind.files
    @Published private(set) var files: [URL] = []
    @Published var text = ""
    @Published private(set) var devices: [NearbyDevice] = []
    @Published private(set) var step = Step.choosing {
        didSet {
            if step.wentWell { hasSent = true }
            if !step.isBusy { (copied, pace, timeLeft) = (nil, nil, nil) }
        }
    }
    /// Something reached a phone while this window was open.
    private(set) var hasSent = false
    /// Something worth knowing about what was dropped or about the search.
    @Published private(set) var note: String?
    @Published var dropping = false
    private(set) var qr = ShareQRCode()
    /// The phone the big button sends to: the one that is connected to the app. It needs no scanning.
    @Published private(set) var connected: ConnectedPhone?
    @Published private(set) var phones: [ConnectedPhone] = []
    /// The phone that was shown is gone while others are still there: one of them has to be chosen.
    @Published private(set) var lost: ConnectedPhone?
    /// "Send to Another Phone" is unfolded.
    @Published var showsOthers = false
    /// "Scan with My Phone" was clicked: its screen is on and its camera is open.
    @Published private(set) var phoneIsScanning = false
    @Published private(set) var preparingPhone = false
    /// Bytes on the connected phone so far. nil: not known.
    @Published private(set) var copied: Int64?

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
    var clock: () -> Date = Date.init

    init(ownNames: @escaping () -> Set<String> = { [] }, link: Link = Link(), step: Step = .choosing,
         files: [URL] = [], devices: [NearbyDevice] = [], connected: ConnectedPhone? = nil, scanning: Bool = false,
         phones: [ConnectedPhone] = []) {
        self.ownNames = ownNames
        self.link = link
        self.connected = connected
        self.phones = phones.isEmpty ? connected.map { [$0] } ?? [] : phones
        phoneIsScanning = scanning
        self.step = step
        self.files = files
        self.devices = devices
        measure(files)
    }

    // MARK: What to send

    /// More than this at once isn't a list anybody can look through. (Quick Share itself takes 500.)
    static let mostFiles = 5000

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
        if step.wentWell { files = [] } // those are on the phone already
        if case .done = step { step = .choosing }
        kind = .files
        question = nil
        var known = Set(files), isFull = false, skipped = 0
        for url in urls where !known.contains(url) {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            if files.count >= Self.mostFiles {
                isFull = true
            } else if url.isFileURL, values?.isRegularFile == true {
                files.append(url)
                known.insert(url)
            } else {
                skipped += 1
            }
        }
        measure(files)
        note = isFull ? "That is more than fits at once. The first \(Self.mostFiles.formatted()) files are in the list."
            : skipped == 0 ? nil
            : connected == nil ? "Folders can’t be sent. Right-click a folder in Finder and choose Compress first."
            : "Folders can’t be sent here. Drag them into Phone Files, or right-click them in Finder and choose Compress."
        sendIfScanned()
    }

    func remove(_ url: URL) {
        files.removeAll { $0 == url }
        sizes[url] = nil
        question = nil
    }

    func clear() {
        (files, text, note, question) = ([], "", nil, nil)
        sizes = [:]
    }

    /// Asked once per file, not every time the window is drawn.
    private var sizes: [URL: Int64] = [:]

    private func measure(_ files: [URL]) {
        for url in files where sizes[url] == nil {
            sizes[url] = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    func size(of url: URL) -> Int64 { sizes[url] ?? 0 }
    var totalBytes: Int64 { files.reduce(0) { $0 + size(of: $1) } }

    /// Handed over while something was being sent. It is next.
    @Published private(set) var waiting: (files: [URL], text: String?, why: String?) = ([], nil, nil)
    var hasWaiting: Bool { !waiting.files.isEmpty || waiting.text != nil }

    func take(_ handed: HandOver) {
        var files: [URL] = [], text: String?, why: String?
        switch handed {
        case .files(let urls):   files = urls
        case .text(let string):  text = string
        case .document(let data, let name, let reason):
            guard let file = drafts.place(for: name),
                  FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                note = "There isn’t enough free space on this Mac."
                return
            }
            (files, why) = ([file], reason)
        }
        if step.isBusy {
            waiting = (waiting.files + files.filter { !waiting.files.contains($0) }, text ?? waiting.text, why ?? waiting.why)
            return
        }
        if let text {
            if case .done = step { step = .choosing }
            (kind, note, question) = (.text, nil, nil)
            self.text = text
        }
        if !files.isEmpty {
            add(files)
            if let why, note == nil { note = why }
        }
    }

    private func takeWaiting() {
        guard hasWaiting, !step.isBusy else { return }
        let next = waiting
        waiting = ([], nil, nil)
        if let text = next.text { take(.text(text)) }
        if !next.files.isEmpty {
            add(next.files)
            if note == nil { note = next.why }
        }
    }

    /// Command-V in the window: files, a text or a picture that was copied.
    func paste(from pasteboard: NSPasteboard) -> Bool {
        switch SmartClipboard.contents(of: pasteboard) {
        case .files(let files):  take(.files(files))
        case .text(let text):    take(.text(text))
        case .picture(let data): take(.document(data, name: SmartClipboard.pictureName(data), why: "The picture you copied goes to the phone as a file."))
        case .nothing, .notAllowed: return false
        }
        return true
    }

    // MARK: Finding phones

    func windowOpened() {
        guard browser == nil else { return }
        qr = ShareQRCode()
        hasSent = false
        (note, question, lost, showsOthers) = (nil, nil, nil, false)
        if !step.isBusy { step = .choosing }
        if let known = link.known() { found(current: known, all: link.all()) }
        look()
        watchConnectedPhone()
    }

    /// Which phone is connected can change while the window is open.
    private func watchConnectedPhone() {
        watch?.cancel()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                guard let link = self?.link else { return }
                let phone = await link.look()
                guard !Task.isCancelled, let self else { return }
                self.found(current: phone, all: link.all())
                try? await Task.sleep(for: .seconds(2.5))
            }
        }
    }

    /// The phone that is shown stays the one until somebody chooses another.
    func found(current: ConnectedPhone?, all: [ConnectedPhone]) {
        let all = all.isEmpty ? current.map { [$0] } ?? [] : all
        var new: ConnectedPhone?, gone: ConnectedPhone?
        if let shown = connected ?? lost {
            new = all.first { $0.serial == shown.serial }
            if new == nil, !all.isEmpty { gone = shown }
        } else {
            new = current ?? (all.count == 1 ? all[0] : nil)
        }
        if phones != all { phones = all }
        if connected != new { (connected, question) = (new, nil) }
        if lost != gone { lost = gone }
    }

    func choose(_ phone: ConnectedPhone) {
        guard !step.isBusy, phones.contains(where: { $0.serial == phone.serial }) else { return }
        (connected, lost, question) = (phone, nil, nil)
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
        run += 1
        outbound = nil
        waiting = ([], nil, nil)
        devices = []
        clear()
        kind = .files
        step = .choosing
        (connected, phones, lost) = (nil, [], nil)
        drafts.remove()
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
                    self.isLookingBlocked = false
                case .waiting, .failed:
                    self.isLookingBlocked = true
                default:
                    break
                }
            }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    /// macOS doesn't let the app look for phones on the Wi-Fi.
    @Published private(set) var isLookingBlocked = false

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

    // MARK: Not twice by accident

    /// The same files went to the same phone a moment ago.
    struct Question: Equatable {
        let title, detail: String
        /// How many of the files are new. 0: all of them were sent before.
        let others: Int
    }
    @Published private(set) var question: Question?
    private var ifYes: (() -> Void)?
    /// When which file went to which phone, as numbers that say nothing about either. Only in memory, and
    /// forgotten after ten minutes.
    private var recent: [Int: Date] = [:]
    static let soon: TimeInterval = 600

    private func mark(_ url: URL, _ target: String) -> Int {
        let facts = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        var hasher = Hasher()
        hasher.combine(target)
        hasher.combine(url.path)
        hasher.combine(facts?.fileSize)
        hasher.combine(facts?.contentModificationDate)
        return hasher.finalize()
    }

    private func remember(_ files: [URL], on target: String) {
        for url in files { recent[mark(url, target)] = clock() }
    }

    /// True when these files may go now. Otherwise the question is shown, and `then` is what "Send Again" does.
    private func isFine(_ files: [URL], to target: String, name: String, _ then: @escaping () -> Void) -> Bool {
        let now = clock()
        recent = recent.filter { now.timeIntervalSince($0.value) < Self.soon && $0.value <= now }
        let before = files.compactMap { recent[mark($0, target)] }
        guard let last = before.max() else { return true }
        let minutes = Int(now.timeIntervalSince(last) / 60)
        let when = minutes < 1 ? "less than a minute ago" : minutes == 1 ? "a minute ago" : "\(minutes) minutes ago"
        let all = before.count == files.count
        let what = files.count == 1 ? "this file" : all ? "these \(files.count) files" : before.count == 1 ? "1 of these files" : "\(before.count) of these files"
        question = Question(title: "Send again?", detail: "You sent \(what) to “\(name)” \(when). Nothing is replaced there: sent again, there are two.",
                            others: files.count - before.count)
        ifYes = then
        againTarget = target
        return false
    }
    private var againTarget = ""

    func answer(again: Bool) {
        let action = ifYes
        (question, ifYes) = (nil, nil)
        if again { action?() }
    }

    /// Leaves out what was sent before, and sends the rest.
    func sendOnlyNew() {
        guard question != nil, let action = ifYes else { return }
        files.removeAll { recent[mark($0, againTarget)] != nil }
        (question, ifYes) = (nil, nil)
        if !files.isEmpty { action() }
    }

    // MARK: Sending with Quick Share

    func send(to device: NearbyDevice) {
        send(to: device.endpoint, name: device.name, qr: device.scanned ? qr : nil)
    }

    func send(to endpoint: NWEndpoint, name: String, qr: ShareQRCode?, again: Bool = false) {
        guard !step.isBusy, question == nil, let share else { return }
        autoSend?.cancel()
        let target = "Quick Share \(name)"
        if case .files(let files) = share {
            guard files.count <= QuickShareInbound.Limits.files else {
                note = "Quick Share takes \(QuickShareInbound.Limits.files) files at a time."
                return
            }
            guard again || isFine(files, to: target, name: name, { [weak self] in self?.send(to: endpoint, name: name, qr: qr, again: true) }) else { return }
        }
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
                    progress: { done, total in
                        onMain {
                            $0.measure(done, of: total)
                            $0.step = .sending(name, done: done, total: total)
                        }
                    },
                    finished: { result in
                        onMain {
                            $0.outbound = nil
                            if result == .sent, case .files(let files) = share { $0.remember(files, on: target) }
                            $0.ended(result, name: name, Outcome(what: share.words))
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
    enum Direct: Equatable { case copy, openLink, copyText }
    var direct: Direct? {
        switch share {
        case .files?:          return .copy
        case .text(let text)?:
            if Validation.isSafeLink(text.trimmingCharacters(in: .whitespacesAndNewlines)) { return .openLink }
            return textIsTooLong ? nil : .copyText
        case nil:              return nil
        }
    }

    /// Too long for where it would go: a connected phone's clipboard holds less than Quick Share takes.
    var textIsTooLong: Bool {
        kind == .text && text.utf8.count > (connected == nil ? QuickShareInbound.Limits.text : PhoneCommand.longestText)
    }

    func makeTextAFile() {
        guard !step.isBusy, !text.isEmpty else { return }
        let long = text
        text = ""
        take(.document(Data(long.utf8), name: "Text from Mac.txt", why: "The text goes to the phone as a file."))
    }

    /// Files go into the phone's Downloads folder, where nothing is replaced. A link opens in its browser, a
    /// text goes on its clipboard. `shown` is the phone whose name was on the button.
    func sendToConnectedPhone(_ shown: ConnectedPhone? = nil, as way: Direct? = nil, again: Bool = false) {
        guard !step.isBusy, question == nil, let phone = connected, let adb = link.adb, let share, let direct = way ?? direct,
              shown == nil || shown?.serial == phone.serial else { return }
        autoSend?.cancel()
        if case .files(let files) = share, !again {
            guard isFine(files, to: phone.serial, name: phone.name, { [weak self] in self?.sendToConnectedPhone(phone, again: true) }) else { return }
        }
        note = nil
        run += 1
        let run = run
        let outcome = Outcome(what: share.words, serial: direct == .copy ? phone.serial : nil)
        func finish(_ result: SendResult) {
            guard self.run == run, step.isBusy else { return }
            ended(result, name: phone.name, outcome)
        }
        switch (direct, share) {
        case (.copy, .files(let files)):
            step = .copying(phone.name, files.count == 1 ? files[0].lastPathComponent : "\(files.count) files")
            let total = totalBytes
            transfers.onActivity = { [weak self] line in
                MainActor.assumeIsolated {
                    guard let self, self.run == run, case .copying = self.step else { return }
                    self.step = .copying(phone.name, line)
                }
            }
            transfers.onProgress = { [weak self] bytes in
                MainActor.assumeIsolated {
                    guard let self, self.run == run, case .copying = self.step else { return }
                    self.measure(bytes, of: total)
                    self.copied = max(self.copied ?? 0, bytes)
                }
            }
            transfers.onFinished = { [weak self] summary in
                MainActor.assumeIsolated {
                    guard let self, self.run == run, self.step.isBusy else { return }
                    self.remember(summary.sent, on: phone.serial)
                    var outcome = outcome
                    (outcome.failures, outcome.arrived) = (summary.failures, summary.copied)
                    // Only what is missing stays in the list, so that trying again doesn't send the others twice.
                    let there = Set(summary.sent), result = Self.result(of: summary)
                    if result != .sent { self.files.removeAll(where: there.contains) }
                    self.ended(result, name: phone.name, outcome)
                    if result == .stopped, !there.isEmpty {
                        self.note = "\(there.count == 1 ? "1 file" : "\(there.count) files") had already arrived on “\(phone.name)”. The others are still in the list."
                    }
                }
            }
            transfers.send(files, into: .downloads, using: adb, serial: phone.serial)
        case (.openLink, .text(let text)):
            step = .connecting(phone.name)
            Task {
                let opened = await adb.openLink(text.trimmingCharacters(in: .whitespacesAndNewlines), serial: phone.serial)
                finish(opened ? .opened : .failed("the phone didn’t open the link"))
            }
        case (.copyText, .text(let text)):
            step = .connecting(phone.name)
            Task {
                let there = await link.putText(text, phone.serial)
                finish(there ? .onClipboard : .failed("the phone didn’t take the text. Unlock it, then try again"))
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

    /// What the last screen says and offers.
    struct Outcome: Equatable {
        var what = ""
        /// The connected phone the files are on: it can show them.
        var serial: String?
        /// One line for each file that didn't arrive.
        var failures: [String] = []
        var arrived = 0
    }
    private(set) var outcome = Outcome()

    private func ended(_ result: SendResult, name: String, _ outcome: Outcome) {
        self.outcome = outcome
        step = result == .stopped ? .choosing : .done(name, result)
        if result == .stopped { takeWaiting() }
    }

    /// "Show on Phone": its Downloads folder, on its own screen or in the mirror.
    func showOnPhone() {
        guard step.wentWell, let serial = outcome.serial, let adb = link.adb, !isShowing else { return }
        isShowing = true
        note = nil
        Task {
            let shown = await adb.showDownloads(serial: serial)
            isShowing = false
            if step.wentWell { note = shown ? "Your phone shows its Downloads now." : "The phone didn’t open its Downloads. Look in its Files app." }
        }
    }
    @Published private(set) var isShowing = false

    /// "Scan with My Phone": lights the screen that Pocket mode keeps dark and opens the phone's camera.
    func scanWithConnectedPhone() {
        guard !preparingPhone, let phone = connected, let adb = link.adb else { return }
        preparingPhone = true
        note = nil
        Task {
            defer { preparingPhone = false }
            let wasDark = phone.isDark
            // Only the mirrored phone can be dark because of Pocket mode.
            guard phone.isMirrored ? await link.light() : true else {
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
        if transfers.isBusy { return transfers.cancel() }
        if let outbound { return queue.async { outbound.stop() } }
        guard step.isBusy else { return }
        run += 1 // an answer that still comes is ignored
        ended(.stopped, name: "", Outcome())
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
        if !keepingFiles { clear() }
        note = nil
        step = .choosing
        takeWaiting()
    }

    // MARK: How long it takes

    /// When the first bytes were counted, and how many there were.
    private var pace: (start: Date, first: Int64)?
    /// "about 3 minutes left", once that can be said.
    @Published private(set) var timeLeft: String?

    private func measure(_ done: Int64, of total: Int64) {
        guard let pace else {
            pace = (clock(), done)
            timeLeft = nil
            return
        }
        let left = Self.timeLeft(done: done - pace.first, left: total - done, after: clock().timeIntervalSince(pace.start))
        if left != timeLeft { timeLeft = left }
    }

    /// nil as long as it is only a guess, and when it is nearly over anyway.
    nonisolated static func timeLeft(done: Int64, left: Int64, after seconds: TimeInterval) -> String? {
        guard seconds >= 4, done > 0, left > 0 else { return nil }
        let rest = Double(left) * seconds / Double(done)
        switch rest {
        case ..<10:    return nil
        case ..<55:    return "less than a minute left"
        case ..<90:    return "about a minute left"
        case ..<5400:  return "about \(Int((rest / 60).rounded())) minutes left"
        case ..<86400: return "about \(Int((rest / 3600).rounded())) hours left"
        default:       return nil
        }
    }

    // MARK: The words

    var what: String { share?.words ?? "it" }

    static func words(for result: SendResult, name: String, isText: Bool = false) -> (title: String, detail: String) {
        switch result {
        case .opened:           return ("Opened on “\(name)”", "The link is in the phone’s browser. If the phone is locked, unlock it to see it.")
        case .onClipboard:      return ("On “\(name)”’s clipboard", "Touch and hold a text field on the phone, then tap Paste.")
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

extension OutgoingShare {
    /// "“photo.jpg”", "3 files", "the link"
    var words: String {
        switch self {
        case .files(let files): return files.count == 1 ? "“\(files[0].lastPathComponent)”" : "\(files.count) files"
        case .text(let text):   return Self.isLink(text) ? "the link" : "the text"
        }
    }
}
