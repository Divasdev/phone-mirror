import AppKit
import Quartz
import SwiftUI

/// Looking at files that are on the phone without saving them: Space opens the Mac's own Quick Look, with
/// everything it knows (photos, videos, audio, PDF, documents).
///
/// Quick Look can only show a file that is on this Mac, so a temporary copy is fetched first (`PhoneCopies`):
/// one at a time, into the app's private folder, read-only, and marked as coming from elsewhere. A big file is
/// only fetched after the person has said so. The copies are removed a minute after the preview closes, when
/// the window closes and when the app quits.

/// Where the files on screen come from. Taken once, when the list was read, and used for everything that is
/// done with that list, so that nothing is ever asked of another phone.
struct PhoneSource {
    let adb: ADB
    let phone: Device
    var serial: String { phone.serial }
    var name: String { phone.shownName }
    var isWireless: Bool { phone.connection == .wifi }
}

extension Device {
    /// The phone's name the way the app writes it, e.g. "POCO X4 Pro".
    var shownName: String { model?.replacingOccurrences(of: "_", with: " ") ?? "Your phone" }
    var linkName: String { connection == .usb ? "USB cable" : "Wi-Fi" }
}

/// Fetches temporary copies of files on the phone, one at a time.
@MainActor
final class PhoneCopies: ObservableObject {
    struct Progress: Equatable {
        let name: String
        var done: Int64
        let total: Int64
        var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
    }

    enum Outcome: Equatable {
        case ready(URL)
        case failed(String)
        case stopped
    }

    /// The copy being fetched, for the bar at the bottom of the window. Only set once it takes a moment.
    @Published private(set) var progress: Progress?

    private let folder: PrivateFolder
    /// What all copies together may take on this Mac's disk. The oldest go first.
    private let limit: Int64
    private var ready: [(entry: PhoneEntry, file: URL)] = []
    private var fetching: Fetch?

    init(folder: PrivateFolder = PrivateFolder(), limit: Int64 = 1_500_000_000) {
        self.folder = folder
        self.limit = limit
    }

    /// Files up to this size are fetched without asking.
    static func isSmall(_ size: Int64, wireless: Bool) -> Bool {
        size <= (wireless ? 25_000_000 : 100_000_000)
    }

    func known(_ entry: PhoneEntry) -> URL? {
        ready.first { $0.entry == entry && FileManager.default.fileExists(atPath: $0.file.path) }?.file
    }

    /// Fetches a copy; whatever was being fetched is stopped. `then` is called once.
    func fetch(_ entry: PhoneEntry, from source: PhoneSource, then: @escaping (Outcome) -> Void) {
        if let file = known(entry) { return then(.ready(file)) }
        cancel()
        let size = entry.file.size
        guard entry.file.kind == .file else { return then(.failed("a folder can’t be looked at")) }
        guard size <= limit else { return then(.failed("it is too big for a preview. Save it to Downloads instead")) }
        let space = try? FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        if let space, space < size + 300_000_000 { return then(.failed("there isn’t enough free space on this Mac")) }
        makeRoom(for: size)
        guard let place = folder.place(for: entry.file.name) else { return then(.failed("this Mac’s temporary folder can’t be used")) }

        let fetch = Fetch(place: place, then: then)
        fetching = fetch
        fetch.watch = Task { [weak self] in
            // The first half second passes without a progress bar: most photos are here by then.
            try? await Task.sleep(for: .milliseconds(500))
            while !Task.isCancelled, let self, self.fetching === fetch {
                let done = (try? FileManager.default.attributesOfItem(atPath: place.path)[.size] as? Int64) ?? 0
                let now = Progress(name: entry.file.name, done: done, total: size)
                if self.progress != now { self.progress = now }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        let timeout = FileTransfers.timeout(forBytes: size), adb = source.adb, serial = source.serial, path = entry.path
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = adb.pullBlocking(path, to: place, serial: serial, timeout: timeout, onStart: fetch.track)
            if result.succeeded {
                place.markAsFromPhone()
                chmod(place.path, 0o400) // a preview is for looking; changes to it would be lost
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.finished(fetch, entry, result) } }
        }
    }

    private func finished(_ fetch: Fetch, _ entry: PhoneEntry, _ result: ProcessResult) {
        fetch.watch?.cancel()
        let isCurrent = fetching === fetch
        if isCurrent {
            fetching = nil
            progress = nil
        }
        guard isCurrent, !fetch.isStopped else {
            folder.discard(fetch.place)
            return fetch.finish(.stopped)
        }
        guard result.succeeded else {
            folder.discard(fetch.place)
            return fetch.finish(.failed(FileTransfers.reason(from: result)))
        }
        ready.append((entry, fetch.place))
        fetch.finish(.ready(fetch.place))
    }

    private func makeRoom(for size: Int64) {
        var total = ready.reduce(size) { $0 + $1.entry.file.size }
        while total > limit, !ready.isEmpty {
            let oldest = ready.removeFirst()
            total -= oldest.entry.file.size
            folder.discard(oldest.file)
        }
    }

    /// Stops the copy that is being fetched, if there is one.
    func cancel() {
        guard let fetch = fetching else { return }
        fetching = nil
        progress = nil
        fetch.stop()
        fetch.finish(.stopped)
    }

    /// Stops and removes everything.
    func clean() {
        cancel()
        ready = []
        folder.remove()
    }

    var isEmpty: Bool { ready.isEmpty && fetching == nil }

    private final class Fetch: @unchecked Sendable {
        let place: URL
        // These two are only used on the main thread.
        var watch: Task<Void, Never>?
        private var then: ((Outcome) -> Void)?
        private let lock = NSLock()
        private var process: RunningProgram?
        private var stopped = false

        init(place: URL, then: @escaping (Outcome) -> Void) {
            self.place = place
            self.then = then
        }

        var isStopped: Bool {
            lock.lock(); defer { lock.unlock() }
            return stopped
        }

        @MainActor func finish(_ outcome: Outcome) {
            let then = then
            self.then = nil
            then?(outcome)
        }

        func track(_ process: RunningProgram) {
            lock.lock()
            self.process = process
            let stopNow = stopped
            lock.unlock()
            if stopNow { process.terminate() }
        }

        func stop() {
            lock.lock()
            stopped = true
            let process = process
            lock.unlock()
            if let process, process.isRunning { process.terminate() }
        }
    }
}

/// The list or grid that shows the files: Quick Look's window grows out of the chosen file and hands the
/// arrow keys back to the list, as in Finder.
@MainActor
protocol PreviewList: AnyObject {
    func previewFrame(for entry: PhoneEntry) -> NSRect?
    func previewKey(_ event: NSEvent)
}

/// Runs Quick Look for one window.
@MainActor
final class PhonePreviews: NSObject, ObservableObject {
    /// Quick Look's own window. The tests put in their own, because the real one would come up in front.
    @MainActor
    struct Panel {
        var isOpen: @MainActor () -> Bool = { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }
        var open: @MainActor () -> Void = { QLPreviewPanel.shared().makeKeyAndOrderFront(nil) }
        var close: @MainActor () -> Void = { if QLPreviewPanel.sharedPreviewPanelExists() { QLPreviewPanel.shared().orderOut(nil) } }
        var reload: @MainActor () -> Void = { if QLPreviewPanel.sharedPreviewPanelExists() { QLPreviewPanel.shared().reloadData() } }
        var refresh: @MainActor () -> Void = { if QLPreviewPanel.sharedPreviewPanelExists() { QLPreviewPanel.shared().refreshCurrentPreviewItem() } }
    }

    final class Item: NSObject, QLPreviewItem {
        let entry: PhoneEntry
        /// nil makes Quick Look show that something is on its way.
        var url: URL?
        var isReal = false
        var previewItemURL: URL! { url }
        var previewItemTitle: String! { entry.file.name }
        init(_ entry: PhoneEntry) { self.entry = entry }
    }

    let copies: PhoneCopies
    weak var list: PreviewList?
    /// The phone the list was read from.
    var source: PhoneSource?
    /// A file too big to fetch without asking. The window shows the question.
    @Published private(set) var question: PhoneEntry?

    private(set) var items: [Item] = []
    private(set) var index = 0
    private let panel: Panel
    private let cards = PrivateFolder()
    private var allowed: Set<String> = []
    private var watching: NSKeyValueObservation?
    private var starting: Task<Void, Never>?
    private var tidying: Task<Void, Never>?

    init(copies: PhoneCopies? = nil, panel: Panel? = nil) {
        self.copies = copies ?? PhoneCopies()
        self.panel = panel ?? Panel()
    }

    var isOpen: Bool { panel.isOpen() }

    /// Space, or the Preview button.
    func toggle(_ entries: [PhoneEntry]) {
        if isOpen { return panel.close() }
        guard !entries.isEmpty, source != nil else { return NSSound.beep() }
        // A big file is asked about first, without an empty preview in front of the question.
        if entries.count == 1, needsAsking(entries[0]) { return question = entries[0] }
        open(entries)
    }

    private func open(_ entries: [PhoneEntry]) {
        tidying?.cancel()
        question = nil
        show(entries)
        panel.open()
    }

    /// Another file was chosen in the list while the preview is open.
    func selectionChanged(to entries: [PhoneEntry]) {
        if question != nil, question != entries.first { question = nil }
        guard isOpen, !entries.isEmpty, entries != items.map(\.entry) else { return }
        show(entries)
        panel.reload()
    }

    private func show(_ entries: [PhoneEntry]) {
        items = entries.map(Item.init)
        index = 0
        load()
    }

    /// Quick Look's own arrows, with several files chosen.
    func moved(to newIndex: Int) {
        guard newIndex != index, items.indices.contains(newIndex) else { return }
        index = newIndex
        load()
    }

    func needsAsking(_ entry: PhoneEntry) -> Bool {
        entry.file.kind == .file && !allowed.contains(entry.id) && copies.known(entry) == nil
            && !PhoneCopies.isSmall(entry.file.size, wireless: source?.isWireless ?? true)
    }

    /// "Load Preview", after the question.
    func loadAnyway() {
        guard let entry = question else { return }
        allowed.insert(entry.id)
        question = nil
        if isOpen, items.indices.contains(index), items[index].entry == entry {
            items[index].url = nil
            panel.refresh()
            load()
        } else {
            open([entry])
        }
    }

    func forgetQuestion() { question = nil }

    /// The Stop button.
    func stopLoading() { copies.cancel() }

    /// Gets what belongs to the file that is being looked at.
    private func load() {
        starting?.cancel()
        copies.cancel()
        guard items.indices.contains(index), let source else { return }
        let item = items[index], entry = item.entry
        question = nil
        if item.isReal, let url = item.url, FileManager.default.fileExists(atPath: url.path) { return }
        if entry.file.isFolder {
            return card(item, "Folder", "Double-click it to look inside.")
        }
        if needsAsking(entry) {
            question = entry
            return card(item, ShareCard.size(entry.file.size), "Too big to load by itself. Click Load Preview in the window behind this one.")
        }
        starting = Task { [weak self] in
            // Holding an arrow key down races past many files: only the one it stops at is fetched.
            if self?.copies.known(entry) == nil { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled, let self else { return }
            self.copies.fetch(entry, from: source) { [weak self] outcome in
                switch outcome {
                case .ready(let file):
                    item.url = file
                    item.isReal = true
                case .failed(let why): self?.card(item, "No preview", "What happened: \(why).", refresh: false)
                case .stopped:         self?.card(item, "Stopped", "Choose it again to load it.", refresh: false)
                }
                guard let self, self.items.indices.contains(self.index), self.items[self.index] === item else { return }
                self.panel.refresh()
            }
        }
    }

    /// Quick Look has no place for a message, so a message is a small picture.
    private func card(_ item: Item, _ title: String, _ detail: String, refresh: Bool = true) {
        item.isReal = false
        if let place = cards.place(for: "message.png"), let picture = Self.message(title, detail, symbol: item.entry.file.isFolder ? "folder" : "doc"),
           (try? picture.write(to: place)) != nil {
            item.url = place
        }
        if refresh { panel.refresh() }
    }

    static func message(_ title: String, _ detail: String, symbol: String) -> Data? {
        let size = NSSize(width: 560, height: 340)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        bitmap.size = size // twice as many pixels as points
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        (NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!).performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: size).fill()
            let look = NSImage.SymbolConfiguration(pointSize: 54, weight: .regular).applying(.init(hierarchicalColor: .secondaryLabelColor))
            if let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(look) {
                icon.draw(in: NSRect(x: (size.width - icon.size.width) / 2, y: 196, width: icon.size.width, height: icon.size.height))
            }
            let middle = NSMutableParagraphStyle()
            middle.alignment = .center
            (title as NSString).draw(in: NSRect(x: 30, y: 132, width: size.width - 60, height: 36),
                                     withAttributes: [.font: NSFont.systemFont(ofSize: 24, weight: .semibold), .foregroundColor: NSColor.labelColor, .paragraphStyle: middle])
            (detail as NSString).draw(in: NSRect(x: 60, y: 50, width: size.width - 120, height: 74),
                                      withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: middle])
        }
        return bitmap.representation(using: .png, properties: [:])
    }

    // MARK: Beginning and end

    func began(_ panel: QLPreviewPanel) {
        tidying?.cancel()
        panel.dataSource = self
        panel.delegate = self
        // The window was left alone for so long that everything has been tidied away.
        if items.isEmpty { return DispatchQueue.main.async { [self] in self.panel.close() } }
        watching = panel.observe(\.currentPreviewItemIndex) { [weak self] panel, _ in
            MainActor.assumeIsolated { self?.moved(to: panel.currentPreviewItemIndex) }
        }
    }

    /// The preview was closed. What it showed stays for a minute, in case it is opened again, or another app
    /// was handed the file from Quick Look's own menu.
    func ended(keepFor time: Duration = .seconds(60)) {
        watching = nil
        starting?.cancel()
        copies.cancel()
        tidying?.cancel()
        tidying = Task { [weak self] in
            try? await Task.sleep(for: time)
            guard !Task.isCancelled else { return }
            self?.clean()
        }
    }

    /// The window has closed or the app quits: nothing stays.
    func clean() {
        tidying?.cancel()
        starting?.cancel()
        watching = nil
        question = nil
        items = []
        index = 0
        allowed = []
        copies.clean()
        cards.remove()
    }

    func close() {
        if isOpen, items.isEmpty == false { panel.close() }
        clean()
    }
}

extension PhonePreviews: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { items.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        items.indices.contains(index) ? items[index] : nil
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown, items.count <= 1, let list else { return false }
        // Arrow keys choose the next file in the window behind, as in Finder.
        guard (123...126).contains(event.keyCode) else { return false }
        list.previewKey(event)
        return true
    }

    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        (item as? Item).flatMap { list?.previewFrame(for: $0.entry) } ?? .zero
    }
}

// MARK: - Parts the windows with phone files share

/// A menu item that knows what to do.
final class ActionItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(_ title: String, _ run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(clicked), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not from a file") }

    @objc private func clicked() { MainActor.assumeIsolated { run() } }
}

/// Symbols have different heights, and buttons would follow them.
struct ToolbarIcon: View {
    let name: String
    init(_ name: String) { self.name = name }
    var body: some View { Image(systemName: name).frame(width: 18, height: 15) }
}

/// A symbol and two lines in the middle of a window that has nothing else to show.
struct WindowNotice: View {
    let symbol: String, title: String, detail: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 34)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold))
            if !detail.isEmpty { Text(detail).foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(.center).padding(24).frame(maxWidth: 460).allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

/// The bar at the bottom of a window with files. While a preview is being fetched, or a big one has to be
/// asked about, that comes first.
struct PreviewBar<Usual: View>: View {
    @ObservedObject var previews: PhonePreviews
    @ObservedObject var copies: PhoneCopies
    @ViewBuilder let usual: Usual

    var body: some View {
        Group {
            if let big = previews.question {
                HStack(spacing: 8) {
                    Image(systemName: "eye").accessibilityHidden(true)
                    Text("“\(big.file.name)” is \(ShareCard.size(big.file.size)). Load it for a preview?").lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button("Not Now") { previews.forgetQuestion() }
                    Button("Load Preview") { previews.loadAnyway() }.buttonStyle(.borderedProminent)
                }
            } else if let progress = copies.progress {
                HStack(spacing: 8) {
                    ProgressView(value: progress.fraction).frame(width: 110)
                    Text("Loading “\(progress.name)”").lineLimit(1).truncationMode(.middle)
                    Text("\(ShareCard.size(progress.done)) of \(ShareCard.size(progress.total))").monospacedDigit().fixedSize()
                    Spacer(minLength: 8)
                    Button("Stop") { previews.stopLoading() }
                }
            } else {
                usual
            }
        }
        .foregroundStyle(.secondary).font(.callout)
        .padding(.horizontal, 14).frame(minHeight: 42)
    }
}
