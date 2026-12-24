import AppKit
import CryptoKit
import UniformTypeIdentifiers

/// The clipboard between this Mac and the phone.
///
/// Two actions, each for one text and only when asked:
///  - Copy from Phone: the app on the phone copies what is selected there, and the text comes to the Mac.
///  - Paste to Phone: the Mac's text goes onto the phone's clipboard and, while the phone is mirrored, in
///    where the cursor is.
/// They use the app's own line to the phone (PhoneLink), opened for the action and closed half a minute later:
/// opening takes about a second, so a second copy is quick.
///
/// And automatic syncing, which is off until somebody switches it on: while a mirror runs, a text copied on
/// one side is also on the other. (Until version 1.6 the mirroring engine did this by itself, all the time and without
/// saying so. That is now switched off for every mirror, see `MirrorOptions.connection`; Command-C and
/// Command-V inside the mirror don't need it.) What password managers mark as secret is never sent, nothing
/// is written down, and what the app itself put on a clipboard is recognised, so texts don't go round in
/// circles.
///
/// Only text: Android has no way for a computer to put a picture on its clipboard. A picture or files on the
/// Mac's clipboard are handed to Send to Phone, which puts them into the phone's Downloads folder.
@MainActor
final class SmartClipboard: ObservableObject {
    /// The phone an action or the syncing is about, by the name that is shown.
    struct Phone: Equatable {
        let serial: String, name: String
        var isMirrored = false
    }

    enum Sync: Equatable {
        case off
        /// Switched on, but no mirror is running.
        case waiting
        case connecting(String)
        case on(String)
        /// The line to the phone ended and couldn't be opened again.
        case lost(String)
    }

    private enum Key { static let sync = "clipboardSync", pastes = "clipboardPastes" }

    /// Texts longer than this aren't synced by themselves.
    static let longestSynced = 100_000

    @Published private(set) var sync = Sync.off
    /// macOS lets the app read the Mac's clipboard without asking each time.
    @Published private(set) var macMayBeRead = true
    @Published private(set) var isWorking = false

    @Published var syncIsWanted: Bool {
        didSet {
            guard syncIsWanted != oldValue else { return }
            defaults.set(syncIsWanted, forKey: Key.sync)
            restart()
        }
    }
    /// Paste to Phone also pastes at the cursor, while the phone is mirrored.
    @Published var pastesAtCursor: Bool { didSet { defaults.set(pastesAtCursor, forKey: Key.pastes) } }

    private let defaults: UserDefaults
    private let pasteboard: NSPasteboard
    /// Makes a line to a phone. The tests put in one to a pretend phone.
    var makeLink: (PhoneLink.Options, String) -> PhoneLink? = { _, _ in nil }
    var tell: (ActionNotice) -> Void = { _ in }
    /// What can't go through the phone's clipboard goes to Send to Phone.
    var handOver: (HandOver) -> Void = { _ in }
    /// Something was copied or pasted.
    var worked: () -> Void = {}
    var access: Access

    private var kept: (serial: String, link: PhoneLink)?
    private var letGo: Task<Void, Never>?
    let keepOpen: Duration

    init(defaults: UserDefaults, pasteboard: NSPasteboard = .general, keepOpen: Duration = .seconds(30)) {
        self.defaults = defaults
        self.pasteboard = pasteboard
        self.keepOpen = keepOpen
        syncIsWanted = defaults.bool(forKey: Key.sync)
        pastesAtCursor = defaults.object(forKey: Key.pastes) as? Bool ?? true
        access = Access(pasteboard)
        sync = syncIsWanted ? .waiting : .off
    }

    // MARK: May the clipboard be read?

    /// Since macOS 15.4 the Mac can ask the person before an app reads what others have copied.
    struct Access {
        enum Answer { case yes, asks, never }
        var answer: () -> Answer

        init(answer: @escaping () -> Answer) { self.answer = answer }

        init(_ pasteboard: NSPasteboard) {
            answer = {
                guard #available(macOS 15.4, *) else { return .yes }
                switch pasteboard.accessBehavior {
                case .ask:         return .asks
                case .alwaysDeny:  return .never
                // `.default` means: never asked so far. Reading once finds out.
                default:           return .yes
                }
            }
        }
    }

    // MARK: Copy from Phone

    func copyFromPhone(_ phone: Phone?) {
        guard let phone else { return tell(.noPhone) }
        run(phone, "Copying from \(phone.name)…") { [self] link in
            guard let text = await link.phoneClipboard(copying: true), !text.isEmpty else {
                return ActionNotice(symbol: "doc.on.clipboard", title: "No text came from \(phone.name)",
                                    detail: "Select a text on the phone first. A locked phone and pictures give nothing.", isProblem: true)
            }
            put(text, byItself: false)
            worked()
            return ActionNotice(symbol: "doc.on.clipboard", title: "Copied from \(phone.name)", detail: Self.size(text)
                + ", from the selection or else the phone’s clipboard. Press ⌘V where you want it.")
        }
    }

    /// Never the text itself: other people may be looking at the screen.
    static func size(_ text: String) -> String {
        if OutgoingShare.isLink(text) { return "A link" }
        return text.count == 1 ? "1 character" : "\(text.count.formatted()) characters"
    }

    // MARK: Paste to Phone

    enum Contents: Equatable {
        case text(String)
        case files([URL])
        case picture(Data)   // as a PNG or JPEG file
        case nothing
        case notAllowed
    }

    /// What is on the Mac's clipboard now.
    func contents() -> Contents {
        let found = Self.contents(of: pasteboard)
        return found == .nothing && access.answer() == .never ? .notAllowed : found
    }

    static func contents(of pasteboard: NSPasteboard) -> Contents {
        let types = pasteboard.types ?? []
        if types.contains(.fileURL),
           let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            return .files(files)
        }
        if let text = pasteboard.string(forType: .string) ?? pasteboard.string(forType: .URL), !text.isEmpty { return .text(text) }
        for type in [NSPasteboard.PasteboardType.png, .init(UTType.jpeg.identifier), .tiff] where types.contains(type) {
            guard let data = pasteboard.data(forType: type) else { continue }
            if type != .tiff { return .picture(data) }
            if PhoneThumbnail.safeSource(data) != nil, let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) { return .picture(png) }
        }
        // It offers something and doesn't give it: macOS, or its owner, said no.
        return types.contains { [.string, .fileURL, .png, .tiff].contains($0) } ? .notAllowed : .nothing
    }

    static func pictureName(_ data: Data) -> String {
        "Picture from Mac." + (data.starts(with: [0xFF, 0xD8]) ? "jpg" : "png")
    }

    func pasteToPhone(_ phone: Phone?) {
        guard let phone else { return tell(.noPhone) }
        switch contents() {
        case .files(let files):
            handOver(.files(files))
        case .picture(let data):
            handOver(.document(data, name: Self.pictureName(data),
                               why: "Android can’t take a picture from the clipboard, so it goes to the phone’s Downloads folder as a file."))
        case .nothing:
            tell(ActionNotice(symbol: "clipboard", title: "Nothing to paste", detail: "Copy a text on this Mac first.", isProblem: true))
        case .notAllowed:
            tell(ActionNotice(symbol: "hand.raised", title: "macOS didn’t let Phone Mirror read the clipboard",
                              detail: "Allow it in System Settings → Privacy & Security → Paste from Other Apps.", isProblem: true))
        case .text(let text):
            send(text, to: phone)
        }
    }

    func send(_ text: String, to phone: Phone) {
        guard text.utf8.count <= PhoneCommand.longestText else {
            return handOver(.document(Data(text.utf8), name: "Text from Mac.txt",
                                      why: "This text is too long for the phone’s clipboard, so it goes to the phone’s Downloads folder as a file."))
        }
        let pastes = pastesAtCursor && phone.isMirrored
        run(phone, "Pasting to \(phone.name)…") { [self] link in
            guard await setText(text, on: link, pasting: pastes) else {
                return ActionNotice(symbol: "iphone.slash", title: "\(phone.name) didn’t take the text", detail: "Unlock the phone and try again.", isProblem: true)
            }
            worked()
            return pastes ? ActionNotice(symbol: "arrow.right.doc.on.clipboard", title: "Sent to \(phone.name)", detail: "If it didn’t appear, tap a text field on the phone and paste.")
                : ActionNotice(symbol: "arrow.right.doc.on.clipboard", title: "On \(phone.name)’s clipboard", detail: "Touch and hold a text field on the phone, then tap Paste.")
        }
    }

    /// For the Send to Phone window, which shows its own words: the text goes on the clipboard, nothing is pasted.
    func putOnPhone(_ text: String, serial: String) async -> Bool {
        guard text.utf8.count <= PhoneCommand.longestText, let link = try? await line(to: serial) else { return false }
        defer { letGoLater() }
        return await setText(text, on: link, pasting: false)
    }

    private func setText(_ text: String, on link: PhoneLink, pasting: Bool) async -> Bool {
        let new = mark(text)
        onPhone = new // before it is sent: the phone reports the change at once
        let taken = await link.setPhoneClipboard(text, pasting: pasting, timeout: 6)
        if !taken, onPhone == new { onPhone = nil } // so that copying it again tries again
        return taken
    }

    // MARK: The line for the actions

    private func run(_ phone: Phone, _ doing: String, _ action: @escaping @MainActor (PhoneLink) async -> ActionNotice) {
        guard !isWorking else { return NSSound.beep() }
        isWorking = true
        Task {
            // Only said when it takes a moment.
            let patience = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                if !Task.isCancelled { self?.tell(ActionNotice(symbol: "", title: doing, isWorking: true)) }
            }
            let result: ActionNotice
            do {
                result = await action(try await line(to: phone.serial))
            } catch {
                result = ActionNotice(symbol: "iphone.slash", title: "\(phone.name) can’t be reached", detail: "Check the cable or the Wi-Fi, then try again.", isProblem: true)
            }
            patience.cancel()
            isWorking = false
            letGoLater()
            if !hasQuit { tell(result) }
        }
    }

    private var hasQuit = false

    private func line(to serial: String) async throws -> PhoneLink {
        letGo?.cancel()
        if let kept, kept.serial == serial, kept.link.isOpen { return kept.link }
        kept?.link.close()
        kept = nil
        guard !hasQuit, let link = makeLink(.init(control: true), serial) else { throw PhoneLink.Problem.noServer }
        kept = (serial, link)
        try await link.open()
        return link
    }

    private func letGoLater() {
        letGo?.cancel()
        letGo = Task { [weak self, keepOpen] in
            try? await Task.sleep(for: keepOpen)
            guard !Task.isCancelled, let self, !self.isWorking else { return }
            self.kept?.link.close()
            self.kept = nil
        }
    }

    var hasLine: Bool { kept != nil }

    // MARK: Automatic syncing

    /// Marks other programs put on what nobody should keep: password managers, one-time codes, text tools.
    /// (The list at nspasteboard.org, and older names of the same thing.)
    static let secretTypes: Set<String> = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword", "com.typeit4me.clipping", "de.petermaurer.TransientPasteboardType", "Pasteboard generator type",
    ]

    private var followed: Phone?
    private var syncLink: PhoneLink?
    private var starting: Task<Void, Never>?
    private var timer: Timer?
    /// Which text is on which side, as a fingerprint: the text itself isn't kept.
    private var onPhone: Data?, onMac: Data?
    /// Texts of the app's own that the phone is going to report, the same way.
    private var echoes: [Data] = []
    private var lastChange = 0
    private var announced: Set<String> = []

    private func mark(_ text: String) -> Data { Data(SHA256.hash(data: Data(text.utf8))) }

    /// The mirror of this phone has started; nil: no mirror runs.
    func follow(_ phone: Phone?) {
        guard phone?.serial != followed?.serial else { return }
        followed = phone
        restart()
    }

    private func restart() {
        stopSync()
        guard syncIsWanted else { return sync = .off }
        guard let phone = followed else { return sync = .waiting }
        sync = .connecting(phone.name)
        starting = Task { [weak self] in
            // The mirror is starting at the same moment; and if the line breaks, it is tried again a few times.
            for wait in [0.3, 2, 6, 15] {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self else { return }
                if await self.openSync(phone) { return }
            }
            guard !Task.isCancelled else { return }
            self?.sync = .lost(phone.name)
        }
    }

    private func openSync(_ phone: Phone) async -> Bool {
        guard let link = makeLink(.init(control: true, watchClipboard: true), phone.serial) else { return false }
        link.onClipboard = { [weak self] text in MainActor.assumeIsolated { self?.phoneCopied(text) } }
        link.onEnd = { [weak self, weak link] _ in
            MainActor.assumeIsolated {
                guard let self, let link, self.syncLink === link else { return }
                self.restart()
            }
        }
        do { try await link.open() } catch {
            link.close()
            return false
        }
        guard !Task.isCancelled, followed?.serial == phone.serial, syncIsWanted else {
            link.close()
            return true
        }
        syncLink = link
        // Only what is copied from now on.
        lastChange = pasteboard.changeCount
        (onPhone, onMac) = (nil, nil)
        macMayBeRead = access.answer() == .yes
        let timer = Timer(timeInterval: 0.7, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.lookAtMac() } }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        sync = .on(phone.name)
        if announced.insert(phone.serial).inserted {
            tell(macMayBeRead
                ? ActionNotice(symbol: "arrow.left.arrow.right", title: "The clipboard is shared with \(phone.name)", detail: "Texts you copy on one are on the other, while the mirror runs.")
                : ActionNotice(symbol: "arrow.left", title: "Texts from \(phone.name) come to this Mac", detail: "Not the other way: macOS doesn’t let Phone Mirror read the clipboard. " + Self.howToAllow, isProblem: true))
        }
        return true
    }

    private func stopSync() {
        starting?.cancel()
        starting = nil
        timer?.invalidate()
        timer = nil
        let link = syncLink
        syncLink = nil // first, so that its end isn't taken for a broken line
        link?.close()
        (onPhone, onMac, echoes) = (nil, nil, [])
    }

    /// Something new on the Mac's clipboard? Asking for its number neither reads it nor makes macOS ask.
    func lookAtMac() {
        let change = pasteboard.changeCount
        guard change != lastChange, let link = syncLink else { return }
        lastChange = change
        let allowed = access.answer() == .yes
        if macMayBeRead != allowed { macMayBeRead = allowed }
        guard allowed else { return }
        let types = pasteboard.types ?? []
        guard !types.contains(where: { Self.secretTypes.contains($0.rawValue) }), !types.contains(.fileURL), types.contains(.string),
              let text = pasteboard.string(forType: .string), !text.isEmpty, text.utf8.count <= Self.longestSynced else { return }
        let new = mark(text)
        onMac = new
        guard new != onPhone else { return }
        Task { _ = await setText(text, on: link, pasting: false) }
    }

    /// Another part of the app is about to put this text on the phone's clipboard, only to type it there (an "é" in the
    /// Mini Mirror). The phone reports it like something that was copied, but the Mac's clipboard has to stay as it is.
    func expectEcho(_ text: String) {
        let new = mark(text)
        // What is on the phone's clipboard already isn't reported again.
        guard syncLink != nil, (echoes.last ?? onPhone) != new else { return }
        echoes = echoes.suffix(19) + [new]
    }

    private func phoneCopied(_ text: String) {
        guard syncLink != nil, !text.isEmpty, text.utf8.count <= Self.longestSynced else { return }
        let new = mark(text)
        if let echo = echoes.firstIndex(of: new) {
            echoes.removeSubrange(...echo)
            onPhone = new
            return
        }
        // The phone also reports what was put there from here.
        guard new != onPhone else { return }
        onPhone = new
        guard new != onMac else { return }
        // ⌘V in the mirror puts the Mac's text on the phone, and then it comes back. Writing it here again would take the "secret"
        // mark from a password and the look from a formatted text, and make a copied file into its name.
        if access.answer() == .yes, pasteboard.string(forType: .string) == text { return onMac = new }
        put(text, byItself: true)
    }

    /// Puts the phone's text on the Mac's clipboard. What came by itself stays on this Mac (it isn't passed on to the person's
    /// other devices) and is marked, so that programs which keep a history of the clipboard leave it out.
    private func put(_ text: String, byItself: Bool) {
        if byItself {
            pasteboard.prepareForNewContents(with: .currentHostOnly)
            pasteboard.setString(text, forType: .string)
            pasteboard.setData(Data(), forType: .init("org.nspasteboard.AutoGeneratedType"))
        } else {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
        lastChange = pasteboard.changeCount
        onMac = mark(text)
        onPhone = onMac
    }

    /// One line for the settings and the panel, or nil while syncing is off.
    var statusLine: String? {
        switch sync {
        case .off:                  return nil
        case .waiting:              return "On. It starts with the next mirror."
        case .connecting(let name): return "Connecting to \(name)…"
        case .on(let name):         return macMayBeRead ? "Shared with \(name) now."
            : "From \(name) to this Mac only: macOS asks before an app reads the clipboard. " + Self.howToAllow
        case .lost(let name):       return "The clipboard connection to \(name) ended. It starts again with the next mirror."
        }
    }

    static let howToAllow = "Set Phone Mirror to Allow in System Settings → Privacy & Security → Paste from Other Apps."

    /// The same for the panel, shorter: whoever shares the clipboard should always see that it is shared.
    var panelLine: String? {
        switch sync {
        case .on(let name):   return macMayBeRead ? "Clipboard shared with \(name)." : "Clipboard shared from \(name) only. For both ways: " + Self.howToAllow
        case .lost(let name): return "Clipboard no longer shared with \(name)."
        default:              return nil
        }
    }

    var isSyncing: Bool { if case .on = sync { return true } else { return false } }

    func quit() {
        hasQuit = true
        letGo?.cancel()
        stopSync()
        kept?.link.close()
        kept = nil
    }
}

extension ActionNotice {
    static let noPhone = ActionNotice(symbol: "iphone.slash", title: "No phone connected", detail: "Connect your phone first.", isProblem: true)
}
