import SwiftUI

/// The small preview in the corner after a screenshot or a recording: copy it, share it, see it in Finder, or
/// drag it straight into another app. It never takes the keyboard and goes away by itself, but not
/// while the pointer is on it.
@MainActor
final class CaptureCard: ObservableObject {
    enum Item: Equatable {
        case file(URL, CaptureKind)
        /// Only on the clipboard, not saved anywhere (yet).
        case picture(Data)

        var kind: CaptureKind {
            if case .file(_, let kind) = self { return kind }
            return .screenshot
        }
        var file: URL? {
            if case .file(let url, _) = self { return url }
            return nil
        }
    }

    @Published private(set) var item: Item?
    @Published private(set) var image: NSImage?
    @Published private(set) var detail = ""
    /// Something that isn't as expected, e.g. that another folder was used.
    @Published private(set) var note: String?
    @Published private(set) var isCopied = false

    /// What the buttons do. Set by CaptureTools.
    var onCopy: (Item) -> Void = { _ in }
    var onSave: (Data) -> Void = { _ in }
    var onCopyText: ((Item) -> Void)?
    /// The tests look at the card without putting it on the screen.
    var showsPanel = true
    var stays: Duration = .seconds(8)

    private var panel: NSPanel?
    private var closing: Task<Void, Never>?
    private var isHeld = false
    let sharing = SharePicker()

    var isVisible: Bool { item != nil }

    func show(_ item: Item, note: String? = nil) {
        self.item = item
        self.note = note
        isCopied = item.file == nil
        image = nil
        detail = ""
        isHeld = false
        switch item {
        case .file(let url, let kind):
            Task {
                let look = await CapturePreview.look(at: url, kind: kind)
                guard self.item == item else { return }
                image = look.image
                detail = look.detail
            }
        case .picture(let png):
            image = CapturePreview.look(at: png)
        }
        if showsPanel {
            place()
            Announcement.say([title, note].compactMap { $0 }.joined(separator: ". "))
        }
        closeLater()
    }

    var title: String {
        switch item {
        case .file(_, .screenshot): return "Screenshot Saved"
        case .file:                 return "Recording Saved"
        case .picture:              return "Screenshot Copied"
        case nil:                   return ""
        }
    }

    func close() {
        closing?.cancel()
        closing = nil
        panel?.close()
        panel = nil
        item = nil
        image = nil // let go of the picture
        note = nil
    }

    /// The pointer is on the card, or a menu of it is open.
    func hold(_ held: Bool) {
        isHeld = held
        if held { closing?.cancel() } else { closeLater() }
    }

    private func closeLater() {
        closing?.cancel()
        // Somebody who listens to the card instead of looking at it needs longer to get to its buttons.
        let time = NSWorkspace.shared.isVoiceOverEnabled && showsPanel ? .seconds(30) : stays
        closing = Task { [weak self] in
            try? await Task.sleep(for: time)
            guard let self, !Task.isCancelled, !isHeld else { return }
            close()
        }
    }

    // MARK: Its buttons

    func copy() {
        guard let item else { return }
        onCopy(item)
        isCopied = true
    }

    func copyText() {
        guard let item else { return }
        close()
        onCopyText?(item)
    }

    func reveal() {
        guard case .file(let url, _)? = item else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        close()
    }

    func open() {
        guard case .file(let url, _)? = item else { return }
        NSWorkspace.shared.open(url)
        close()
    }

    func save() {
        guard case .picture(let png)? = item else { return }
        onSave(png)
    }

    func share() {
        let things: [Any]
        switch item {
        case .file(let url, _):  things = [url]
        case .picture(let png):  things = NSImage(data: png).map { [$0] } ?? []
        case nil:                return
        }
        hold(true)
        sharing.show(things) { [weak self] in self?.hold(false) }
    }

    // MARK: The panel

    private func place() {
        panel?.close()
        let panel = Self.makePanel(self)
        let mouse = NSEvent.mouseLocation
        if let screen = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? .main)?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - panel.frame.width - 16, y: screen.minY + 16))
        }
        panel.orderFrontRegardless()
        self.panel = panel
    }

    static func makePanel(_ card: CaptureCard) -> NSPanel {
        FloatingPanel.make(CaptureCardView(card: card), title: "Screenshot")
    }
}

struct CaptureCardView: View {
    @ObservedObject var card: CaptureCard

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            preview
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(card.title).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Button { card.close() } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                            .frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(PanelPress(radius: 7)).help("Close").accessibilityLabel("Close")
                }
                Text(card.item?.file?.lastPathComponent ?? "Not saved as a file")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(card.item?.file?.lastPathComponent ?? "")
                // A line of its own keeps the card's size, whether or not the size of the file is known yet.
                Text(card.detail.isEmpty ? " " : card.detail)
                    .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().padding(.top, 1)
                    .accessibilityHidden(card.detail.isEmpty)
                if let note = card.note {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                        Text(note).fixedSize(horizontal: false, vertical: true)
                    }.font(.system(size: 11)).padding(.top, 4)
                }
                Spacer(minLength: 8)
                buttons
            }
        }
        .padding(12)
        .frame(width: 356).frame(minHeight: 134)
        .fixedSize()
        .floatingSurface()
        .onHover { card.hold($0) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(card.title)
    }

    private var preview: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button { card.open() } label: {
            ZStack {
                shape.fill(.primary.opacity(0.07))
                if let image = card.image {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous)).padding(4)
                } else if let kind = card.item?.kind {
                    Image(systemName: kind.symbol).font(.system(size: 22)).foregroundStyle(.secondary)
                }
                if card.item?.kind == .recording || card.item?.kind == .camera, card.image != nil {
                    Image(systemName: "play.circle.fill").font(.system(size: 26)).foregroundStyle(.white).shadow(radius: 3)
                }
            }
            .frame(width: 82, height: 110).contentShape(shape)
        }
        .buttonStyle(ControlPress())
        .allowsHitTesting(card.item?.file != nil).accessibilityHidden(card.item?.file == nil)
        .onDrag { card.item?.file.flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider() }
        .help(card.item?.file == nil ? "" : "Click to open, or drag it into another app")
        .accessibilityLabel(card.item?.kind == .screenshot ? "Open the screenshot" : "Open the recording")
    }

    private var buttons: some View {
        Grid(horizontalSpacing: 7, verticalSpacing: 7) {
            GridRow {
                button(card.isCopied ? "Copied" : "Copy", card.isCopied ? "checkmark" : "doc.on.doc") { card.copy() }
                if card.item?.file == nil {
                    button("Save", "square.and.arrow.down") { card.save() }
                } else {
                    button("In Finder", "folder") { card.reveal() }.help("Show in Finder").accessibilityLabel("Show in Finder")
                }
            }
            GridRow {
                button("Share…", "square.and.arrow.up") { card.share() }.background(ShareAnchor(picker: card.sharing))
                if card.item?.kind == .screenshot, card.onCopyText != nil {
                    button("Copy Text", "text.viewfinder") { card.copyText() }.help("Reads the text in the picture, on this Mac")
                } else {
                    button("Open", "play") { card.open() }
                }
            }
        }
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).labelStyle(EvenLabel()).frame(maxWidth: .infinity)
        }.buttonStyle(QuietButtonStyle())
    }
}

/// An icon and a word close together, the icon always the same width.
private struct EvenLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 11, weight: .medium)).frame(width: 14)
            configuration.title
        }
    }
}

// MARK: - The Mac's share menu

/// Opens macOS's own share menu at a button. The app sends nothing itself; the person picks where it goes.
@MainActor
final class SharePicker: NSObject, @preconcurrency NSSharingServicePickerDelegate {
    fileprivate weak var anchor: NSView?
    private var picker: NSSharingServicePicker?
    private var done: () -> Void = {}

    func show(_ things: [Any], done: @escaping () -> Void = {}) {
        guard let anchor, !things.isEmpty else { return done() }
        self.done = done
        let picker = NSSharingServicePicker(items: things)
        picker.delegate = self
        self.picker = picker
        picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        picker = nil
        done()
    }
}

/// Tells the share menu where its button is.
struct ShareAnchor: NSViewRepresentable {
    let picker: SharePicker
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        picker.anchor = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { picker.anchor = view }
}
