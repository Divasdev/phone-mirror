import SwiftUI

/// Drawing on the phone's picture while presenting: pen, highlighter, arrows and an eraser. It only happens on
/// this Mac; the phone knows nothing of it.
///
/// Every place is kept as a part of the picture (0…1), so a drawing stays on what it was drawn on when the window
/// changes its size. When the phone is turned, its screen is laid out anew, and a drawing would point at nothing:
/// so upright and sideways each have their own page, and turning back brings the first one back.
@MainActor
final class Annotations: ObservableObject {
    enum Tool: String, CaseIterable, Identifiable {
        case pen, highlighter, arrow, eraser
        var id: Self { self }
        var title: String {
            switch self {
            case .pen: return "Pen"
            case .highlighter: return "Highlighter"
            case .arrow: return "Arrow"
            case .eraser: return "Eraser"
            }
        }
        var symbol: String {
            switch self {
            case .pen: return "pencil.tip"
            case .highlighter: return "highlighter"
            case .arrow: return "arrow.up.right"
            case .eraser: return "eraser"
            }
        }
        var key: String { String(rawValue.prefix(1)) }
    }

    enum Ink: String, CaseIterable, Identifiable {
        case red, yellow, green, blue, white, black
        var id: Self { self }
        var color: NSColor {
            switch self {
            case .red:    return NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)
            case .yellow: return NSColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1)
            case .green:  return NSColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1)
            case .blue:   return NSColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1)
            case .white:  return .white
            case .black:  return .black
            }
        }
    }

    enum Width: Int, CaseIterable, Identifiable {
        case thin, medium, thick
        var id: Self { self }
        var title: String { self == .thin ? "Thin" : self == .medium ? "Medium" : "Thick" }
        /// As a part of the picture's shorter side.
        func size(_ tool: Tool) -> CGFloat {
            let base: CGFloat = self == .thin ? 0.007 : self == .medium ? 0.013 : 0.024
            return tool == .highlighter ? base * 3.6 : base
        }
    }

    struct Stroke: Equatable {
        let tool: Tool, ink: Ink, width: Width
        var points: [CGPoint]
    }

    enum Page { case upright, sideways }

    /// nil: the mouse is the finger on the phone.
    @Published var tool: Tool?
    @Published var ink = Ink.red
    @Published var width = Width.medium
    @Published private(set) var canUndo = false
    @Published private(set) var isEmpty = true
    /// Something has to be drawn again.
    var onChange: () -> Void = {}

    private var pages: [Page: [Stroke]] = [:]
    private var before: [Page: [[Stroke]]] = [:]
    private var isDrawing = false
    /// The picture's size, only for its proportions.
    private(set) var picture = CGSize(width: 9, height: 16)

    var page: Page { picture.width > picture.height ? .sideways : .upright }
    var strokes: [Stroke] { pages[page] ?? [] }
    /// The line under the mouse, which still changes. All the others are finished.
    var open: Stroke? { isDrawing && tool != .eraser ? strokes.last : nil }

    func pictureChanged(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size != picture else { return }
        isDrawing = false
        picture = size
        changed()
    }

    // MARK: Drawing

    func begin(at point: CGPoint) {
        guard let tool else { return }
        remember()
        isDrawing = true
        if tool == .eraser { erase(at: point) }
        else { pages[page, default: []].append(Stroke(tool: tool, ink: ink, width: width, points: [point])) }
        changed()
    }

    func extend(to point: CGPoint) {
        guard isDrawing, let tool else { return }
        if tool == .eraser { return erase(at: point) }
        guard var stroke = pages[page]?.last, let last = stroke.points.last, distance(last, point) > 0.003 else { return }
        if tool == .arrow { stroke.points = [stroke.points[0], point] } else { stroke.points.append(point) }
        var all = strokes
        all[all.count - 1] = stroke
        pages[page] = all
        changed()
    }

    func end() {
        guard isDrawing else { return }
        isDrawing = false
        // A click with the arrow, or an eraser that met nothing, isn't a step to undo.
        if tool == .arrow, let stroke = strokes.last, stroke.points.count < 2 { pages[page]?.removeLast() }
        if before[page]?.last == strokes { before[page]?.removeLast() }
        changed()
    }

    func undo() {
        guard !isDrawing, let last = before[page]?.popLast() else { return }
        pages[page] = last
        changed()
    }

    /// Takes everything off this page. Undo brings it back.
    func clear() {
        guard !strokes.isEmpty else { return }
        remember()
        pages[page] = []
        changed()
    }

    /// The presentation is over.
    func forget() {
        pages = [:]
        before = [:]
        isDrawing = false
        tool = nil
        changed()
    }

    private func remember() {
        before[page, default: []].append(strokes)
        if before[page]!.count > 100 { before[page]!.removeFirst() }
    }

    private func changed() {
        let canUndo = before[page]?.isEmpty == false && !isDrawing, isEmpty = strokes.isEmpty
        if canUndo != self.canUndo { self.canUndo = canUndo }
        if isEmpty != self.isEmpty { self.isEmpty = isEmpty }
        onChange()
    }

    // MARK: Erasing

    /// Takes away every line that is touched, as a whole.
    private func erase(at point: CGPoint) {
        let kept = strokes.filter { stroke in
            let reach = stroke.width.size(stroke.tool) / 2 + 0.025
            let points = stroke.points
            if points.count == 1 { return distance(points[0], point) > reach }
            return !zip(points, points.dropFirst()).contains { distance(from: point, to: $0, $1) <= reach }
        }
        guard kept.count != strokes.count else { return }
        pages[page] = kept
        changed()
    }

    /// Distances are parts of the picture's shorter side, the same in both directions.
    private func scaled(_ point: CGPoint) -> CGPoint {
        let side = min(picture.width, picture.height)
        return CGPoint(x: point.x * picture.width / side, y: point.y * picture.height / side)
    }
    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let a = scaled(a), b = scaled(b)
        return hypot(a.x - b.x, a.y - b.y)
    }
    private func distance(from point: CGPoint, to a: CGPoint, _ b: CGPoint) -> CGFloat {
        let p = scaled(point), a = scaled(a), b = scaled(b)
        let length = (b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)
        let t = length == 0 ? 0 : max(0, min(1, ((p.x - a.x) * (b.x - a.x) + (p.y - a.y) * (b.y - a.y)) / length))
        return hypot(p.x - a.x - t * (b.x - a.x), p.y - a.y - t * (b.y - a.y))
    }

    // MARK: On the screen

    static func draw(_ strokes: [Stroke], in frame: CGRect, _ context: CGContext) {
        for stroke in strokes {
            guard let first = stroke.points.first else { continue }
            let points = stroke.points.map { CGPoint(x: frame.minX + $0.x * frame.width, y: frame.minY + $0.y * frame.height) }
            let width = max(1.5, stroke.width.size(stroke.tool) * min(frame.width, frame.height))
            context.saveGState()
            context.setStrokeColor(stroke.ink.color.cgColor)
            context.setFillColor(stroke.ink.color.cgColor)
            context.setLineWidth(width)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            if stroke.tool == .highlighter { context.setAlpha(0.42) }
            // A soft edge keeps white visible on white, and black on black.
            else { context.setShadow(offset: .zero, blur: width * 0.5, color: NSColor(white: stroke.ink == .black ? 1 : 0, alpha: 0.45).cgColor) }
            // Only as large as the line: a layer of the whole picture for every line takes many milliseconds each.
            context.beginTransparencyLayer(in: box(points, width), auxiliaryInfo: nil)
            if points.count == 1 {
                let dot = CGPoint(x: frame.minX + first.x * frame.width, y: frame.minY + first.y * frame.height)
                context.fillEllipse(in: CGRect(x: dot.x - width / 2, y: dot.y - width / 2, width: width, height: width))
            } else if stroke.tool == .arrow {
                arrow(from: points[0], to: points[1], width: width, context)
            } else {
                context.addPath(smooth(points))
                context.strokePath()
            }
            context.endTransparencyLayer()
            context.restoreGState()
        }
    }

    /// Everything a line paints: with its width, an arrow's head and the soft edge.
    private static func box(_ points: [CGPoint], _ width: CGFloat) -> CGRect {
        var box = CGRect(origin: points[0], size: .zero)
        for point in points.dropFirst() { box = box.union(CGRect(origin: point, size: .zero)) }
        return box.insetBy(dx: -width * 3 - 2, dy: -width * 3 - 2)
    }

    /// The mouse only reports corners; curves through the middles between them look like a hand's.
    private static func smooth(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.move(to: points[0])
        guard points.count > 2 else {
            path.addLine(to: points[points.count - 1])
            return path
        }
        for index in 1..<(points.count - 1) {
            let a = points[index], b = points[index + 1]
            path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
        }
        path.addLine(to: points[points.count - 1])
        return path
    }

    private static func arrow(from start: CGPoint, to end: CGPoint, width: CGFloat, _ context: CGContext) {
        let length = hypot(end.x - start.x, end.y - start.y)
        guard length > 1 else { return }
        let angle = atan2(end.y - start.y, end.x - start.x), head = min(length, width * 4.5)
        // The line stops inside the head, so that the tip stays sharp.
        context.move(to: start)
        context.addLine(to: CGPoint(x: end.x - cos(angle) * head * 0.7, y: end.y - sin(angle) * head * 0.7))
        context.strokePath()
        context.move(to: end)
        for side in [CGFloat(0.45), -0.45] { context.addLine(to: CGPoint(x: end.x - cos(angle + side) * head, y: end.y - sin(angle + side) * head)) }
        context.closePath()
        context.fillPath()
    }
}

/// Lies exactly on the phone's picture. While no drawing tool is chosen it lets every click through.
final class AnnotationView: NSView {
    let drawing: Annotations

    init(_ drawing: Annotations) {
        self.drawing = drawing
        super.init(frame: .zero)
        wantsLayer = true
        drawing.onChange = { [weak self] in self?.needsDisplay = true }
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { drawing.tool == nil ? nil : super.hitTest(point) }

    /// The finished lines as one picture. So a movement of the mouse only draws the line it belongs to, however many
    /// there are already.
    private var finished: (strokes: [Annotations.Stroke], context: CGContext, image: CGImage)?
    /// How many lines were painted so far, for the tests.
    private(set) var painted = 0

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let open = drawing.open.map { [$0] } ?? [], done = Array(drawing.strokes.dropLast(open.count))
        if let picture = picture(of: done, scale: abs(context.userSpaceToDeviceSpaceTransform.a)) {
            context.saveGState()
            context.translateBy(x: 0, y: bounds.height) // a picture stands on its head in a view that counts from the top
            context.scaleBy(x: 1, y: -1)
            context.draw(picture, in: bounds)
            context.restoreGState()
            paint(open, context)
        } else {
            paint(done + open, context)
        }
    }

    private func paint(_ strokes: [Annotations.Stroke], _ context: CGContext) {
        painted += strokes.count
        Annotations.draw(strokes, in: bounds, context)
    }

    /// Kept until a line is taken away, or the size or the display changes. A new line is only added to it.
    private func picture(of strokes: [Annotations.Stroke], scale: CGFloat) -> CGImage? {
        let width = Int((bounds.width * scale).rounded()), height = Int((bounds.height * scale).rounded())
        guard !strokes.isEmpty, width > 0, height > 0 else {
            finished = nil
            return nil
        }
        let space = window?.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        var new = strokes[...], context: CGContext
        if let finished, finished.context.width == width, finished.context.height == height, finished.context.colorSpace == space,
           strokes.starts(with: finished.strokes) {
            if strokes.count == finished.strokes.count { return finished.image }
            new = strokes[finished.strokes.count...]
            context = finished.context
        } else {
            guard let made = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            context = made
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: CGFloat(width) / bounds.width, y: -CGFloat(height) / bounds.height)
        }
        paint(Array(new), context)
        guard let image = context.makeImage() else { return nil }
        finished = (strokes, context, image)
        return image
    }

    override func resetCursorRects() {
        if drawing.tool != nil { addCursorRect(bounds, cursor: .crosshair) }
    }

    private func place(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        return CGPoint(x: min(max(point.x / bounds.width, 0), 1), y: min(max(point.y / bounds.height, 0), 1))
    }

    override func mouseDown(with event: NSEvent) { drawing.begin(at: place(event)) }
    override func mouseDragged(with event: NSEvent) { drawing.extend(to: place(event)) }
    override func mouseUp(with event: NSEvent) { drawing.end() }
    /// Scrolling still moves the page on the phone.
    override func scrollWheel(with event: NSEvent) { superview?.subviews.first { $0 is PhoneScreenView }?.scrollWheel(with: event) }
}
