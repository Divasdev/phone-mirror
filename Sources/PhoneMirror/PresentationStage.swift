import SwiftUI

/// What the audience sees: the background, the phone's picture (with a frame around it), the drawings on it, and
/// the marks for touches and the pointer. The controls lie on top and hide by themselves.
final class PresentationStage: NSView, NSWindowDelegate {
    let screen = PhoneScreenView(frame: .zero)
    let overlay: AnnotationView
    private let model: Presentation
    /// Holds the picture and the drawings, with round corners.
    private let glass = FlippedView()
    private let bezel = CALayer()
    private let effects = EffectsView()
    private var bar: NSView!
    private var card: NSView!
    private(set) var picture = CGSize.zero

    init(_ model: Presentation) {
        self.model = model
        overlay = AnnotationView(model.drawing)
        super.init(frame: NSRect(x: 0, y: 0, width: 700, height: 860))
        wantsLayer = true
        bezel.backgroundColor = NSColor(white: 0.03, alpha: 1).cgColor
        bezel.borderColor = NSColor(white: 0.36, alpha: 1).cgColor
        bezel.borderWidth = 1.5
        bezel.cornerCurve = .continuous
        bezel.shadowOpacity = 0.35
        bezel.shadowRadius = 18
        bezel.shadowOffset = CGSize(width: 0, height: 6)
        layer?.addSublayer(bezel)
        glass.wantsLayer = true
        glass.layer?.masksToBounds = true
        glass.layer?.cornerCurve = .continuous
        glass.addSubview(screen)
        glass.addSubview(overlay)
        addSubview(glass)
        addSubview(effects)
        bar = host(PresentationControls(model: model, drawing: model.drawing, place: place))
        card = host(PresentationCards(model: model, drawing: model.drawing))
        screen.onSize = { [weak self] in self?.pictureChanged($0) }
        style()
    }
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    private func host(_ view: some View) -> NSView {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = [.intrinsicContentSize]
        host.safeAreaRegions = [] // the title bar is invisible
        addSubview(host)
        return host
    }

    func show(_ link: PhoneLink) { screen.show(link) }

    func pictureChanged(_ size: CGSize) {
        picture = size
        model.drawing.pictureChanged(size)
        effects.lift()
        needsLayout = true
    }

    /// Colours and extras as they are chosen now.
    func style() {
        layer?.backgroundColor = model.background.cgColor
        window?.backgroundColor = model.background
        bezel.isHidden = !model.showsFrame
        if !model.showsTouches { effects.lift() }
        if !model.highlightsPointer { effects.point(nil) }
        needsLayout = true
    }

    // MARK: Layout

    /// Whether the controls stand beside the phone or lie at the bottom.
    let place = ControlsPlace()

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let side = min(bounds.width, bounds.height)
        let shape = picture == .zero ? CGSize(width: 9, height: 19.5) : picture
        let margin = max(14, side * 0.035), edge = model.showsFrame ? max(7, side * 0.012) : 0
        let frame = PhoneScreenView.pictureFrame(shape, in: bounds.insetBy(dx: margin + edge, dy: margin + edge)).integral
        glass.frame = frame
        screen.frame = glass.bounds
        overlay.frame = glass.bounds
        effects.frame = bounds
        let corner = model.showsFrame ? min(frame.width, frame.height) * 0.075 : 6
        glass.layer?.cornerRadius = corner
        bezel.frame = frame.insetBy(dx: -edge, dy: -edge)
        bezel.cornerRadius = corner + edge
        bezel.shadowPath = CGPath(roundedRect: bezel.bounds, cornerWidth: corner + edge, cornerHeight: corner + edge, transform: nil)
        CATransaction.commit()

        let isBeside = bounds.width - frame.maxX - edge > 74 && bounds.height > 560
        if place.isBeside != isBeside { DispatchQueue.main.async { self.place.isBeside = isBeside; self.needsLayout = true } }
        let size = bar.fittingSize
        bar.frame = isBeside ? NSRect(x: bounds.width - size.width - 16, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
                             : NSRect(x: (bounds.width - size.width) / 2, y: bounds.height - size.height - 14, width: size.width, height: size.height)
        let words = card.fittingSize
        card.frame = NSRect(x: (bounds.width - words.width) / 2, y: (bounds.height - words.height) / 2, width: words.width, height: words.height)
    }

    /// The controls or cards have changed what they show.
    func updateControls() {
        let alpha: CGFloat = model.controlsShown ? 1 : 0
        if bar.alphaValue != alpha {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2
                bar.animator().alphaValue = alpha
            }
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window?.standardWindowButton(button)?.isHidden = !model.controlsShown
            }
        }
        DispatchQueue.main.async { self.needsLayout = true } // once SwiftUI knows the new size
    }

    func toolChanged() { window?.invalidateCursorRects(for: overlay) }
    func focusPhone() { if window?.firstResponder !== screen { window?.makeFirstResponder(screen) } }

    /// Hidden controls can't be clicked by accident.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return !model.controlsShown && hit?.isDescendant(of: bar) == true ? glass.hitTest(convert(point, from: superview)) ?? self : hit
    }

    var isPointerOnControls: Bool {
        guard let window, window.isVisible else { return false }
        return bar.frame.insetBy(dx: -12, dy: -12).contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }
    var keyboardIsOnControls: Bool {
        guard let view = window?.firstResponder as? NSView else { return false }
        return view.isDescendant(of: bar) || view.isDescendant(of: card)
    }

    // MARK: Marks for the audience

    var showsTouch: Bool { effects.isTouching }

    /// Draws a ring where the mouse touches the phone. The phone itself isn't told to show anything.
    func follow(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        effects.point(model.highlightsPointer && bounds.contains(point) ? point : nil)
        guard model.showsTouches, model.drawing.tool == nil, model.phase == .live else { return effects.lift() }
        switch event.type {
        case .leftMouseDown where glass.frame.contains(point) && !(model.controlsShown && bar.frame.contains(point)) && !(model.card != nil && card.frame.contains(point)):
            effects.touch(point)
        case .leftMouseDragged: effects.drag(CGPoint(x: min(max(point.x, glass.frame.minX), glass.frame.maxX), y: min(max(point.y, glass.frame.minY), glass.frame.maxY)))
        case .leftMouseUp:      effects.lift()
        default:                break
        }
    }

    // MARK: The window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        DispatchQueue.main.async { self.model.end() }
        return false
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Which way the controls run.
final class ControlsPlace: ObservableObject {
    @Published var isBeside = false
}

/// The ring under a finger, and the soft light around the pointer.
final class EffectsView: NSView {
    private let ring = CALayer(), light = CALayer()
    var isTouching: Bool { ring.opacity > 0 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        light.bounds = CGRect(x: 0, y: 0, width: 62, height: 62)
        light.cornerRadius = 31
        light.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.32).cgColor
        light.opacity = 0
        ring.bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
        ring.cornerRadius = 22
        // White with a dark edge is seen on every picture.
        ring.backgroundColor = NSColor(white: 1, alpha: 0.38).cgColor
        ring.borderColor = NSColor(white: 0.1, alpha: 0.55).cgColor
        ring.borderWidth = 2
        ring.opacity = 0
        layer?.addSublayer(light)
        layer?.addSublayer(ring)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    func point(_ place: CGPoint?) {
        still {
            light.opacity = place == nil ? 0 : 1
            if let place { light.position = place }
        }
    }

    func touch(_ place: CGPoint) {
        still { ring.position = place; ring.opacity = 1 }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.6
        grow.duration = 0.12
        ring.add(grow, forKey: "grow")
    }

    func drag(_ place: CGPoint) { if ring.opacity > 0 { still { ring.position = place } } }

    func lift() {
        guard ring.opacity > 0 else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { still { ring.opacity = 0 } } else { ring.opacity = 0 } // fades
    }
}
