import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// "Recent Photos": the phone's newest photos and screenshots as a grid, to drag into Finder or another app,
/// to copy, to look at, or to save.
///
/// The phone is only asked when the window opens or comes back to the front, and with Refresh. It answers
/// with the names, dates and sizes of the pictures in a few folders (adb's file service, read-only); small
/// pictures then come one by one for what is on screen (PhoneThumbnails.swift). What is dragged, copied or
/// saved is the original file. Nothing is changed on the phone, and nothing stays on the Mac except what the
/// person puts there.

/// Which pictures the window shows.
enum PhotoFilter: String, CaseIterable, Identifiable {
    case all = "All", camera = "Camera", screenshots = "Screenshots", downloads = "Downloads"
    var id: Self { self }

    var nothing: (symbol: String, title: String, detail: String) {
        switch self {
        case .all:         return ("photo.on.rectangle.angled", "No photos yet", "Photos, screenshots and downloaded pictures from your phone show up here.")
        case .camera:      return ("camera", "No camera photos", "Take a photo with your phone, then click Refresh. Photos saved to a memory card aren’t shown.")
        case .screenshots: return ("camera.viewfinder", "No screenshots", "Take a screenshot on your phone, then click Refresh.")
        case .downloads:   return ("arrow.down.circle", "No pictures in Downloads", "Pictures you download on your phone show up here.")
        }
    }
}

/// A picture on the phone, and where it belongs.
struct PhonePhoto: Equatable {
    /// nil: a folder of some app inside DCIM. Shown under All only.
    let filter: PhotoFilter?
    let entry: PhoneEntry
}

/// Finds the pictures. Plain functions, so that they can be tested with a pretend phone.
enum PhotoFinder {
    enum Answer {
        case photos([PhonePhoto])
        /// The phone didn't even show its storage: it was restarted and not unlocked since, or it broke off.
        case noStorage
        case failed(String)
    }

    /// Where phones keep them. Screenshots are in DCIM on Samsung and Xiaomi, in Pictures on a Pixel.
    static let fixed: [(PhotoFilter, PhoneFolder)] = [
        (.screenshots, PhoneFolder(names: ["DCIM", "Screenshots"])),
        (.screenshots, PhoneFolder(names: ["Pictures", "Screenshots"])),
        (.downloads, .downloads),
    ]

    /// "Camera", and the numbered folders of the camera standard, such as "100ANDRO" or "101_PANA".
    static func isCameraFolder(_ name: String) -> Bool {
        name == "Camera" || (name.count == 8 && name.prefix(3).allSatisfy { $0.isASCII && $0.isNumber })
    }

    static func find(adb: ADB, serial: String) async -> Answer {
        let dcim = PhoneFolder(names: ["DCIM"])
        guard case .files(let top, let dcimSeen) = await adb.list(dcim, serial: serial, timeout: 30) else {
            return await whatIsWrong(adb: adb, serial: serial)
        }
        let inside = top.filter { $0.isFolder && $0.isListed && $0.name != "Screenshots" }
            .sorted { $0.modified > $1.modified }.prefix(24)
        let folders = inside.map { (isCameraFolder($0.name) ? PhotoFilter.camera : nil, dcim.child($0.name)) } + fixed.map { (Optional($0.0), $0.1) }

        var found = pictures(top, in: dcim, as: .camera)
        var failure: String?, sawAnything = dcimSeen
        // Three at a time: asking for all folders at once isn't faster over Wi-Fi.
        var parts = [[PhonePhoto]](repeating: [], count: folders.count) // always in the same order, whoever answers first
        await withTaskGroup(of: (Int, FolderListing).self) { group in
            var next = folders.indices.makeIterator()
            func add() {
                guard let index = next.next() else { return }
                group.addTask { (index, await adb.list(folders[index].1, serial: serial, timeout: 60)) }
            }
            for _ in 0..<3 { add() }
            for await (index, listing) in group {
                switch listing {
                case .files(let files, let seen):
                    parts[index] = pictures(files, in: folders[index].1, as: folders[index].0)
                    sawAnything = sawAnything || seen
                case .failed(let why): failure = why
                }
                if !Task.isCancelled { add() }
            }
        }
        found += parts.joined()
        if found.isEmpty, !sawAnything || failure != nil { return await whatIsWrong(adb: adb, serial: serial) }
        return .photos(found)
    }

    private static func whatIsWrong(adb: ADB, serial: String) async -> Answer {
        switch await adb.list(PhoneFolder(), serial: serial, timeout: 15) {
        case .files(_, folderSeen: true): return .photos([])
        case .files:                      return .noStorage
        case .failed(let why):            return .failed(why)
        }
    }

    private static func pictures(_ files: [PhoneFile], in folder: PhoneFolder, as filter: PhotoFilter?) -> [PhonePhoto] {
        files.filter { $0.isListed && $0.size > 0 && FileCategory.of($0) == .photos }
            .map { PhonePhoto(filter: filter, entry: PhoneEntry(folder: folder, file: $0)) }
    }

    /// The newest first, one part for each day.
    static func days(_ photos: [PhonePhoto], filter: PhotoFilter, now: Date = Date(), calendar: Calendar = .current) -> [PhoneGrid.Section] {
        var chosen: [PhoneEntry] = photos.filter { filter == .all || $0.filter == filter }.map(\.entry)
        chosen.sort { (a: PhoneEntry, b: PhoneEntry) -> Bool in
            a.file.modified == b.file.modified ? a.path > b.path : a.file.modified > b.file.modified
        }
        var sections: [PhoneGrid.Section] = []
        var day: DateInterval?
        for entry in chosen {
            // The end of a day already belongs to the next one.
            if let day, entry.file.modified >= day.start, entry.file.modified < day.end {
                sections[sections.count - 1].entries.append(entry)
            } else {
                day = calendar.dateInterval(of: .day, for: entry.file.modified)
                sections.append(.init(title: title(for: entry.file.modified, now: now, calendar: calendar), entries: [entry]))
            }
        }
        return sections
    }

    static func title(for date: Date, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 0 { return "Today" }
        if days == 1 { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = calendar.locale ?? .current
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "EEEEdMMMM" : "EEEEdMMMMyyyy")
        return formatter.string(from: date)
    }
}

/// What the window shows.
@MainActor
final class RecentPhotos: ObservableObject {
    static let shared = RecentPhotos()

    struct Notice: Equatable { let symbol, title, detail: String }

    @Published var filter = PhotoFilter.all { didSet { if filter != oldValue { arrange() } } }
    @Published private(set) var sections: [PhoneGrid.Section] = []
    @Published private(set) var notice: Notice?
    @Published private(set) var isLoading = false
    @Published private(set) var source: PhoneSource?
    @Published private(set) var selected: [PhoneEntry] = []
    @Published private(set) var activity: String?
    @Published private(set) var resultLine: String?
    @Published private(set) var failureDetails: String?
    private(set) var version = 0
    var hasCopied = false

    let transfers = FileTransfers()
    let thumbnails = PhoneThumbnails()
    let previews: PhonePreviews
    /// Finds adb and the phone in use. The tests put in their own.
    var findPhone: @MainActor () async -> (adb: ADB?, devices: [Device], phone: Device?) = FileBrowser.phoneInUse
    /// The tests never touch the real clipboard.
    private let pasteboard: NSPasteboard
    private let downloads: URL?

    private var photos: [PhonePhoto] = []
    private var loading: Task<Void, Never>?
    private var loadedAt: Date?

    init(pasteboard: NSPasteboard = .general, previews: PhonePreviews? = nil,
         downloads: URL? = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first) {
        self.pasteboard = pasteboard
        self.previews = previews ?? PhonePreviews()
        self.downloads = downloads
        transfers.onActivity = { [weak self] text in
            MainActor.assumeIsolated {
                self?.activity = text
                self?.resultLine = nil
                self?.failureDetails = nil
            }
        }
        transfers.onFinished = { [weak self] summary in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.activity = nil
                self.failureDetails = summary.failures.isEmpty ? nil : summary.failures.joined(separator: "\n")
                self.resultLine = FileBrowser.resultText(for: summary)
                if summary.copied > 0, summary.failures.isEmpty { self.hasCopied = true }
            }
        }
    }

    var count: Int { sections.reduce(0) { $0 + $1.entries.count } }

    // MARK: Reading

    /// The window came to the front. Going back and forth between two windows doesn't ask the phone each time.
    func windowIsActive() {
        if let loadedAt, Date().timeIntervalSince(loadedAt) < 8, source != nil { return }
        reload()
    }

    func reload() {
        loading?.cancel()
        isLoading = true
        loading = Task { [weak self] in
            guard let find = self?.findPhone else { return }
            let found = await find()
            var answer: PhotoFinder.Answer?
            if let adb = found.adb, let phone = found.phone { answer = await PhotoFinder.find(adb: adb, serial: phone.serial) }
            guard !Task.isCancelled, let self else { return }
            self.isLoading = false
            self.loadedAt = Date()
            self.show(answer, adb: found.adb, phone: found.phone, devices: found.devices)
        }
    }

    private func show(_ answer: PhotoFinder.Answer?, adb: ADB?, phone: Device?, devices: [Device]) {
        guard let adb, let phone, let answer else {
            source = nil
            thumbnails.source = nil
            previews.source = nil
            return empty(adb == nil ? .init(symbol: "wrench.and.screwdriver", title: "A part of Phone Mirror is missing", detail: "Download it again from phonemirror.in.")
                : devices.contains { $0.state == "unauthorized" }
                ? .init(symbol: "lock.iphone", title: "Allow this Mac on your phone", detail: "Unlock the phone, tap “Allow”, then click Refresh.")
                : .init(symbol: "iphone.slash", title: "No phone connected", detail: "Plug in the USB cable, or connect over Wi-Fi from the menu bar icon."))
        }
        source = PhoneSource(adb: adb, phone: phone)
        thumbnails.source = .init(adb: adb, serial: phone.serial)
        previews.source = source
        switch answer {
        case .photos(let found):
            guard found != photos || notice != nil || sections.isEmpty else { return } // nothing new
            photos = found
            arrange()
        case .noStorage:
            empty(.init(symbol: "lock.iphone", title: "The phone’s storage is locked",
                        detail: "After a restart, unlock your phone once. Then click Refresh."))
        case .failed(let why):
            empty(.init(symbol: "exclamationmark.triangle", title: "The photos couldn’t be read",
                        detail: "What happened: \(FileTransfers.reason(from: ProcessResult(exitCode: 1, stdout: "", stderr: why, timedOut: why.isEmpty)))."))
        }
    }

    private func empty(_ notice: Notice) {
        photos = []
        sections = []
        version += 1
        self.notice = notice
        choose([])
    }

    private var arranging: Task<Void, Never>?

    /// Puts the pictures in order away from the main thread: there can be tens of thousands.
    private func arrange() {
        arranging?.cancel()
        let photos = photos, filter = filter
        if photos.count < 500 { return place(PhotoFinder.days(photos, filter: filter)) }
        arranging = Task { [weak self] in
            let days = await Task.detached(priority: .userInitiated) { PhotoFinder.days(photos, filter: filter) }.value
            guard !Task.isCancelled, let self else { return }
            self.place(days)
        }
    }

    private func place(_ days: [PhoneGrid.Section]) {
        sections = days
        version += 1
        let nothing = filter.nothing
        notice = days.isEmpty ? .init(symbol: nothing.symbol, title: nothing.title, detail: nothing.detail) : nil
        if !selected.isEmpty {
            let left = Set(selected.map(\.id))
            choose(days.flatMap(\.entries).filter { left.contains($0.id) })
        }
    }

    // MARK: Doing something with them

    func choose(_ entries: [PhoneEntry]) {
        if selected != entries { selected = entries }
        previews.selectionChanged(to: entries)
    }

    func preview() { previews.toggle(selected) }

    func open(_ entry: PhoneEntry) {
        if selected != [entry] { choose([entry]) }
        if !previews.isOpen { previews.toggle([entry]) }
    }

    func promise(for entry: PhoneEntry) -> PromisedFile? {
        source.map { PromisedFile(item: entry.item, adb: $0.adb, serial: $0.serial, transfers: transfers) }
    }

    func saveSelectionToDownloads() {
        guard let source, let downloads, !selected.isEmpty else { return }
        transfers.save(selected.map(\.item), into: downloads, using: source.adb, serial: source.serial) { saved in
            if !saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(saved) }
        }
    }

    var canCopy: Bool { selected.count == 1 && source != nil }

    /// Puts one picture on the Mac's clipboard, as the original file's data.
    func copySelection() {
        guard canCopy, let source, let entry = selected.first else { return NSSound.beep() }
        resultLine = "Getting the picture…"
        failureDetails = nil
        previews.copies.fetch(entry, from: source) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .ready(let file):
                self.resultLine = PictureClipboard.put(file, on: self.pasteboard) ? "✓ Copied. Press ⌘V where you want it." : "⚠️ This kind of picture can’t be copied. Drag it instead."
                if self.resultLine?.hasPrefix("✓") == true { self.hasCopied = true }
            case .failed(let why): self.resultLine = "⚠️ The picture couldn’t be copied: \(why)"
            case .stopped:         self.resultLine = "Stopped. Nothing was copied."
            }
        }
    }

    func stop() {
        transfers.cancel()
        previews.stopLoading()
    }

    func showFailureDetails() {
        if let failureDetails { FriendlyError.showDetails(failureDetails) }
    }

    var menu: NSMenu? {
        guard !selected.isEmpty else { return nil }
        let menu = NSMenu()
        menu.addItem(ActionItem("Quick Look") { [weak self] in self?.preview() })
        if canCopy { menu.addItem(ActionItem("Copy Picture") { [weak self] in self?.copySelection() }) }
        menu.addItem(ActionItem("Save to Downloads") { [weak self] in self?.saveSelectionToDownloads() })
        return menu
    }

    /// Nothing is left behind and nothing goes on, except copies the person asked for.
    func windowClosed() {
        loading?.cancel()
        arranging?.cancel()
        previews.close()
        thumbnails.stop()
        photos = []
        sections = []
        version += 1
        selected = []
        notice = nil
        isLoading = false
        loadedAt = nil
        source = nil
        thumbnails.source = nil
        if !transfers.isBusy {
            resultLine = nil
            failureDetails = nil
        }
    }

    func quit() {
        transfers.cancel()
        windowClosed()
    }
}

/// Puts a picture on a clipboard: the file's own data (a JPEG stays a JPEG), and a TIFF for apps that only
/// know that. The TIFF is thirty times as big, so it is only made if an app really asks for it.
enum PictureClipboard {
    static func put(_ file: URL, on pasteboard: NSPasteboard) -> Bool {
        guard let data = try? Data(contentsOf: file), let source = PhoneThumbnail.safeSource(data),
              let type = CGImageSourceGetType(source) as String? else { return false }
        let item = NSPasteboardItem()
        guard item.setData(data, forType: .init(type)) else { return false }
        if type != UTType.tiff.identifier { item.setDataProvider(Maker(data), forTypes: [.tiff]) }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    /// Upright, and in full size.
    static func tiff(from data: Data) -> Data? {
        guard let source = PhoneThumbnail.safeSource(data),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), 12_000)] as CFDictionary) else { return nil }
        let tiff = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(tiff, UTType.tiff.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, picture, [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? tiff as Data : nil
    }

    private final class Maker: NSObject, NSPasteboardItemDataProvider {
        private let original: Data
        init(_ original: Data) { self.original = original }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            if let tiff = PictureClipboard.tiff(from: original) { item.setData(tiff, forType: type) }
        }
    }
}

// MARK: - The window

@MainActor
final class RecentPhotosWindow: NSObject, NSWindowDelegate {
    static let shared = RecentPhotosWindow()
    private var window: FilesWindow?

    func show() {
        if window == nil {
            let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
                                     styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Recent Photos"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: RecentPhotosView().environmentObject(RecentPhotos.shared))
            window.setContentSize(NSSize(width: 780, height: 560))
            window.center()
            window.delegate = self
            window.previewer = RecentPhotos.shared.previews
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) { RecentPhotos.shared.windowIsActive() }

    func windowWillClose(_ notification: Notification) {
        RecentPhotos.shared.windowClosed()
        guard RecentPhotos.shared.hasCopied else { return }
        RecentPhotos.shared.hasCopied = false
        AppState.shared.somethingWorked()
    }
}

struct RecentPhotosView: View {
    @EnvironmentObject private var photos: RecentPhotos

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            ZStack {
                PhoneGrid(look: .photos, sections: photos.sections, version: photos.version,
                          selected: Set(photos.selected.map(\.id)), thumbnails: photos.thumbnails, transfers: photos.transfers,
                          previews: photos.previews, actions: actions)
                if let notice = photos.notice {
                    WindowNotice(symbol: notice.symbol, title: notice.title, detail: notice.detail)
                } else if photos.isLoading, photos.sections.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Looking through your phone…").foregroundStyle(.secondary)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            PreviewBar(previews: photos.previews, copies: photos.previews.copies) { bottomBar }
        }
        .frame(minWidth: 770, minHeight: 380)
        .mirrorBackground()
    }

    private var actions: PhoneGrid.Actions {
        .init(select: { [photos] in photos.choose($0) }, open: { [photos] in photos.open($0) }, preview: { [photos] in photos.preview() },
              copy: photos.canCopy ? { [photos] in photos.copySelection() } : nil,
              promise: { [photos] in photos.promise(for: $0) }, menu: { [photos] in photos.menu })
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Picker("Show", selection: $photos.filter) {
                ForEach(PhotoFilter.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
            Spacer(minLength: 4)
            // The spinner takes the arrow's place, so nothing in the bar moves when the window looks again.
            Button { photos.reload() } label: {
                let isLooking = photos.isLoading && !photos.sections.isEmpty
                ToolbarIcon("arrow.clockwise").opacity(isLooking ? 0 : 1)
                    .overlay { if isLooking { ProgressView().controlSize(.mini) } }
            }
                .keyboardShortcut("r").accessibilityLabel("Refresh").help("Refresh (⌘R)")
            Button { photos.preview() } label: { ToolbarIcon("eye") }
                .disabled(photos.selected.isEmpty).accessibilityLabel("Quick Look").help("Look at it in full size (Space)")
            Button { photos.copySelection() } label: { ToolbarIcon("doc.on.doc") }
                .disabled(!photos.canCopy).accessibilityLabel("Copy picture")
                .help(photos.selected.count > 1 ? "Choose one picture to copy it" : "Copy the picture to the Mac’s clipboard (⌘C)")
            Button { photos.saveSelectionToDownloads() } label: { Label("Save to Downloads", systemImage: "arrow.down") }
                .disabled(photos.selected.isEmpty).help("Copy the chosen originals to Downloads on this Mac")
        }.padding(.horizontal, 14).frame(height: 54)
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            if let activity = photos.activity {
                ProgressView().controlSize(.small)
                Text(activity).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Stop") { photos.stop() }
            } else {
                if let result = photos.resultLine {
                    Text(result).lineLimit(2).truncationMode(.middle)
                    if photos.failureDetails != nil { Button("Details…") { photos.showFailureDetails() } }
                } else if !photos.selected.isEmpty {
                    Text("\(photos.selected.count) selected · \(ShareCard.size(photos.selected.reduce(0) { $0 + $1.file.size }))")
                } else if photos.notice == nil, !photos.sections.isEmpty {
                    Text("Drag pictures into Finder and most apps (save them first for a web browser). Space shows one in full size.").lineLimit(1)
                }
                Spacer(minLength: 8)
                if let source = photos.source {
                    Text("\(source.name) · \(source.phone.linkName)").lineLimit(1).truncationMode(.middle).frame(maxWidth: 260, alignment: .trailing)
                        .help("These pictures are on \(source.name)")
                    if photos.notice == nil { Text(photos.count == 1 ? "1 picture" : "\(photos.count) pictures").fixedSize() }
                }
            }
        }
    }
}
