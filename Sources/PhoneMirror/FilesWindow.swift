import Quartz
import SwiftUI
import UniformTypeIdentifiers

/// Opens the "Phone Files" window. It is created the first time it is needed.
@MainActor
final class FilesWindowController: NSObject, NSWindowDelegate {
    static let shared = FilesWindowController()
    private var window: NSWindow?

    func refreshIfVisible() {
        if window?.isVisible == true { FileBrowser.shared.reload() }
    }

    func show() {
        if window == nil {
            let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 490),
                                     styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                     backing: .buffered, defer: false)
            window.title = "Phone Files"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(
                rootView: FilesView().environmentObject(FileBrowser.shared))
            window.setContentSize(NSSize(width: 820, height: 490))
            window.center()
            window.delegate = self
            window.previewer = FileBrowser.shared.previews
            self.window = window
        }
        NSApp.activate()
        if window?.isKeyWindow == true { FileBrowser.shared.reload() }
        window?.makeKeyAndOrderFront(nil)
    }

    /// Coming back to the window (say, after taking a screenshot on the phone) reads the
    /// folder again, so the newest files are there.
    func windowDidBecomeKey(_ notification: Notification) {
        FileBrowser.shared.reload()
    }

    func windowWillClose(_ notification: Notification) {
        FileBrowser.shared.windowClosed()
        guard FileBrowser.shared.hasCopied else { return }
        FileBrowser.shared.hasCopied = false
        AppState.shared.somethingWorked()
    }
}

/// The app has no menu bar of its own, so ⌘W is handled here, and so are the usual editing keys when nobody
/// else takes them. A window with files on the phone also lends itself to Quick Look.
final class FilesWindow: NSWindow {
    var previewer: PhonePreviews?
    /// Command-V while no text is being edited. False: nothing on the clipboard was of use.
    var paste: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let held = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers
        if held == .command, key == "w" {
            performClose(nil)
            return true
        }
        if super.performKeyEquivalent(with: event) { return true }
        guard held == .command, isKeyWindow else { return false }
        switch key {
        case "a": return NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: nil)
        case "c": return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        case "v":
            if let paste, !(firstResponder is NSText) { return paste() }
            return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
        case "x": return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
        case "z": return NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
        default:  return false
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { previewer != nil }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { previewer?.began(panel) }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { previewer?.ended() }
}

/// The window's contents: where you are, the file list, and the copy status.
struct FilesView: View {
    @EnvironmentObject private var browser: FileBrowser

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                topBar
                Divider()
                ZStack {
                    if browser.look == .list { FileTable(browser: browser) } else { icons }
                    if let message = browser.notice {
                        let lines = message.split(separator: "\n", maxSplits: 1).map(String.init)
                        WindowNotice(symbol: browser.isConnected ? "folder" : "iphone.slash", title: lines.first ?? "",
                                     detail: lines.count > 1 ? lines[1] : "")
                    } else if browser.isLoading && browser.files.isEmpty {
                        ProgressView()
                    } else if browser.nothingFound {
                        VStack(spacing: 4) {
                            WindowNotice(symbol: "magnifyingglass", title: "Nothing found",
                                         detail: browser.search.isEmpty ? "There are no \((browser.category ?? .other).rawValue.lowercased()) in this folder."
                                                                        : "No name in this folder contains “\(browser.search)”.")
                            Button("Show Everything") { browser.showEverything() }
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                PreviewBar(previews: browser.previews, copies: browser.previews.copies) { bottomBar }
            }
            .overlay {
                if browser.isDropTarget {
                    Rectangle().strokeBorder(Color.accentColor, lineWidth: 3).allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $browser.isDropTarget, perform: receive)
        }
        .frame(minWidth: 760, minHeight: 372)
        .mirrorBackground()
    }

    private var icons: some View {
        PhoneGrid(look: .icons, sections: [.init(title: "", entries: browser.rows.map { PhoneEntry(folder: browser.folder, file: $0) })],
                  version: browser.version, selected: Set(browser.selectedEntries.map(\.id)), thumbnails: browser.thumbnails,
                  transfers: browser.transfers, previews: browser.previews, actions: .init(
                    select: { [browser] in browser.choose(Set($0.map(\.file.name))) },
                    open: { [browser] in browser.open($0.file) },
                    preview: { [browser] in browser.preview() },
                    promise: { [browser] in browser.promise(for: $0.file) },
                    drop: { [browser] urls, onto in browser.send(urls, to: onto.map { browser.folder.child($0.file.name) }) },
                    canDrop: { [browser] in browser.isConnected },
                    isTargeted: { [browser] over in if browser.isDropTarget != over { browser.isDropTarget = over } },
                    menu: { [browser] in browser.menu }))
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("On your phone").font(.callout.weight(.semibold))
                .foregroundStyle(.secondary).padding(.leading, 9).padding(.bottom, 6)
            ForEach(PhoneFolder.places, id: \.title) { place in
                let selected = browser.folder == place.folder
                Button { browser.open(place.folder) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: symbol(for: place.folder)).frame(width: 17).foregroundStyle(.blue)
                        Text(place.title).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 9).frame(height: 32)
                    .background(.blue.opacity(selected ? 0.15 : 0), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(ControlPress())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
            if !browser.linkLine.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(browser.phoneName).font(.callout.weight(.semibold)).lineLimit(2).truncationMode(.middle)
                    Text(browser.linkLine).font(.callout).foregroundStyle(.secondary)
                }.padding(.horizontal, 9).accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 17).padding(.horizontal, 10).frame(width: 168)
    }

    private func symbol(for folder: PhoneFolder) -> String {
        switch folder.title {
        case "Download": return "arrow.down.circle"
        case "Camera": return "camera"
        case "Screenshots": return "viewfinder"
        case "Pictures": return "photo"
        case "Movies": return "film"
        case "Documents": return "doc"
        default: return "internaldrive"
        }
    }

    private var topBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { browser.goUp() } label: { ToolbarIcon("chevron.up") }
                    .disabled(!browser.canGoUp)
                    .accessibilityLabel("Parent folder").help("Go up one folder")
                Text(browser.folder.breadcrumb)
                    .font(.headline).lineLimit(1).truncationMode(.head)
                    .help(browser.folder.breadcrumb)
                Spacer(minLength: 0)
                Button { browser.reload() } label: { ToolbarIcon("arrow.clockwise") }
                    .keyboardShortcut("r").accessibilityLabel("Refresh").help("Refresh (⌘R)")
                Button { browser.chooseFilesToSend(from: NSApp.keyWindow) } label: {
                    Label("Send Files…", systemImage: "arrow.up")
                }.disabled(!browser.isConnected)
                Button { browser.saveSelectionToDownloads() } label: {
                    Label("Save to Downloads", systemImage: "arrow.down")
                }
                .disabled(browser.selectedNames.isEmpty)
                .help("Copy selected files to Downloads on this Mac")
            }.frame(height: 48)
            HStack(spacing: 10) {
                Picker("View", selection: $browser.look) {
                    Image(systemName: "list.bullet").accessibilityLabel("List").tag(FileBrowser.Look.list)
                    Image(systemName: "square.grid.2x2").accessibilityLabel("Icons").tag(FileBrowser.Look.icons)
                }.pickerStyle(.segmented).labelsHidden().fixedSize().help("Show the files as a list or as icons")
                Menu {
                    ForEach(FileOrder.Key.allCases) { key in
                        Toggle(key.title, isOn: Binding(get: { browser.order.key == key },
                                                        set: { _ in browser.order = FileOrder(key: key, ascending: key.startsAscending) }))
                    }
                    Divider()
                    Toggle("Ascending", isOn: Binding(get: { browser.order.ascending }, set: { _ in browser.order.ascending = true }))
                    Toggle("Descending", isOn: Binding(get: { !browser.order.ascending }, set: { _ in browser.order.ascending = false }))
                } label: {
                    Label(browser.order.key.title, systemImage: browser.order.ascending ? "arrow.up" : "arrow.down")
                }.fixedSize().accessibilityLabel("Sort by \(browser.order.key.title), \(browser.order.ascending ? "ascending" : "descending")").help("Sort the files")
                Picker("Kind", selection: $browser.category) {
                    Text("All Kinds").tag(FileCategory?.none)
                    Divider()
                    ForEach(FileCategory.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag(Optional($0)) }
                }.labelsHidden().fixedSize().help("Show only one kind of file")
                Spacer(minLength: 0)
                Button { browser.preview() } label: { ToolbarIcon("eye") }
                    .disabled(browser.selectedNames.isEmpty).accessibilityLabel("Quick Look").help("Quick Look (Space)")
                Button { browser.showsInfo.toggle() } label: { ToolbarIcon("info.circle") }
                    .keyboardShortcut("i").disabled(browser.selectedNames.isEmpty)
                    .accessibilityLabel("Get info").help("Get Info (⌘I)")
                    .popover(isPresented: $browser.showsInfo, arrowEdge: .bottom) { FileInfo(entries: browser.selectedEntries, phone: browser.phoneName) }
                SearchField(text: $browser.search).frame(minWidth: 110, idealWidth: 190, maxWidth: 190)
            }.frame(height: 30).padding(.bottom, 10)
        }.padding(.horizontal, 14)
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            if let activity = browser.activity {
                ProgressView().controlSize(.small)
                Text(activity).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Stop") { browser.cancelTransfers() }
            } else {
                if let result = browser.resultLine {
                    Text(result).lineLimit(2).truncationMode(.middle)
                    if browser.failureDetails != nil {
                        Button("Details…") { browser.showFailureDetails() }
                    }
                } else if !browser.selectedNames.isEmpty {
                    Text("\(browser.selectedNames.count) selected")
                } else if browser.notice == nil {
                    Text("Drag files in to send or out to save on your Mac.")
                }
                Spacer()
                if browser.notice == nil {
                    Text(browser.rows.count < browser.files.count ? "\(browser.rows.count) of \(browser.files.count) items"
                         : browser.files.count == 1 ? "1 item" : "\(browser.files.count) items").fixedSize()
                }
            }
        }
    }

    /// Files dropped on the window: collect their locations, then copy them to the
    /// folder that is on screen.
    private func receive(_ providers: [NSItemProvider]) -> Bool {
        let wanted = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !wanted.isEmpty else { return false }

        let browser = browser
        let collected = DroppedURLs()
        let allLoaded = DispatchGroup()
        for provider in wanted {
            allLoaded.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { collected.add(url) }
                allLoaded.leave()
            }
        }
        allLoaded.notify(queue: .main) {
            MainActor.assumeIsolated { browser.send(collected.all) }
        }
        return true
    }
}

/// Collects dropped file locations, which arrive on background threads.
private final class DroppedURLs: @unchecked Sendable {
    private var urls: [URL] = []
    private let lock = NSLock()
    func add(_ url: URL) { lock.lock(); urls.append(url); lock.unlock() }
    var all: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
}

/// What is known about the chosen files.
struct FileInfo: View {
    let entries: [PhoneEntry]
    let phone: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if entries.count == 1, let entry = entries.first {
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(for: entry.file.type)).resizable().frame(width: 36, height: 36).accessibilityHidden(true)
                    Text(entry.file.name).font(.headline).lineLimit(4).textSelection(.enabled)
                }
                Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 7) {
                    row("Kind", PhoneFile.kindName(entry.file))
                    if !entry.file.isFolder { row("Size", "\(ShareCard.size(entry.file.size)) (\(entry.file.size.formatted()) bytes)") }
                    row("Modified", entry.file.modified.formatted(date: .long, time: .shortened))
                    row("Where", (phone.isEmpty ? "" : phone + " › ") + entry.folder.breadcrumb)
                }
            } else {
                let files = entries.filter { !$0.file.isFolder }, folders = entries.count - files.count
                Text("\(entries.count) items").font(.headline)
                Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 7) {
                    if !files.isEmpty { row("Files", "\(files.count), together \(ShareCard.size(files.reduce(0) { $0 + $1.file.size }))") }
                    if folders > 0 { row("Folders", "\(folders) (what is in them isn’t counted)") }
                }
            }
        }.padding(16).frame(width: 330, alignment: .leading)
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The Mac's own search field, with ⌘F.
struct SearchField: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = Field()
        field.placeholderString = "Search this folder"
        field.sendsSearchStringImmediately = true
        field.target = context.coordinator
        field.action = #selector(Coordinator.typed(_:))
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.toolTip = "Search the names in this folder (⌘F)"
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: SearchField
        init(_ parent: SearchField) { self.parent = parent }
        @objc func typed(_ field: NSSearchField) { parent.text = field.stringValue }
    }

    private final class Field: NSSearchField {
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command, event.charactersIgnoringModifiers == "f" {
                window?.makeFirstResponder(self)
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
    }
}

// MARK: - The file list

/// The file list is an AppKit table (inside the SwiftUI window), because AppKit can
/// "promise" a file: a dragged row is only copied from the phone once it is dropped.
struct FileTable: NSViewRepresentable {
    @ObservedObject var browser: FileBrowser

    func makeCoordinator() -> Coordinator {
        Coordinator(browser: browser)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let table = FileListView()
        table.browser = browser
        table.style = .fullWidth
        table.rowHeight = 30
        table.usesAlternatingRowBackgroundColors = false
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle

        // The name takes what the others leave. It starts narrow, because AppKit widens it by itself but doesn't
        // make it narrower: the last column would lie beyond the window's edge.
        table.addTableColumn(Self.column(.name, width: 150, minWidth: 150))
        table.addTableColumn(Self.column(.date, width: 160, minWidth: 120))
        table.addTableColumn(Self.column(.size, width: 80, minWidth: 66))
        table.addTableColumn(Self.column(.kind, width: 110, minWidth: 70))
        table.sortDescriptors = [NSSortDescriptor(key: browser.order.key.rawValue, ascending: browser.order.ascending)]

        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.openClickedRow)
        table.setAccessibilityLabel("Files on the phone")

        // Dragging in: files from Finder. Dragging out: copies only, to other apps only.
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([], forLocal: true)

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        context.coordinator.table = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.show(browser.rows, in: browser.folder)
    }

    private static func column(_ key: FileOrder.Key, width: CGFloat, minWidth: CGFloat) -> NSTableColumn {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key.rawValue))
        column.title = key.title
        column.width = width
        column.minWidth = minWidth
        column.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: key.startsAscending)
        return column
    }

    /// Feeds the table, and handles double-clicks, sorting and drag and drop.
    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, PreviewList {
        private let browser: FileBrowser
        private let writer: PromiseWriter
        weak var table: NSTableView?

        private var folder = PhoneFolder()
        private var rows: [PhoneFile] = []       // in the order on screen
        private var icons: [String: NSImage] = [:]

        init(browser: FileBrowser) {
            self.browser = browser
            self.writer = PromiseWriter(transfers: browser.transfers)
        }

        // MARK: Rows

        /// Called on every window update; only does work when something really changed.
        func show(_ files: [PhoneFile], in newFolder: PhoneFolder) {
            if browser.previews.list !== self { browser.previews.list = self }
            guard let table else { return }
            // The order can also be chosen in the bar above the list.
            let order = NSSortDescriptor(key: browser.order.key.rawValue, ascending: browser.order.ascending)
            if table.sortDescriptors.first != order { table.sortDescriptors = [order] }
            if files != rows || newFolder != folder {
                rows = files
                folder = newFolder
                table.reloadData()
            }
            let keep = IndexSet(rows.indices.filter { browser.selectedNames.contains(rows[$0].name) })
            if table.selectedRowIndexes != keep { table.selectRowIndexes(keep, byExtendingSelection: false) }
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        /// A click on a column's title.
        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let order = tableView.sortDescriptors.first, let key = order.key.flatMap(FileOrder.Key.init) else { return }
            let wanted = FileOrder(key: key, ascending: order.ascending)
            DispatchQueue.main.async { [browser] in if browser.order != wanted { browser.order = wanted } }
        }

        // MARK: Cells

        private static let sizeText: ByteCountFormatter = {
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            return formatter
        }()

        private static let dateText: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            formatter.doesRelativeDateFormatting = true // "Today at 9:41 AM"
            return formatter
        }()

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let id = tableColumn?.identifier, rows.indices.contains(row) else { return nil }
            let file = rows[row]
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? Self.makeCell(id)

            switch id.rawValue {
            case "name":
                cell.textField?.stringValue = file.name
                cell.imageView?.image = icon(for: file)
            case "size":
                cell.textField?.stringValue = file.isFolder ? "—" : Self.sizeText.string(fromByteCount: file.size)
            case "kind":
                cell.textField?.stringValue = PhoneFile.kindName(file)
            default:
                cell.textField?.stringValue = Self.dateText.string(from: file.modified)
            }
            return cell
        }

        private static func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = id

            let text = NSTextField(labelWithString: "")
            text.translatesAutoresizingMaskIntoConstraints = false
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            cell.addSubview(text)
            cell.textField = text

            var textStart = cell.leadingAnchor
            if id.rawValue == "name" {
                text.lineBreakMode = .byTruncatingMiddle
                let image = NSImageView()
                image.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(image)
                cell.imageView = image
                NSLayoutConstraint.activate([
                    image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    image.widthAnchor.constraint(equalToConstant: 18),
                    image.heightAnchor.constraint(equalToConstant: 18),
                ])
                textStart = image.trailingAnchor
            } else {
                text.lineBreakMode = .byTruncatingTail
                text.textColor = .secondaryLabelColor
                if id.rawValue == "size" { text.alignment = .right }
            }
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: textStart, constant: id.rawValue == "name" ? 6 : 2),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }

        /// The Mac's own icon for this kind of file (one per file ending, remembered).
        private func icon(for file: PhoneFile) -> NSImage {
            let ending = file.isFolder ? "/" : (file.name as NSString).pathExtension.lowercased()
            if let known = icons[ending] { return known }
            let image = NSWorkspace.shared.icon(for: file.type)
            icons[ending] = image
            return image
        }

        /// Lets you type the first letters of a name to jump to it.
        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            rows.indices.contains(row) ? rows[row].name : nil
        }

        // MARK: Selection and double-click

        private func selectedNames(in tableView: NSTableView) -> Set<String> {
            Set(tableView.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].name : nil })
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table else { return }
            let names = selectedNames(in: table)
            // A moment later, because this can also fire while the window is being updated.
            DispatchQueue.main.async { [browser] in
                if browser.selectedNames != names { browser.choose(names) }
            }
        }

        /// Double-click a folder to look inside, a file to look at it.
        @objc func openClickedRow() {
            guard let row = table?.clickedRow, rows.indices.contains(row) else { return }
            browser.open(rows[row])
        }

        // MARK: Quick Look

        func previewFrame(for entry: PhoneEntry) -> NSRect? {
            guard let table, let window = table.window, entry.folder == folder, let row = rows.firstIndex(of: entry.file),
                  table.rows(in: table.visibleRect).contains(row) else { return nil }
            let cell = table.frameOfCell(atColumn: 0, row: row)
            return window.convertToScreen(table.convert(NSRect(x: cell.minX, y: cell.minY, width: 26, height: cell.height), to: nil))
        }

        func previewKey(_ event: NSEvent) { table?.keyDown(with: event) }

        // MARK: Dragging out (phone → Mac)

        /// Each dragged row carries a promise; the copy starts when it is dropped.
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard rows.indices.contains(row), let promised = browser.promise(for: rows[row]) else { return nil }
            let provider = NSFilePromiseProvider(fileType: rows[row].type.identifier, delegate: writer)
            provider.userInfo = promised
            return provider
        }

        // MARK: Dragging in (Mac → phone)

        private static let fileURLsOnly: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]

        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
            // Rows of this list can't be dropped back onto it.
            if (info.draggingSource as AnyObject?) === tableView { return [] }
            guard browser.isConnected,
                  info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: Self.fileURLsOnly) else { return [] }

            // On a folder: copy into that folder. Anywhere else: into the folder on screen.
            let ontoFolder = dropOperation == .on && rows.indices.contains(row) && rows[row].isFolder
            if !ontoFolder { tableView.setDropRow(-1, dropOperation: .on) }
            return .copy
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                       dropOperation: NSTableView.DropOperation) -> Bool {
            let dropped = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: Self.fileURLsOnly)
            guard let urls = dropped as? [URL], !urls.isEmpty else { return false }
            let ontoFolder = dropOperation == .on && rows.indices.contains(row) && rows[row].isFolder
            browser.send(urls, to: ontoFolder ? folder.child(rows[row].name) : folder)
            return true
        }
    }
}

/// The table, with Space for Quick Look, Return to open, and a menu for a right-click.
final class FileListView: NSTableView {
    weak var browser: FileBrowser?

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty, let browser else { return super.keyDown(with: event) }
        switch event.charactersIgnoringModifiers {
        case " ": browser.preview()
        case "\r", "\u{3}":
            let chosen = browser.selectedEntries
            if chosen.count == 1 { browser.open(chosen[0].file) }
        default: super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let browser, browser.rows.indices.contains(row) else { return nil }
        if !selectedRowIndexes.contains(row) {
            selectRowIndexes([row], byExtendingSelection: false)
            browser.choose([browser.rows[row].name])
        }
        return browser.menu
    }
}

/// Fulfils the promise made for a dragged row: when it is dropped (in Finder, on the
/// Desktop, in another app), the file is copied from the phone to that place.
/// AppKit calls it on a background queue, so nothing here touches the window.
final class PromiseWriter: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    private let transfers: FileTransfers

    init(transfers: FileTransfers) {
        self.transfers = transfers
    }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider,
                                         fileNameForType fileType: String) -> String {
        (filePromiseProvider.userInfo as? PromisedFile)?.item.name ?? "Phone file"
    }

    /// Copies wait their turn on the same queue as every other copy.
    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        transfers.queue
    }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                                         completionHandler: @escaping (Error?) -> Void) {
        guard let promised = filePromiseProvider.userInfo as? PromisedFile else {
            return completionHandler(CocoaError(.fileNoSuchFile))
        }
        completionHandler(promised.transfers.writePromised(promised.item, to: url,
                                                           using: promised.adb, serial: promised.serial))
    }
}
