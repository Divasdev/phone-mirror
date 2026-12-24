import SwiftUI

/// A grid of files on the phone, used by Recent Photos and by the icons in Phone Files.
///
/// It is AppKit's collection view, for the same reason the list in Phone Files is an AppKit table: a dragged
/// file can be "promised" and is only copied from the phone once it is dropped. It also only makes cells for
/// what is on screen, so a camera folder with ten thousand photos opens as quickly as one with ten, and a
/// small picture is only asked for while its cell can be seen.
struct PhoneGrid: NSViewRepresentable {
    struct Section: Equatable {
        /// e.g. "Today". Empty: no heading.
        var title: String
        var entries: [PhoneEntry]
    }

    enum Look { case photos, icons }

    /// What the grid tells the window about.
    struct Actions {
        var select: ([PhoneEntry]) -> Void = { _ in }
        /// Double-click or Return.
        var open: (PhoneEntry) -> Void = { _ in }
        /// Space.
        var preview: () -> Void = {}
        /// Command-C. nil: nothing to copy.
        var copy: (() -> Void)?
        var promise: (PhoneEntry) -> PromisedFile? = { _ in nil }
        /// Files from Finder: into this folder, or nil for the one on screen. nil: nothing can be dropped.
        var drop: (([URL], PhoneEntry?) -> Void)?
        var canDrop: () -> Bool = { false }
        var isTargeted: (Bool) -> Void = { _ in }
        /// The menu of a right-click.
        var menu: () -> NSMenu? = { nil }
    }

    let look: Look
    let sections: [Section]
    /// Goes up whenever `sections` changes, so that thousands of files needn't be compared.
    let version: Int
    let selected: Set<String>
    let thumbnails: PhoneThumbnails
    let transfers: FileTransfers
    let previews: PhonePreviews
    let actions: Actions

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let grid = GridView()
        let layout = GridLayout()
        layout.isForPhotos = look == .photos
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.allowsEmptySelection = true
        grid.backgroundColors = [.clear]
        grid.register(PhoneGridCell.self, forItemWithIdentifier: PhoneGridCell.id)
        grid.register(GridHeading.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: GridHeading.id)
        grid.dataSource = context.coordinator
        grid.delegate = context.coordinator
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.setDraggingSourceOperationMask([], forLocal: true)
        grid.registerForDraggedTypes([.fileURL])
        grid.coordinator = context.coordinator
        grid.setAccessibilityLabel(look == .photos ? "Photos on the phone" : "Files on the phone")

        let scroll = NSScrollView()
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        context.coordinator.grid = grid
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(self)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.grid?.visibleItems().forEach { ($0 as? PhoneGridCell)?.cell.leave() }
    }

    // MARK: -

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate, PreviewList {
        private(set) var parent: PhoneGrid
        private let writer: PromiseWriter
        weak var grid: GridView?
        private var shown = Int.min
        private var places: [String: IndexPath] = [:]

        init(_ parent: PhoneGrid) {
            self.parent = parent
            writer = PromiseWriter(transfers: parent.transfers)
        }

        func update(_ parent: PhoneGrid) {
            self.parent = parent
            if parent.previews.list !== self { parent.previews.list = self }
            guard let grid else { return }
            if parent.version != shown {
                shown = parent.version
                places = [:]
                for (section, part) in parent.sections.enumerated() {
                    for (index, entry) in part.entries.enumerated() { places[entry.id] = IndexPath(item: index, section: section) }
                }
                grid.reloadData()
            }
            let wanted = Set(parent.selected.compactMap { places[$0] })
            if grid.selectionIndexPaths != wanted { grid.selectionIndexPaths = wanted }
        }

        func entry(at place: IndexPath) -> PhoneEntry? {
            guard parent.sections.indices.contains(place.section), parent.sections[place.section].entries.indices.contains(place.item) else { return nil }
            return parent.sections[place.section].entries[place.item]
        }

        // MARK: Cells

        func numberOfSections(in collectionView: NSCollectionView) -> Int { parent.sections.count }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            parent.sections[section].entries.count
        }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: PhoneGridCell.id, for: indexPath)
            if let item = item as? PhoneGridCell, let entry = entry(at: indexPath) {
                item.cell.show(entry, look: parent.look, thumbnails: parent.thumbnails)
            }
            return item
        }

        func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                            at indexPath: IndexPath) -> NSView {
            let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: GridHeading.id, for: indexPath)
            if let heading = view as? GridHeading, parent.sections.indices.contains(indexPath.section) {
                let section = parent.sections[indexPath.section]
                heading.show(section.title, count: section.entries.count)
            }
            return view
        }

        func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
            (item as? PhoneGridCell)?.cell.leave()
        }

        func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
            (item as? PhoneGridCell)?.cell.arrive()
        }

        // MARK: Choosing

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { report() }
        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { report() }

        private func report() {
            guard let grid else { return }
            let chosen = grid.selectionIndexPaths.sorted().compactMap(entry(at:))
            // A moment later, because this can also happen while the window is being updated.
            DispatchQueue.main.async { [self] in parent.actions.select(chosen) }
        }

        // MARK: Dragging out

        func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool { true }

        func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
            guard let entry = entry(at: indexPath), let promised = parent.actions.promise(entry) else { return nil }
            let provider = NSFilePromiseProvider(fileType: entry.file.type.identifier, delegate: writer)
            provider.userInfo = promised
            return provider
        }

        // MARK: Quick Look

        func previewFrame(for entry: PhoneEntry) -> NSRect? {
            guard let grid, let window = grid.window, let place = places[entry.id], let item = grid.item(at: place) else { return nil }
            let frame = item.view.convert(item.view.bounds, to: nil)
            guard grid.enclosingScrollView?.convert(grid.enclosingScrollView?.bounds ?? .zero, to: nil).intersects(frame) == true else { return nil }
            return window.convertToScreen(frame)
        }

        func previewKey(_ event: NSEvent) { grid?.keyDown(with: event) }
    }
}

/// The collection view itself: the keys, the right-click, and files dropped from Finder.
final class GridView: NSCollectionView {
    weak var coordinator: PhoneGrid.Coordinator?
    private weak var target: GridCell?

    /// A new width means new picture sizes. The layout only moves the pictures by itself and keeps their old size.
    override func setFrameSize(_ size: NSSize) {
        let isNewWidth = size.width != frame.width
        super.setFrameSize(size)
        if isNewWidth { collectionViewLayout?.invalidateLayout() }
    }

    private var actions: PhoneGrid.Actions? { coordinator?.parent.actions }

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        switch event.charactersIgnoringModifiers {
        case " " where plain: actions?.preview()
        case "\r" where plain, "\u{3}" where plain:
            if selectionIndexPaths.count == 1, let place = selectionIndexPaths.first, let entry = coordinator?.entry(at: place) { actions?.open(entry) }
        default:
            // Arrow keys do nothing useful while nothing is chosen: begin at the top.
            if plain, selectionIndexPaths.isEmpty, (123...126).contains(event.keyCode), let first = coordinator?.entry(at: IndexPath(item: 0, section: 0)) {
                selectionIndexPaths = [IndexPath(item: 0, section: 0)]
                scrollToItems(at: selectionIndexPaths, scrollPosition: .nearestHorizontalEdge)
                actions?.select([first])
            } else {
                super.keyDown(with: event)
            }
        }
    }

    @objc func copy(_ sender: Any?) {
        if let copy = actions?.copy { copy() } else { NSSound.beep() }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
        if event.clickCount == 2, let place = indexPathForItem(at: convert(event.locationInWindow, from: nil)),
           let entry = coordinator?.entry(at: place) {
            actions?.open(entry)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let place = indexPathForItem(at: convert(event.locationInWindow, from: nil)), let entry = coordinator?.entry(at: place) else { return nil }
        if !selectionIndexPaths.contains(place) {
            selectionIndexPaths = [place]
            actions?.select([entry])
        }
        return actions?.menu()
    }

    // MARK: Files from Finder

    private static let filesOnly: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]

    private func consider(_ info: NSDraggingInfo) -> NSDragOperation {
        guard let actions, actions.drop != nil, actions.canDrop(), (info.draggingSource as AnyObject?) !== self,
              info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: Self.filesOnly) else { return [] }
        let place = indexPathForItem(at: convert(info.draggingLocation, from: nil))
        let entry = place.flatMap { coordinator?.entry(at: $0) }
        aim(at: entry?.file.isFolder == true ? place.flatMap { (item(at: $0) as? PhoneGridCell)?.cell } : nil)
        actions.isTargeted(target == nil)
        return .copy
    }

    private func aim(at cell: GridCell?) {
        guard cell !== target else { return }
        target?.isTarget = false
        target = cell
        cell?.isTarget = true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { consider(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { consider(sender) }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        aim(at: nil)
        actions?.isTargeted(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        aim(at: nil)
        actions?.isTargeted(false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { consider(sender) == .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: Self.filesOnly) as? [URL], !urls.isEmpty else { return false }
        actions?.drop?(urls, target?.entry)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {}
}

/// As many columns as fit, each as wide as the space allows.
final class GridLayout: NSCollectionViewFlowLayout {
    var isForPhotos = true

    override func prepare() {
        if let view = collectionView {
            let edge: CGFloat = 14, gap: CGFloat = isForPhotos ? 6 : 8, smallest: CGFloat = isForPhotos ? 128 : 108
            let width = max(smallest, view.bounds.width - 2 * edge)
            let columns = max(1, floor((width + gap) / (smallest + gap)))
            let side = floor((width - gap * (columns - 1)) / columns)
            sectionInset = NSEdgeInsets(top: isForPhotos ? 2 : 12, left: edge, bottom: 14, right: edge)
            minimumInteritemSpacing = gap
            minimumLineSpacing = gap
            itemSize = NSSize(width: side, height: isForPhotos ? side : 128)
            headerReferenceSize = NSSize(width: 0, height: isForPhotos ? 36 : 0)
            sectionHeadersPinToVisibleBounds = isForPhotos
        }
        super.prepare()
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.width != collectionView?.bounds.width || super.shouldInvalidateLayout(forBoundsChange: newBounds)
    }
}

/// "Today", with a quiet background, because it stays at the top while its photos scroll by.
final class GridHeading: NSView {
    static let id = NSUserInterfaceItemIdentifier("heading")
    private let title = NSTextField(labelWithString: ""), count = NSTextField(labelWithString: "")

    override var wantsUpdateLayer: Bool { true }

    /// The window's own colour (ControlGlass.swift), nearly opaque.
    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let clear = !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        layer?.backgroundColor = (dark ? CGColor(red: 0.105, green: 0.118, blue: 0.143, alpha: clear ? 0.95 : 1)
                                       : CGColor(red: 0.937, green: 0.946, blue: 0.966, alpha: clear ? 0.95 : 1))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        count.font = .systemFont(ofSize: 12)
        count.textColor = .secondaryLabelColor
        for label in [title, count] {
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            count.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 8),
            count.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func show(_ words: String, count number: Int) {
        title.stringValue = words
        count.stringValue = number.formatted()
        isHidden = words.isEmpty
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(words), \(number == 1 ? "1 picture" : "\(number) pictures")")
    }
}

final class PhoneGridCell: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("file")
    var cell: GridCell { view as! GridCell }

    override func loadView() { view = GridCell() }
    override var isSelected: Bool { didSet { cell.isChosen = isSelected } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { cell.isTouched = highlightState == .forSelection } }

    override func prepareForReuse() {
        super.prepareForReuse()
        cell.leave()
    }
}

/// One file: its small picture (or the Mac's icon for its kind), and for icons its name.
final class GridCell: NSView {
    private(set) var entry: PhoneEntry?
    private var look = PhoneGrid.Look.photos
    private weak var thumbnails: PhoneThumbnails?
    private var isAsking = false

    private let picture = CALayer()
    private let frameLine = CALayer()
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let check = NSImageView()

    var isChosen = false { didSet { if isChosen != oldValue { restyle() } } }
    var isTouched = false { didSet { if isTouched != oldValue { restyle() } } }
    var isTarget = false { didSet { if isTarget != oldValue { restyle() } } }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        picture.masksToBounds = true
        picture.cornerCurve = .continuous
        frameLine.cornerCurve = .continuous
        layer?.addSublayer(frameLine)
        layer?.addSublayer(picture)
        icon.imageScaling = .scaleProportionallyUpOrDown
        name.font = .systemFont(ofSize: 11.5)
        name.alignment = .center
        name.maximumNumberOfLines = 2
        name.lineBreakMode = .byCharWrapping
        name.cell?.truncatesLastVisibleLine = true
        name.wantsLayer = true
        name.layer?.cornerRadius = 4
        name.layer?.masksToBounds = true
        check.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 19, weight: .semibold).applying(.init(paletteColors: [.white, .controlAccentColor])))
        for view in [icon, name, check] as [NSView] {
            addSubview(view)
            view.setAccessibilityElement(false)
            (view as? NSControl)?.cell?.setAccessibilityElement(false) // this is what VoiceOver really looks at
        }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ entry: PhoneEntry, look: PhoneGrid.Look, thumbnails: PhoneThumbnails) {
        leave()
        self.entry = entry
        self.look = look
        self.thumbnails = thumbnails
        isTarget = false
        name.stringValue = look == .icons ? entry.file.name : ""
        toolTip = entry.file.name
        set(thumbnails.known(entry.file, at: entry.path))
        setAccessibilityElement(true)
        setAccessibilityEnabled(true) // a view of our own is “dimmed” otherwise
        setAccessibilityRole(.image)
        let when = Self.when.string(from: entry.file.modified)
        setAccessibilityLabel(look == .photos ? "\(entry.file.name.lowercased().hasPrefix("screenshot") ? "Screenshot" : "Photo"), \(when)" : entry.file.name)
        setAccessibilityHelp(look == .photos ? entry.file.name : PhoneFile.kindName(entry.file))
        arrive()
    }

    private static let when: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    /// On screen: ask for the small picture, if it isn't here yet.
    func arrive() {
        guard let entry, let thumbnails, !isAsking, picture.contents == nil, PhoneThumbnail.isPossible(for: entry.file) else { return }
        isAsking = true
        thumbnails.want(entry.file, at: entry.path) { [weak self] image in
            guard let self, self.entry == entry else { return }
            self.isAsking = false
            if let image { self.set(image) }
        }
    }

    func leave() {
        guard isAsking, let entry else { return }
        isAsking = false
        thumbnails?.forget(entry.file, at: entry.path)
    }

    private func set(_ image: NSImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = image.flatMap { $0.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        CATransaction.commit()
        if image == nil, let file = entry?.file {
            icon.image = NSWorkspace.shared.icon(for: file.type)
        }
        icon.isHidden = image != nil
        needsLayout = true
        restyle()
    }

    private func restyle() {
        needsDisplay = true
        check.isHidden = !(look == .photos && isChosen)
        setAccessibilitySelected(isChosen)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch look {
        case .photos:
            frameLine.frame = bounds
            picture.frame = isChosen ? bounds.insetBy(dx: 5, dy: 5) : bounds
            picture.contentsGravity = .resizeAspectFill
            let side = min(56, bounds.width * 0.42)
            icon.frame = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
            check.frame = NSRect(x: bounds.maxX - 31, y: bounds.maxY - 31, width: 24, height: 24)
        case .icons:
            let box = NSRect(x: (bounds.width - 92) / 2, y: 4, width: 92, height: 82)
            frameLine.frame = box
            var inner = box.insetBy(dx: 7, dy: 7)
            if let image = picture.contents, CFGetTypeID(image as CFTypeRef) == CGImage.typeID {
                // The whole picture is shown, with corners of its own.
                let image = image as! CGImage
                let scale = min(inner.width / CGFloat(image.width), inner.height / CGFloat(image.height))
                let size = NSSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
                inner = NSRect(x: inner.midX - size.width / 2, y: inner.midY - size.height / 2, width: size.width, height: size.height)
            }
            picture.frame = inner
            picture.contentsGravity = .resize
            icon.frame = NSRect(x: bounds.midX - 32, y: box.midY - 32, width: 64, height: 64)
            // Only as wide as the words, so that the colour behind a chosen name fits it.
            let room = NSRect(x: 0, y: 0, width: bounds.width - 4, height: 34)
            let words = name.cell?.cellSize(forBounds: room) ?? room.size
            let width = min(room.width, ceil(words.width) + 6)
            name.frame = NSRect(x: (bounds.width - width) / 2, y: 90, width: width, height: min(room.height, ceil(words.height)))
        }
        CATransaction.commit()
    }

    override func updateLayer() {
        needsLayout = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let strong = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let accent = NSColor.controlAccentColor
        let lit = isChosen || isTouched || isTarget
        switch look {
        case .photos:
            picture.cornerRadius = 7
            frameLine.cornerRadius = 9
            frameLine.backgroundColor = lit ? accent.withAlphaComponent(isChosen ? 1 : 0.4).cgColor
                                            : NSColor.labelColor.withAlphaComponent(0.06).cgColor
            picture.borderWidth = picture.contents == nil ? 0 : 0.5
            picture.borderColor = NSColor.labelColor.withAlphaComponent(strong ? 0.5 : 0.12).cgColor
            picture.backgroundColor = isChosen && picture.contents == nil ? NSColor.windowBackgroundColor.cgColor : nil
        case .icons:
            picture.cornerRadius = 4
            frameLine.cornerRadius = 9
            frameLine.backgroundColor = lit ? NSColor.labelColor.withAlphaComponent(0.12).cgColor : nil
            frameLine.borderWidth = isTarget ? 2.5 : (strong && lit ? 1 : 0)
            frameLine.borderColor = (isTarget ? accent : NSColor.labelColor).cgColor
            picture.borderWidth = picture.contents == nil ? 0 : 0.5
            picture.borderColor = NSColor.labelColor.withAlphaComponent(strong ? 0.5 : 0.18).cgColor
            picture.backgroundColor = nil
            name.textColor = isChosen ? .alternateSelectedControlTextColor : .labelColor
            name.drawsBackground = isChosen
            name.backgroundColor = accent
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
