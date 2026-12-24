import SwiftUI

/// "Screenshots and Recordings": what the app made lately, newest first. Open, show in Finder, copy, share, or
/// drag it into another app. Files are looked for only while the window is open.
@MainActor
final class CapturesModel: ObservableObject {
    struct Row: Identifiable {
        let capture: Capture
        var file: URL?
        var name: String
        var detail: String
        var image: NSImage?
        var id: UUID { capture.id }
    }

    @Published private(set) var rows: [Row] = []
    @Published private(set) var hasLooked = false
    @Published var selection: Set<UUID> = []
    let store: CaptureStore
    let sharing = SharePicker()
    private let pasteboard: () -> NSPasteboard
    private var looking: Task<Void, Never>?

    init(store: CaptureStore, pasteboard: @escaping () -> NSPasteboard) {
        self.store = store
        self.pasteboard = pasteboard
    }

    /// Finds the files again and makes the small pictures that are missing.
    func refresh() {
        looking?.cancel()
        looking = Task {
            store.load()
            let captures = store.items
            let found = await Task.detached(priority: .userInitiated) {
                captures.map { capture -> (file: URL?, name: String, detail: String) in
                    guard let file = capture.locate() else { return (nil, capture.name, "Not found. It was deleted, or its disk isn’t connected.") }
                    var relation = FileManager.URLRelationship.other
                    try? FileManager.default.getRelationship(&relation, of: .trashDirectory, in: [], toItemAt: file)
                    return (file, file.lastPathComponent, relation == .contains ? "In the Trash" : "")
                }
            }.value
            guard !Task.isCancelled else { return }
            let known = Dictionary(rows.map { ($0.id, $0) }) { a, _ in a }
            rows = zip(captures, found).map { capture, now in
                let before = known[capture.id].flatMap { $0.file == now.file ? $0 : nil }
                return Row(capture: capture, file: now.file, name: now.name,
                           detail: now.detail.isEmpty ? before?.detail ?? "" : now.detail, image: before?.image)
            }
            selection.formIntersection(rows.map(\.id))
            hasLooked = true
            for row in rows where row.image == nil {
                guard let file = row.file else { continue }
                let look = await CapturePreview.look(at: file, kind: row.capture.kind, pixels: 120)
                guard !Task.isCancelled else { return }
                if let index = rows.firstIndex(where: { $0.id == row.id }) {
                    rows[index].image = look.image
                    if rows[index].detail.isEmpty { rows[index].detail = look.detail }
                }
            }
        }
    }

    /// The window was closed: nothing is kept.
    func forget() {
        looking?.cancel()
        looking = nil
        rows = []
        selection = []
        hasLooked = false
    }

    private func chosen(_ ids: Set<UUID>? = nil) -> [Row] {
        let ids = ids ?? selection
        return rows.filter { ids.contains($0.id) && $0.file != nil }
    }
    var canUseSelection: Bool { !chosen().isEmpty }

    func open(_ ids: Set<UUID>? = nil) {
        for row in chosen(ids).prefix(10) { row.file.map { _ = NSWorkspace.shared.open($0) } }
    }

    func reveal(_ ids: Set<UUID>? = nil) {
        let files = chosen(ids).compactMap(\.file)
        if !files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(files) }
    }

    func copy(_ ids: Set<UUID>? = nil) {
        let rows = chosen(ids)
        CaptureClipboard.write(rows.compactMap(\.file), kinds: rows.map(\.capture.kind), to: pasteboard())
    }

    func share() { sharing.show(chosen().compactMap(\.file)) }

    /// Only the list changes. The files stay.
    func remove(_ ids: Set<UUID>? = nil) {
        store.remove(ids ?? selection)
        refresh()
    }

    func clear() {
        store.clear()
        refresh()
    }
}

struct CapturesView: View {
    @ObservedObject var model: CapturesModel

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                List(selection: $model.selection) {
                    ForEach(model.rows) { row in
                        CaptureRow(row: row).onDrag { row.file.flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider() }
                    }
                }
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: UUID.self) { ids in
                    Button("Open") { model.open(ids) }
                    Button("Show in Finder") { model.reveal(ids) }
                    Button("Copy") { model.copy(ids) }
                    Divider()
                    Button("Remove from List") { model.remove(ids) }
                } primaryAction: { model.open($0) }
                .onDeleteCommand { model.remove() }
                .accessibilityLabel("Screenshots and recordings")
                if model.hasLooked, model.rows.isEmpty { empty }
            }
            Divider()
            bar
        }
        .frame(minWidth: 590, minHeight: 320)
        .mirrorBackground()
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo.stack").font(.system(size: 34)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text("Nothing here yet").font(.title3.weight(.semibold))
            Text("Screenshots and recordings you make with Phone Mirror show up here.").foregroundStyle(.secondary)
        }.multilineTextAlignment(.center).padding(24)
    }

    private var bar: some View {
        HStack(spacing: 8) {
            Button("Clear List") { model.clear() }.disabled(model.rows.isEmpty)
                .help("Empties this list. Your files stay where they are.")
            Text(model.store.isRemembered ? "Your files stay where they are." : "Kept until you quit Phone Mirror.")
                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Group {
                Button("Copy") { model.copy() }
                Button("Share…") { model.share() }.background(ShareAnchor(picker: model.sharing))
                Button("Show in Finder") { model.reveal() }
            }.disabled(!model.canUseSelection)
        }.padding(.horizontal, 14).padding(.vertical, 11)
    }
}

private struct CaptureRow: View {
    let row: CapturesModel.Row

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.primary.opacity(0.06))
                if let image = row.image {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous)).padding(2)
                } else {
                    Image(systemName: row.file == nil ? "questionmark" : row.capture.kind.symbol).foregroundStyle(.secondary)
                }
            }.frame(width: 44, height: 50).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).lineLimit(1).truncationMode(.middle).help(row.name)
                Text([row.capture.date.formatted(date: .abbreviated, time: .shortened), row.detail].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 0)
            if row.capture.kind != .screenshot {
                Image(systemName: "play.circle").foregroundStyle(.secondary).accessibilityLabel("Video")
            }
        }
        .padding(.vertical, 4)
        .opacity(row.file == nil ? 0.55 : 1)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Windows

/// A window of the capture tools. The app has no menu bar of its own, so the usual ⌘ keys are handled here.
final class CaptureWindow: NSWindow {
    /// Keys of the window's own, asked first. Returns true when it used the key.
    var onCommand: (String, NSEvent.ModifierFlags) -> Bool = { _, _ in false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags.contains(.command), !flags.contains(.control), !flags.contains(.option),
              let key = event.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: event) }
        if onCommand(key, flags) { return true }
        let action: Selector?
        switch (key, flags.contains(.shift)) {
        case ("w", false): performClose(nil); return true
        case ("c", false): action = #selector(NSText.copy(_:))
        case ("x", false): action = #selector(NSText.cut(_:))
        case ("v", false): action = #selector(NSText.paste(_:))
        case ("a", false): action = #selector(NSResponder.selectAll(_:))
        case ("z", false): action = Selector(("undo:"))
        case ("z", true):  action = Selector(("redo:"))
        default:           action = nil
        }
        if let action, firstResponder?.tryToPerform(action, with: self) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    static func make(_ title: String, size: NSSize, resizable: Bool = true) -> CaptureWindow {
        let window = CaptureWindow(contentRect: NSRect(origin: .zero, size: size),
                                   styleMask: resizable ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable],
                                   backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        return window
    }
}

@MainActor
final class CapturesWindowController: NSObject, NSWindowDelegate {
    private var window: CaptureWindow?
    private var model: CapturesModel?

    func show(store: CaptureStore, pasteboard: @escaping () -> NSPasteboard) {
        if window == nil {
            let model = CapturesModel(store: store, pasteboard: pasteboard)
            let window = CaptureWindow.make("Screenshots and Recordings", size: NSSize(width: 620, height: 460))
            window.contentViewController = NSHostingController(rootView: CapturesView(model: model))
            window.setContentSize(NSSize(width: 620, height: 460))
            window.contentMinSize = NSSize(width: 590, height: 320)
            window.onCommand = { [weak model] key, flags in
                guard key == "c", flags == .command, let model, model.canUseSelection else { return false }
                model.copy()
                return true
            }
            window.center()
            window.delegate = self
            self.window = window
            self.model = model
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        model?.refresh()
    }

    func refreshIfVisible() {
        if window?.isVisible == true { model?.refresh() }
    }

    func windowDidBecomeKey(_ notification: Notification) { model?.refresh() }
    func windowWillClose(_ notification: Notification) { model?.forget() }
    func close() { window?.close() }
}
