import SwiftUI

/// The phone's picture with a rectangle on it that marks what should be read. Drag to draw one, drag it or its
/// handles to change it, click beside it to get rid of it. With the keyboard: arrow keys move it, ⇧ and the
/// arrow keys change its size (⌥ for bigger steps), Escape goes back to the whole screen.
struct AreaPicker: NSViewRepresentable {
    let picture: CGImage
    let area: CGRect?
    let isEnabled: Bool
    /// Called when a change is complete, not during a drag.
    let onChange: (CGRect?) -> Void

    func makeNSView(context: Context) -> AreaPickerView { AreaPickerView() }

    func updateNSView(_ view: AreaPickerView, context: Context) {
        view.onChange = onChange
        view.isEnabled = isEnabled
        if view.picture !== picture { view.picture = picture }
        view.show(area)
    }
}

final class AreaPickerView: NSView {
    var picture: CGImage? { didSet { needsDisplay = true } }
    var isEnabled = true
    var onChange: (CGRect?) -> Void = { _ in }
    private(set) var area: CGRect?

    /// Which edges a drag moves; all of them moves the whole rectangle.
    private struct Grip: OptionSet {
        let rawValue: Int
        static let left = Grip(rawValue: 1), right = Grip(rawValue: 2), top = Grip(rawValue: 4), bottom = Grip(rawValue: 8)
        static let whole: Grip = [.left, .right, .top, .bottom]
    }
    private var drag: (grip: Grip, start: CGPoint, before: CGRect?)?
    static let smallest: CGFloat = 0.03

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(_ area: CGRect?) {
        guard drag == nil, area != self.area else { return }
        self.area = area
        needsDisplay = true
    }

    /// Where the picture is in this view.
    var frameOfPicture: CGRect {
        guard let picture, picture.width > 0, picture.height > 0 else { return .zero }
        let room = bounds.insetBy(dx: 8, dy: 8)
        let scale = min(room.width / CGFloat(picture.width), room.height / CGFloat(picture.height))
        let size = CGSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale)
        return CGRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height)
    }

    private func onView(_ area: CGRect) -> CGRect {
        let frame = frameOfPicture
        return CGRect(x: frame.minX + area.minX * frame.width, y: frame.minY + area.minY * frame.height,
                      width: area.width * frame.width, height: area.height * frame.height)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let picture, let context = NSGraphicsContext.current?.cgContext else { return }
        let frame = frameOfPicture, shape = NSBezierPath(roundedRect: frame, xRadius: 9, yRadius: 9)
        context.saveGState()
        shape.addClip()
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: frame.minY + frame.maxY) // CGImages are drawn from the bottom up
        context.scaleBy(x: 1, y: -1)
        context.draw(picture, in: frame)
        context.restoreGState()
        NSColor.separatorColor.setStroke()
        shape.lineWidth = 1
        shape.stroke()

        if let area {
            let marked = onView(area)
            let outside = NSBezierPath(roundedRect: frame, xRadius: 9, yRadius: 9)
            outside.append(NSBezierPath(rect: marked).reversed)
            NSColor.black.withAlphaComponent(0.5).setFill()
            outside.fill()
            // White under blue is seen on every picture.
            for (color, width) in [(NSColor.white, 4.0), (NSColor.controlAccentColor, 2.0)] {
                color.setStroke()
                let border = NSBezierPath(rect: marked)
                border.lineWidth = width
                border.stroke()
            }
            for point in [CGPoint(x: marked.minX, y: marked.minY), CGPoint(x: marked.maxX, y: marked.minY),
                          CGPoint(x: marked.minX, y: marked.maxY), CGPoint(x: marked.maxX, y: marked.maxY)] {
                let knob = NSBezierPath(ovalIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
                NSColor.white.setFill()
                knob.fill()
                NSColor.controlAccentColor.setStroke()
                knob.lineWidth = 2
                knob.stroke()
            }
        }
        if window?.firstResponder === self, window?.isKeyWindow == true {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let ring = NSBezierPath(roundedRect: frame.insetBy(dx: -3, dy: -3), xRadius: 11, yRadius: 11)
            ring.lineWidth = 3
            ring.stroke()
        }
    }

    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); needsDisplay = true }

    override func resetCursorRects() {
        if isEnabled, picture != nil { addCursorRect(frameOfPicture, cursor: .crosshair) }
    }

    // MARK: The mouse

    /// A place in the view as 0…1 of the picture, never outside.
    private func inPicture(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil), frame = frameOfPicture
        guard frame.width > 0 else { return .zero }
        return CGPoint(x: min(max((point.x - frame.minX) / frame.width, 0), 1), y: min(max((point.y - frame.minY) / frame.height, 0), 1))
    }

    private func grip(at point: CGPoint) -> Grip? {
        guard let area else { return nil }
        let marked = onView(area), near: CGFloat = 9
        guard marked.insetBy(dx: -near, dy: -near).contains(point) else { return nil }
        var grip: Grip = []
        if abs(point.x - marked.minX) < near { grip.insert(.left) } else if abs(point.x - marked.maxX) < near { grip.insert(.right) }
        if abs(point.y - marked.minY) < near { grip.insert(.top) } else if abs(point.y - marked.maxY) < near { grip.insert(.bottom) }
        return grip.isEmpty ? .whole : grip
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, picture != nil else { return }
        window?.makeFirstResponder(self)
        let grip = grip(at: convert(event.locationInWindow, from: nil))
        drag = (grip ?? [], inPicture(event), area)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let now = inPicture(event)
        if let before = drag.before, !drag.grip.isEmpty {
            area = drag.grip == .whole ? Self.moved(before, by: CGVector(dx: now.x - drag.start.x, dy: now.y - drag.start.y))
                                       : resized(before, drag.grip, to: now)
        } else {
            area = CGRect(x: min(now.x, drag.start.x), y: min(now.y, drag.start.y), width: abs(now.x - drag.start.x), height: abs(now.y - drag.start.y))
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        self.drag = nil
        // A click, or a rectangle too small to hold a word.
        if let area, area.width < Self.smallest || area.height < Self.smallest / 2 { self.area = nil }
        if area == drag.before, drag.grip.isEmpty { area = nil } // a click beside the rectangle
        needsDisplay = true
        if area != drag.before { finish() }
    }

    private func resized(_ area: CGRect, _ grip: Grip, to point: CGPoint) -> CGRect {
        var (left, right, top, bottom) = (area.minX, area.maxX, area.minY, area.maxY)
        if grip.contains(.left) { left = point.x }
        if grip.contains(.right) { right = point.x }
        if grip.contains(.top) { top = point.y }
        if grip.contains(.bottom) { bottom = point.y }
        return CGRect(x: min(left, right), y: min(top, bottom), width: abs(right - left), height: abs(bottom - top))
    }

    static func moved(_ area: CGRect, by step: CGVector) -> CGRect {
        CGRect(x: min(max(area.minX + step.dx, 0), 1 - area.width), y: min(max(area.minY + step.dy, 0), 1 - area.height),
               width: area.width, height: area.height)
    }

    /// Bigger or smaller at the right and lower edge, as ⇧ and an arrow key do it.
    static func grown(_ area: CGRect, by step: CGVector) -> CGRect {
        CGRect(x: area.minX, y: area.minY, width: min(max(area.width + step.dx, smallest), 1 - area.minX),
               height: min(max(area.height + step.dy, smallest), 1 - area.minY))
    }

    private func finish() {
        NSAccessibility.post(element: self, notification: .valueChanged)
        onChange(area)
    }

    // MARK: The keyboard

    override func keyDown(with event: NSEvent) {
        guard isEnabled else { return super.keyDown(with: event) }
        let step: CGFloat = event.modifierFlags.contains(.option) ? 0.1 : 0.02
        let way: CGVector
        switch event.specialKey {
        case .leftArrow:  way = CGVector(dx: -step, dy: 0)
        case .rightArrow: way = CGVector(dx: step, dy: 0)
        case .upArrow:    way = CGVector(dx: 0, dy: -step)
        case .downArrow:  way = CGVector(dx: 0, dy: step)
        default:
            guard event.keyCode == 53, area != nil else { return super.keyDown(with: event) } // Escape
            return set(nil)
        }
        // The first key press marks the middle of the screen.
        guard let area else { return set(CGRect(x: 0.1, y: 0.3, width: 0.8, height: 0.4)) }
        set(event.modifierFlags.contains(.shift) ? Self.grown(area, by: way) : Self.moved(area, by: way))
    }

    private func set(_ area: CGRect?) {
        self.area = area
        needsDisplay = true
        finish()
    }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { picture != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { "Picture of the phone’s screen, with the part that is read" }
    override func accessibilityHelp() -> String? { "Arrow keys move the marked part, Shift and the arrow keys change its size, Escape marks the whole screen." }
    override func accessibilityValue() -> Any? {
        guard let area else { return "Whole screen" }
        func percent(_ value: CGFloat) -> Int { Int((value * 100).rounded()) }
        return "From \(percent(area.minY)) to \(percent(area.maxY)) percent of the height, and from \(percent(area.minX)) to \(percent(area.maxX)) percent of the width"
    }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard isEnabled else { return nil }
        func action(_ name: String, _ area: CGRect?) -> NSAccessibilityCustomAction {
            NSAccessibilityCustomAction(name: name) { [weak self] in
                self?.set(area)
                return true
            }
        }
        return [action("Read the whole screen", nil), action("Read the top half", CGRect(x: 0, y: 0, width: 1, height: 0.5)),
                action("Read the middle", CGRect(x: 0, y: 0.25, width: 1, height: 0.5)),
                action("Read the bottom half", CGRect(x: 0, y: 0.5, width: 1, height: 0.5))]
    }
}
