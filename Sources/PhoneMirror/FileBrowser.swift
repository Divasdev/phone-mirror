import AppKit

/// What the "Phone Files" window shows: one folder of the phone's shared storage, plus
/// the copies that are running. Nothing is read from the phone unless the window is open.
@MainActor
final class FileBrowser: ObservableObject {
    static let shared = FileBrowser(defaults: .standard)

    enum Look: String { case list, icons }
    private enum Key {
        static let look = "filesLook", order = "filesOrder", ascending = "filesOrderAscending"
    }

    // MARK: Shown in the window

    @Published private(set) var folder = PhoneFolder.downloads
    @Published private(set) var files: [PhoneFile] = []
    @Published private(set) var notice: String?         // shown in the middle when there is no list
    @Published private(set) var isLoading = false
    @Published private(set) var phoneName = ""          // whose files these are
    @Published private(set) var linkLine = ""           // e.g. "USB cable"
    @Published private(set) var activity: String?       // a copy is running
    @Published private(set) var resultLine: String?     // how the last copy went
    /// Something was copied while the window was open.
    var hasCopied = false
    @Published private(set) var failureDetails: String? // for the "Details…" button
    @Published var selectedNames: Set<String> = []
    @Published var isDropTarget = false                 // files are being dragged over the window

    // MARK: Which files, and in what order

    /// The files on screen: `files`, searched, filtered and in order.
    @Published private(set) var rows: [PhoneFile] = []
    /// Goes up whenever `rows` changes.
    private(set) var version = 0
    @Published var search = "" { didSet { if search != oldValue { arrange() } } }
    @Published var category: FileCategory? { didSet { if category != oldValue { arrange() } } }
    @Published var look: Look { didSet { defaults?.set(look.rawValue, forKey: Key.look) } }
    @Published var order: FileOrder {
        didSet {
            guard order != oldValue else { return }
            defaults?.set(order.key.rawValue, forKey: Key.order)
            defaults?.set(order.ascending, forKey: Key.ascending)
            inOrder = nil
            arrange()
        }
    }
    /// `files` in order, before searching: typing a word then only has to look, not to sort.
    private var inOrder: [PhoneFile]?
    private let defaults: UserDefaults?
    let thumbnails = PhoneThumbnails()
    let previews: PhonePreviews

    // MARK: Tools

    let transfers = FileTransfers()

    /// Finds adb and the phone to use (the running mirror, otherwise USB first).
    /// It can be replaced, so the window can be tested without a real phone.
    var findPhone: @MainActor () async -> (adb: ADB?, devices: [Device], phone: Device?) = FileBrowser.phoneInUse

    static func phoneInUse() async -> (adb: ADB?, devices: [Device], phone: Device?) {
        guard let adb = AppState.shared.adb else { return (nil, [], nil) }
        let devices = await adb.devices()
        return (adb, devices, AppState.shared.pickDevice(from: devices))
    }

    private var adb: ADB?
    private var phone: Device?
    private var loadNumber = 0

    /// Without `defaults` (as in the tests) nothing is remembered.
    init(defaults: UserDefaults? = nil, previews: PhonePreviews? = nil) {
        self.defaults = defaults
        self.previews = previews ?? PhonePreviews()
        look = defaults?.string(forKey: Key.look).flatMap(Look.init) ?? .list
        let key = defaults?.string(forKey: Key.order).flatMap(FileOrder.Key.init) ?? .date
        order = FileOrder(key: key, ascending: defaults?.object(forKey: Key.ascending) as? Bool ?? key.startsAscending)
        transfers.onActivity = { [weak self] text in
            MainActor.assumeIsolated {
                self?.activity = text
                self?.resultLine = nil
                self?.failureDetails = nil
            }
        }
        transfers.onFinished = { [weak self] summary in
            MainActor.assumeIsolated { self?.finished(summary) }
        }
    }

    // MARK: Looking around

    var canGoUp: Bool { folder.parent != nil }
    var isConnected: Bool { phone != nil }

    func open(_ newFolder: PhoneFolder) {
        guard Validation.isSafePhonePath(newFolder.path) else { return }
        folder = newFolder
        setFiles([])
        notice = nil
        search = "" // it was about the folder that was left
        choose([])
        reload()
    }

    private func setFiles(_ new: [PhoneFile]) {
        guard new != files else { return }
        files = new
        inOrder = nil
        arrange()
    }

    private func arrange() {
        let ordered = inOrder ?? FileOrder.sorted(files, by: order)
        inOrder = ordered
        let words = search.trimmingCharacters(in: .whitespaces)
        // Folders stay visible when only photos (say) are wanted: they may be inside.
        let shown = ordered.filter { ($0.isFolder || category == nil || FileCategory.of($0) == category) && $0.matches(words) }
        version += 1
        rows = shown
        // What can't be seen can't be chosen: otherwise it would be saved along without anybody noticing.
        let visible = selectedNames.intersection(shown.map(\.name))
        if visible != selectedNames { choose(visible) }
    }

    /// Everything is there, but nothing fits what is being looked for.
    var nothingFound: Bool { rows.isEmpty && !files.isEmpty }

    func showEverything() {
        search = ""
        category = nil
    }

    // MARK: Choosing and looking at files

    func choose(_ names: Set<String>) {
        if selectedNames != names { selectedNames = names }
        previews.selectionChanged(to: selectedEntries)
    }

    /// In the order on screen.
    var selectedEntries: [PhoneEntry] {
        selectedNames.isEmpty ? [] : rows.filter { selectedNames.contains($0.name) }.map { PhoneEntry(folder: folder, file: $0) }
    }

    /// Space.
    func preview() { previews.toggle(selectedEntries) }

    /// Double-click or Return: into a folder, or a look at a file.
    func open(_ file: PhoneFile) {
        if file.isFolder { return open(folder.child(file.name)) }
        choose([file.name])
        if !previews.isOpen { previews.toggle([PhoneEntry(folder: folder, file: file)]) }
    }

    var menu: NSMenu? {
        let chosen = selectedEntries
        guard !chosen.isEmpty else { return nil }
        let menu = NSMenu()
        if chosen.count == 1, chosen[0].file.isFolder { menu.addItem(ActionItem("Open") { [weak self] in self?.open(chosen[0].file) }) }
        menu.addItem(ActionItem("Quick Look") { [weak self] in self?.preview() })
        menu.addItem(ActionItem("Save to Downloads") { [weak self] in self?.saveSelectionToDownloads() })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Get Info") { [weak self] in self?.showsInfo = true })
        return menu
    }

    /// The little window with a file's details.
    @Published var showsInfo = false

    /// The window has closed: small pictures and previews go, copies the person asked for carry on.
    func windowClosed() {
        previews.close()
        thumbnails.stop()
        showsInfo = false
    }

    func goUp() {
        if let parent = folder.parent { open(parent) }
    }

    /// Reads the current folder again.
    func reload() {
        loadNumber += 1
        let number = loadNumber
        let folder = folder
        isLoading = true
        // Never accept a drop against the previous device while resolving a new one.
        phone = nil
        Task {
            let found = await findPhone()
            var listing: FolderListing?
            if let adb = found.adb, let phone = found.phone {
                listing = await adb.list(folder, serial: phone.serial)
            }
            guard number == loadNumber else { return } // a newer reload has taken over
            isLoading = false
            adb = found.adb
            phone = found.phone
            let source = found.adb.flatMap { adb in found.phone.map { PhoneSource(adb: adb, phone: $0) } }
            thumbnails.source = source.map { .init(adb: $0.adb, serial: $0.serial) }
            previews.source = source
            show(listing, devices: found.devices)
        }
    }

    private func show(_ listing: FolderListing?, devices: [Device]) {
        guard adb != nil else { return showNotice("A part of Phone Mirror is missing.\nDownload it again from phonemirror.in.") }
        guard let phone else {
            linkLine = ""
            phoneName = ""
            if devices.contains(where: { $0.state == "unauthorized" }) {
                return showNotice("Allow this Mac on your phone\nUnlock the phone, tap “Allow”, then click Refresh.")
            }
            return showNotice("No phone connected\nPlug in the USB cable, or connect over Wi-Fi from the menu bar icon. Then click Refresh.")
        }
        phoneName = phone.shownName
        linkLine = phone.connection == .usb ? "USB cable"
                                            : "Wi-Fi – slower; use the cable for big files"

        switch listing {
        case .files(let all, let folderSeen):
            setFiles(all.filter(\.isListed))
            if !files.isEmpty {
                notice = nil
            } else if folderSeen {
                notice = "This folder is empty.\nDrag files here to copy them to your phone."
            } else {
                notice = "Nothing to show here.\nThis folder is empty, or it isn’t on your phone."
            }
        case .failed(let details):
            showNotice("Couldn’t read this folder.\n" + (details.split(separator: "\n").last.map(String.init) ?? ""))
        case nil:
            showNotice("Couldn’t read this folder.")
        }
    }

    private func showNotice(_ text: String) {
        setFiles([])
        notice = text
    }

    // MARK: Mac → phone

    /// Copies Mac files or folders to the phone: into `target`, or the folder on screen.
    func send(_ urls: [URL], to target: PhoneFolder? = nil) {
        let urls = urls.filter(\.isFileURL)
        guard !urls.isEmpty else { return }
        guard let adb, let phone else {
            resultLine = "Connect your phone first, then drop the files again."
            return
        }
        transfers.send(urls, into: target ?? folder, using: adb, serial: phone.serial)
    }

    /// The "Send Files…" button: pick files instead of dragging them.
    func chooseFilesToSend(from window: NSWindow?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        let destination = phone?.serial
        panel.prompt = "Send to Phone"
        panel.message = "Choose what to copy to “\(folder.title)” on your phone"
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let self else { return }
            guard self.phone?.serial == destination else {
                self.resultLine = "The connection changed. Choose your files again."
                return
            }
            self.send(panel.urls)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { panel.begin(completionHandler: done) }
    }

    // MARK: Phone → Mac

    /// What a dragged row needs to copy itself to wherever it is dropped.
    func promise(for file: PhoneFile) -> PromisedFile? {
        guard let adb, let phone, file.isListed else { return nil }
        return PromisedFile(item: PhoneEntry(folder: folder, file: file).item, adb: adb, serial: phone.serial, transfers: transfers)
    }

    /// The "Save to Downloads" button: copies the selected rows to the Mac's Downloads
    /// folder and shows them in Finder.
    func saveSelectionToDownloads() {
        let chosen = selectedEntries.map(\.item)
        guard !chosen.isEmpty, let adb, let phone,
              let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        transfers.save(chosen, into: downloads, using: adb, serial: phone.serial) { saved in
            if !saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(saved) }
        }
    }

    // MARK: Progress

    func cancelTransfers() {
        transfers.cancel()
    }

    func showFailureDetails() {
        if let failureDetails { FriendlyError.showDetails(failureDetails) }
    }

    private func finished(_ summary: FileTransfers.Summary) {
        activity = nil
        failureDetails = summary.failures.isEmpty ? nil : summary.failures.joined(separator: "\n")
        resultLine = Self.resultText(for: summary)
        if summary.copied > 0, summary.failures.isEmpty { hasCopied = true }
        if summary.changedPhone { reload() } // show what just arrived
    }

    static func resultText(for summary: FileTransfers.Summary) -> String {
        let copied = summary.copied == 1 ? "1 item" : "\(summary.copied) items"
        if summary.cancelled {
            return summary.copied > 0 ? "Stopped. \(copied) copied before that." : "Stopped. Nothing was copied."
        }
        if summary.failures.isEmpty { return "✓ Copied \(copied)" }

        let failed = summary.failures.count
        if summary.copied > 0 { return "Copied \(copied), but \(failed) couldn’t be copied" }
        // One problem: say what it was. Several: the "Details…" button lists them.
        return failed == 1 ? "⚠️ \(summary.failures[0])" : "⚠️ \(failed) items couldn’t be copied"
    }
}

/// Travels with a dragged row: everything needed to copy that file to the Mac once it
/// is dropped somewhere.
struct PromisedFile {
    let item: PhoneItem
    let adb: ADB
    let serial: String
    let transfers: FileTransfers
}
