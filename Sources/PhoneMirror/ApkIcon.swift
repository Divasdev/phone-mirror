import CoreGraphics
import Foundation
import ImageIO

/// Turns an Android app's icon into a picture: finds it (ApkResources.swift), reads the pieces it is made of,
/// and draws them. Today's icons are two layers, each a picture, a colour or a drawing; older ones are one picture.
///
/// Everything is read through `read`, a piece at a time and only what is needed. All of it is untrusted, so
/// there are limits on how many pieces, how deep, how big a picture and how long a drawing may be.
final class ApkIconReader {
    /// The finished icon.
    struct Icon {
        let image: CGImage
        /// It covers its whole square, so it can be given any outline. Otherwise it has a shape of its own.
        let fillsSquare: Bool
    }

    /// One file out of the app: from the app itself (0) or from its add-on with the pictures for this phone's screen (1).
    typealias Read = (_ part: Int, _ name: String) async -> Data?

    static let size = 512
    static let mostFiles = 40, deepest = 10, mostPixels = 4096 * 4096, mostNodes = 4000

    private let read: Read
    private let parts: Int
    private var tables: [ApkTable?] = []
    private var files = 0, nodes = 0

    init(parts: Int, read: @escaping Read) {
        self.parts = min(max(parts, 1), 2)
        self.read = read
    }

    func icon() async -> Icon? {
        guard let manifest = await file("AndroidManifest.xml", 0).flatMap(ApkXML.parse) else { return nil }
        for id in manifest.iconNumbers() {
            if Task.isCancelled { return nil }
            if let drawing = await drawing(.reference(id), depth: 0), let icon = IconPainter.icon(drawing, size: Self.size) { return icon }
        }
        return nil
    }

    // MARK: Finding the pieces

    private func file(_ name: String, _ part: Int) async -> Data? {
        guard files < Self.mostFiles, !Task.isCancelled else { return nil }
        files += 1
        return await read(part, name)
    }

    private func table(_ part: Int) async -> ApkTable? {
        guard part < parts else { return nil }
        while tables.count <= part { tables.append(await file("resources.arsc", tables.count).flatMap(ApkTable.init)) }
        return tables[part]
    }

    /// What a number stands for, the best variant first, and which part of the app it came from.
    private func variants(_ id: UInt32) async -> [(entry: ApkTable.Entry, part: Int)] {
        var all = ApkTable.ranked(await table(0)?.entries(id) ?? []).map { ($0, 0) }
        // Sharper pictures may be in the add-on for this phone's screen, which is only read when it could help.
        var isBlurry = all.isEmpty
        if case .string(let name)? = all.first?.0.value, let density = all.first?.0.density {
            isBlurry = density < 320 && (density > 0 || !name.hasSuffix(".xml"))
        }
        if isBlurry, parts > 1, let second = await table(1) {
            all = ApkTable.ranked(second.entries(id)).map { ($0, 1) } + all
        }
        return all
    }

    /// The colours of Android itself that apps refer to.
    private static let systemColors: [UInt32: UInt32] = [0x0106000B: 0xFFFF_FFFF, 0x0106000C: 0xFF00_0000, 0x0106000D: 0]

    private func drawing(_ value: ApkValue, part: Int = 0, depth: Int) async -> IconDrawing? {
        nodes += 1
        guard depth < Self.deepest, nodes < Self.mostNodes, !Task.isCancelled else { return nil }
        switch value {
        case .color(let color): return .color(color)
        case .reference(let id):
            if let color = Self.systemColors[id] { return .color(color) }
            for (entry, part) in await variants(id).prefix(3) {
                if let found = await drawing(entry.value, part: part, depth: depth + 1) { return found }
            }
            return nil
        case .string(let name):
            guard let data = await file(name, part) else { return nil }
            if let xml = ApkXML.parse(data) { return await drawing(xml, depth: depth + 1) }
            return IconPainter.picture(data).map { .picture($0, dp: nil) }
        default: return nil
        }
    }

    private func drawing(_ xml: ApkXML, depth: Int) async -> IconDrawing? {
        guard depth < Self.deepest else { return nil }
        nodes += 1
        guard nodes < Self.mostNodes else { return nil }
        switch xml.name {
        case "adaptive-icon", "maskable-icon":
            func layer(_ name: String) async -> IconDrawing? {
                guard let element = xml.children.first(where: { $0.name == name }) else { return nil }
                return await content(element, depth: depth + 1)
            }
            let back = await layer("background"), front = await layer("foreground")
            return back == nil && front == nil ? nil : .adaptive(back: back, front: front)
        case "vector":
            return await vector(xml).map(IconDrawing.vector)
        case "animated-vector", "rotate", "scale", "clip":
            return await content(xml, depth: depth + 1)
        case "bitmap":
            guard let source = xml["src"], case .picture(let image, _)? = await drawing(source, depth: depth + 1) else { return nil }
            // Drawn at its own size when it is told where to go instead of being stretched.
            let place = xml.choice("gravity") ?? 0x77
            let picture = IconDrawing.picture(image, dp: place & 0x77 == 0x77 ? nil : Double(max(image.width, image.height)) / 4)
            guard let tint = xml["tint"], let color = await color(tint) else { return picture }
            return .tinted(picture, color)
        case "inset":
            guard let inner = await content(xml, depth: depth + 1) else { return nil }
            func edge(_ name: String) -> IconEdge { IconEdge(xml["inset" + name] ?? xml["inset"]) }
            return .inset(inner, IconEdges(left: edge("Left"), top: edge("Top"), right: edge("Right"), bottom: edge("Bottom")))
        case "layer-list", "transition":
            var layers: [IconDrawing.Layer] = []
            for item in xml.children.filter({ $0.name == "item" }).prefix(30) {
                guard let inner = await content(item, depth: depth + 1) else { continue }
                layers.append(.init(drawing: inner, edges: IconEdges(left: IconEdge(item["left"]), top: IconEdge(item["top"]),
                                                                     right: IconEdge(item["right"]), bottom: IconEdge(item["bottom"])),
                                    width: item.number("width"), height: item.number("height")))
            }
            return layers.isEmpty ? nil : .layers(layers)
        case "selector", "level-list", "animation-list", "ripple":
            for item in xml.children.reversed().prefix(10) { // the last one is for "everything else"
                if let color = item["color"].flatMap({ $0 }), let found = await self.color(color) { return .color(found) }
                if let inner = await content(item, depth: depth + 1) { return inner }
            }
            return nil
        case "color":
            guard let value = xml["color"], let color = await color(value) else { return nil }
            return .color(color)
        case "shape":
            var paint: IconPaint?
            for child in xml.children {
                if child.name == "gradient" { paint = await gradient(child) }
                else if child.name == "solid", let value = child["color"], let color = await color(value) { paint = paint ?? .color(color) }
            }
            guard let paint else { return nil }
            return .shape(paint, oval: xml.number("shape") == 1, radius: xml.children.first { $0.name == "corners" }?.number("radius") ?? 0)
        default: return nil
        }
    }

    /// What an element refers to with `drawable`, or has inside it.
    private func content(_ xml: ApkXML, depth: Int) async -> IconDrawing? {
        if let value = xml["drawable"] { return await drawing(value, depth: depth) }
        for child in xml.children.prefix(4) where child.name != "target" { if let found = await drawing(child, depth: depth) { return found } }
        return nil
    }

    // MARK: Colours

    private func color(_ value: ApkValue, depth: Int = 0) async -> UInt32? {
        if case .color(let color)? = await paint(value, depth: depth) { return color }
        return nil
    }

    private func paint(_ value: ApkValue, part: Int = 0, depth: Int = 0) async -> IconPaint? {
        guard depth < Self.deepest else { return nil }
        switch value {
        case .color(let color): return .color(color)
        case .reference(let id):
            if let color = Self.systemColors[id] { return .color(color) }
            guard let best = await variants(id).first else { return nil }
            return await paint(best.entry.value, part: best.part, depth: depth + 1)
        case .string(let name):
            guard let xml = await file(name, part).flatMap(ApkXML.parse) else { return nil }
            if xml.name == "gradient" { return await gradient(xml) }
            guard let last = xml.children.last?["color"] else { return nil } // a colour that depends on the state: the normal one
            return await paint(last, depth: depth + 1)
        default: return nil
        }
    }

    private func gradient(_ xml: ApkXML) async -> IconPaint? {
        var stops: [IconGradient.Stop] = []
        for item in xml.children.filter({ $0.name == "item" }).prefix(40) {
            if let value = item["color"], let color = await color(value) { stops.append(.init(at: min(max(item.number("offset") ?? 0, 0), 1), color: color)) }
        }
        if stops.isEmpty {
            for (name, at) in [("startColor", 0.0), ("centerColor", 0.5), ("endColor", 1.0)] {
                if let value = xml[name], let color = await color(value) { stops.append(.init(at: at, color: color)) }
            }
        }
        guard let first = stops.first else { return nil }
        guard stops.count > 1 else { return .color(first.color) }
        func point(_ x: String, _ y: String) -> CGPoint? {
            guard let x = xml.number(x), let y = xml.number(y) else { return nil }
            return CGPoint(x: x, y: y)
        }
        return .gradient(IconGradient(stops: stops, isRadial: (xml.number("type") ?? 0) >= 1, start: point("startX", "startY"),
                                      end: point("endX", "endY"), center: point("centerX", "centerY"),
                                      radius: xml.number("gradientRadius"), angle: xml.number("angle") ?? 0))
    }

    // MARK: Drawings

    private func vector(_ xml: ApkXML) async -> IconVector? {
        guard let width = xml.number("viewportWidth"), let height = xml.number("viewportHeight"), width > 0, height > 0,
              width < 1e6, height < 1e6 else { return nil }
        var tint: UInt32?
        if let value = xml["tint"] { tint = await color(value) }
        var length = 0
        let parts = await vectorParts(xml, depth: 0, length: &length)
        guard !parts.isEmpty else { return nil }
        return IconVector(size: CGSize(width: width, height: height), alpha: min(max(xml.number("alpha") ?? 1, 0), 1), tint: tint, parts: parts)
    }

    private func vectorParts(_ xml: ApkXML, depth: Int, length: inout Int) async -> [IconVector.Part] {
        guard depth < Self.deepest else { return [] }
        var parts: [IconVector.Part] = []
        for child in xml.children {
            nodes += 1
            guard nodes < Self.mostNodes, length < 1_000_000, !Task.isCancelled else { break }
            func text(_ name: String) async -> String? {
                switch child[name] {
                case .string(let text)?: return text
                case .reference(let id)?: if case .string(let text)? = await variants(id).first?.entry.value { return text }; return nil
                default: return nil
                }
            }
            switch child.name {
            case "group":
                func value(_ name: String, _ normal: Double) -> CGFloat { min(max(child.number(name) ?? normal, -1e5), 1e5) }
                // Android: around the pivot, first the size, then the turn, then the way there.
                let pivot = CGPoint(x: value("pivotX", 0), y: value("pivotY", 0))
                let place = CGAffineTransform(translationX: value("translateX", 0) + pivot.x, y: value("translateY", 0) + pivot.y)
                    .rotated(by: value("rotation", 0) * .pi / 180).scaledBy(x: value("scaleX", 1), y: value("scaleY", 1))
                    .translatedBy(x: -pivot.x, y: -pivot.y)
                parts.append(.group(place, await vectorParts(child, depth: depth + 1, length: &length)))
            case "clip-path", "path":
                guard let data = await text("pathData") else { continue }
                length += data.utf8.count
                guard let path = IconPath.path(data) else { continue }
                if child.name == "clip-path" { parts.append(.clip(path)); continue }
                var shape = IconVector.Shape(path: path)
                if let value = child["fillColor"] { shape.fill = await paint(value) }
                if let value = child["strokeColor"] { shape.stroke = await paint(value) }
                shape.fillAlpha = min(max(child.number("fillAlpha") ?? 1, 0), 1)
                shape.strokeAlpha = min(max(child.number("strokeAlpha") ?? 1, 0), 1)
                shape.strokeWidth = min(max(child.number("strokeWidth") ?? 0, 0), 1e5)
                shape.evenOdd = child.number("fillType") == 1
                shape.cap = [.butt, .round, .square][min(max(child.choice("strokeLineCap") ?? 0, 0), 2)]
                shape.join = [.miter, .round, .bevel][min(max(child.choice("strokeLineJoin") ?? 0, 0), 2)]
                shape.miter = min(max(child.number("strokeMiterLimit") ?? 4, 1), 100)
                parts.append(.shape(shape))
            default: break
            }
        }
        return parts
    }
}

// MARK: - What an icon is made of

struct IconEdge: Equatable {
    /// In dp, or as a part of the whole.
    var dp: Double = 0, part: Double = 0

    init(_ value: ApkValue?) {
        switch value {
        case .fraction(let value)?: part = min(max(value, -2), 2)
        case .dimension(let value)?, .number(let value)?: dp = min(max(value, -1000), 1000)
        default: break
        }
    }
    func points(of side: CGFloat, dp scale: CGFloat) -> CGFloat { dp * scale + part * side }
}

struct IconEdges: Equatable {
    var left, top, right, bottom: IconEdge
}

struct IconGradient: Equatable {
    struct Stop: Equatable { let at: Double, color: UInt32 }
    let stops: [Stop], isRadial: Bool
    let start: CGPoint?, end: CGPoint?, center: CGPoint?
    let radius: Double?, angle: Double
}

enum IconPaint: Equatable {
    case color(UInt32)
    case gradient(IconGradient)
}

struct IconVector {
    struct Shape {
        let path: CGPath
        var fill: IconPaint?, stroke: IconPaint?
        var fillAlpha = 1.0, strokeAlpha = 1.0, strokeWidth = 0.0, miter = 4.0
        var evenOdd = false
        var cap = CGLineCap.butt, join = CGLineJoin.miter
        init(path: CGPath) { self.path = path }
    }
    indirect enum Part {
        case shape(Shape)
        /// Everything after it in the same group is only seen inside this outline.
        case clip(CGPath)
        case group(CGAffineTransform, [Part])
    }
    let size: CGSize, alpha: Double, tint: UInt32?, parts: [Part]
}

indirect enum IconDrawing {
    struct Layer {
        let drawing: IconDrawing, edges: IconEdges, width: Double?, height: Double?
    }
    case color(UInt32)
    /// - dp: the longer side, when it is to be drawn at its own size in the middle.
    case picture(CGImage, dp: Double?)
    case vector(IconVector)
    case tinted(IconDrawing, UInt32)
    case inset(IconDrawing, IconEdges)
    case layers([Layer])
    case shape(IconPaint, oval: Bool, radius: Double)
    case adaptive(back: IconDrawing?, front: IconDrawing?)
}

// MARK: - Drawing it

enum IconPainter {
    static let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// A PNG, WebP or JPEG, if its size is sensible. Its size is read before anything is unpacked.
    static func picture(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?, ["public.png", "org.webmproject.webp", "public.jpeg"].contains(type),
              let about = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = about[kCGImagePropertyPixelWidth] as? Int, let height = about[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 4096, height <= 4096 else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 768,
                       kCGImageSourceShouldCacheImmediately: true] as [CFString: Any]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func canvas(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func icon(_ drawing: IconDrawing, size: Int) -> ApkIconReader.Icon? {
        guard let context = canvas(size, size) else { return nil }
        context.interpolationQuality = .high
        // Android counts from the top.
        context.translateBy(x: 0, y: CGFloat(size))
        context.scaleBy(x: 1, y: -1)
        let whole = CGRect(x: 0, y: 0, width: size, height: size)
        var isAdaptive = false
        if case .adaptive = drawing { isAdaptive = true }
        let until = worked() + mostWork
        draw(drawing, in: whole, dp: whole.width / (isAdaptive ? 72 : 48), until, context)
        guard worked() < until, let image = context.makeImage(), let data = context.data else { return nil }
        // Nothing there, or nothing in the corners?
        let pixels = data.bindMemory(to: UInt8.self, capacity: size * size * 4)
        func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * size + x) * 4 + 3] }
        let steps = stride(from: size / 32, to: size, by: max(1, size / 16))
        guard steps.contains(where: { y in steps.contains { alpha($0, y) > 20 } }) else { return nil }
        let near = size / 40, far = size - 1 - near
        let corners = [alpha(near, near), alpha(far, near), alpha(near, far), alpha(far, far)]
        return .init(image: image, fillsSquare: isAdaptive || corners.allSatisfy { $0 > 250 })
    }

    /// Seconds of work for one icon. The ones people have take a small part of one; a drawing made to be slow
    /// would otherwise keep the Mac busy for minutes.
    private static let mostWork = 2.0
    /// Counts this thread's own work, so a busy Mac doesn't cost anybody an icon.
    private static func worked() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }

    static func cgColor(_ argb: UInt32, alpha: Double = 1) -> CGColor {
        func part(_ shift: UInt32) -> CGFloat { CGFloat(argb >> shift & 0xFF) / 255 }
        return CGColor(colorSpace: space, components: [part(16), part(8), part(0), part(24) * alpha]) ?? CGColor(gray: 0, alpha: 0)
    }

    private static func draw(_ drawing: IconDrawing, in rect: CGRect, dp: CGFloat, _ until: Double, _ context: CGContext) {
        guard rect.width > 0, rect.height > 0, rect.width < 1e5, rect.height < 1e5, worked() < until else { return }
        switch drawing {
        case .color(let color):
            context.setFillColor(cgColor(color))
            context.fill(rect)
        case .picture(let image, let size):
            var place = rect
            if let size {
                let scale = size * dp / CGFloat(max(image.width, image.height, 1))
                let width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
                place = CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
            }
            context.saveGState()
            context.translateBy(x: place.minX, y: place.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: place.size))
            context.restoreGState()
        case .tinted(let inner, let color):
            tinted(color, in: rect, context) { draw(inner, in: rect, dp: dp, until, context) }
        case .inset(let inner, let edges):
            draw(inner, in: inside(rect, edges, dp), dp: dp, until, context)
        case .layers(let layers):
            for layer in layers {
                var place = inside(rect, layer.edges, dp)
                if let width = layer.width, let height = layer.height, width > 0, height > 0 {
                    place = CGRect(x: place.midX - width * dp / 2, y: place.midY - height * dp / 2, width: width * dp, height: height * dp)
                }
                draw(layer.drawing, in: place, dp: dp, until, context)
            }
        case .shape(let paint, let oval, let radius):
            let round = min(max(CGFloat(radius) * dp, 0), min(rect.width, rect.height) / 2)
            let path = oval ? CGPath(ellipseIn: rect, transform: nil) : CGPath(roundedRect: rect, cornerWidth: round, cornerHeight: round, transform: nil)
            fill(path, with: paint, alpha: 1, evenOdd: false, box: rect, inVector: false, context)
        case .adaptive(let back, let front):
            // Both layers are 108 wide and only the 72 in the middle are ever seen; the rest is room to move.
            let layer = rect.insetBy(dx: -rect.width / 4, dy: -rect.height / 4)
            context.saveGState()
            context.clip(to: rect)
            context.setFillColor(cgColor(0xFFFF_FFFF))
            context.fill(rect)
            if let back { draw(back, in: layer, dp: layer.width / 108, until, context) }
            if let front { draw(front, in: layer, dp: layer.width / 108, until, context) }
            context.restoreGState()
        case .vector(let vector):
            context.saveGState()
            context.clip(to: rect)
            let content = {
                context.translateBy(x: rect.minX, y: rect.minY)
                context.scaleBy(x: rect.width / vector.size.width, y: rect.height / vector.size.height)
                parts(vector.parts, box: CGRect(origin: .zero, size: vector.size), until, context)
            }
            if vector.alpha < 1 { context.setAlpha(vector.alpha) }
            if let tint = vector.tint { tinted(tint, in: rect, context, content) }
            else if vector.alpha < 1 {
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                content()
                context.endTransparencyLayer()
            } else { content() }
            context.restoreGState()
        }
    }

    private static func inside(_ rect: CGRect, _ edges: IconEdges, _ dp: CGFloat) -> CGRect {
        let left = edges.left.points(of: rect.width, dp: dp), right = edges.right.points(of: rect.width, dp: dp)
        let top = edges.top.points(of: rect.height, dp: dp), bottom = edges.bottom.points(of: rect.height, dp: dp)
        return CGRect(x: rect.minX + left, y: rect.minY + top, width: max(0, rect.width - left - right), height: max(0, rect.height - top - bottom))
    }

    /// Everything drawn inside becomes this colour; only its shape stays.
    private static func tinted(_ color: UInt32, in rect: CGRect, _ context: CGContext, _ content: () -> Void) {
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.saveGState()
        content()
        context.restoreGState()
        context.setBlendMode(.sourceIn)
        context.setFillColor(cgColor(color))
        context.fill(rect)
        context.endTransparencyLayer()
    }

    private static func parts(_ parts: [IconVector.Part], box: CGRect, _ until: Double, _ context: CGContext) {
        context.saveGState()
        for part in parts where worked() < until {
            switch part {
            case .clip(let path):
                context.addPath(path)
                context.clip()
            case .group(let place, let inner):
                guard abs(place.a * place.d - place.b * place.c) > 1e-9 else { continue } // squashed to nothing
                context.saveGState()
                context.concatenate(place)
                self.parts(inner, box: box, until, context)
                context.restoreGState()
            case .shape(let shape):
                if let paint = shape.fill { fill(shape.path, with: paint, alpha: shape.fillAlpha, evenOdd: shape.evenOdd, box: box, inVector: true, context) }
                if let paint = shape.stroke, shape.strokeWidth > 0, IconPath.work(shape.path) <= IconPath.mostWork / 3 {
                    context.setLineWidth(shape.strokeWidth)
                    context.setLineCap(shape.cap)
                    context.setLineJoin(shape.join)
                    context.setMiterLimit(shape.miter)
                    switch paint {
                    case .color(let color):
                        context.addPath(shape.path)
                        context.setStrokeColor(cgColor(color, alpha: shape.strokeAlpha))
                        context.strokePath()
                    case .gradient:
                        let line = shape.path.copy(strokingWithWidth: shape.strokeWidth, lineCap: shape.cap, lineJoin: shape.join, miterLimit: shape.miter)
                        fill(line, with: paint, alpha: shape.strokeAlpha, evenOdd: false, box: box, inVector: true, context)
                    }
                }
            }
        }
        context.restoreGState()
    }

    private static func fill(_ path: CGPath, with paint: IconPaint, alpha: Double, evenOdd: Bool, box: CGRect, inVector: Bool, _ context: CGContext) {
        let rule: CGPathFillRule = evenOdd ? .evenOdd : .winding
        switch paint {
        case .color(let color):
            context.addPath(path)
            context.setFillColor(cgColor(color, alpha: alpha))
            context.fillPath(using: rule)
        case .gradient(let gradient):
            let stops = gradient.stops.sorted { $0.at < $1.at }
            guard let colors = CGGradient(colorsSpace: space, colors: stops.map { cgColor($0.color, alpha: alpha) } as CFArray,
                                          locations: stops.map { CGFloat($0.at) }) else { return }
            let options: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            context.saveGState()
            context.addPath(path)
            context.clip(using: rule)
            if gradient.isRadial {
                // In a drawing the numbers are places in it; in a plain shape they are parts of its size.
                let center = gradient.center.map { inVector ? $0 : CGPoint(x: box.minX + $0.x * box.width, y: box.minY + $0.y * box.height) }
                    ?? CGPoint(x: box.midX, y: box.midY)
                let radius = max(CGFloat(gradient.radius ?? 0), 0)
                context.drawRadialGradient(colors, startCenter: center, startRadius: 0, endCenter: center,
                                           endRadius: radius > 0 ? radius : max(box.width, box.height) / 2, options: options)
            } else {
                var start = gradient.start ?? CGPoint(x: box.minX, y: box.midY), end = gradient.end ?? CGPoint(x: box.maxX, y: box.midY)
                if !inVector { // an angle: 0 is left to right, 90 is bottom to top
                    let turn = gradient.angle * .pi / 180
                    let way = CGVector(dx: cos(turn) * box.width / 2, dy: -sin(turn) * box.height / 2)
                    start = CGPoint(x: box.midX - way.dx, y: box.midY - way.dy)
                    end = CGPoint(x: box.midX + way.dx, y: box.midY + way.dy)
                }
                context.drawLinearGradient(colors, start: start, end: end, options: options)
            }
            context.restoreGState()
        }
    }
}

// MARK: - Paths

/// Reads the outline of a drawing ("M12,2 L22,22 z"), the way SVG and Android write it.
enum IconPath {
    static let mostSteps = 60_000, mostWork = 12_000

    /// How much work a path is to draw: a curve counts as much as four lines.
    static func work(_ path: CGPath) -> Int {
        var work = 0
        path.applyWithBlock { work += [.addCurveToPoint, .addQuadCurveToPoint].contains($0.pointee.type) ? 4 : 1 }
        return work
    }

    static func path(_ text: String) -> CGPath? {
        var numbers = Numbers(text)
        let path = CGMutablePath()
        var here = CGPoint.zero, start = CGPoint.zero
        var lastCubic: CGPoint?, lastQuad: CGPoint?
        var command: UInt8 = 0
        var steps = 0
        while let next = numbers.command(after: command) {
            steps += 1
            guard steps <= mostSteps else { return nil }
            command = next
            let relative = command >= 97 // a small letter counts from where the pen is
            let base = relative ? here : .zero
            func point() -> CGPoint? {
                guard let x = numbers.next(), let y = numbers.next() else { return nil }
                return CGPoint(x: base.x + x, y: base.y + y)
            }
            var cubic: CGPoint?, quad: CGPoint?
            if command | 32 != UInt8(ascii: "m"), path.isEmpty { path.move(to: here) }
            switch command | 32 {
            case UInt8(ascii: "m"):
                guard let to = point() else { return finished(path) }
                path.move(to: to)
                (here, start) = (to, to)
                command = relative ? UInt8(ascii: "l") : UInt8(ascii: "L") // more pairs after it are lines
            case UInt8(ascii: "l"):
                guard let to = point() else { return finished(path) }
                path.addLine(to: to)
                here = to
            case UInt8(ascii: "h"):
                guard let x = numbers.next() else { return finished(path) }
                here.x = base.x + x
                path.addLine(to: here)
            case UInt8(ascii: "v"):
                guard let y = numbers.next() else { return finished(path) }
                here.y = base.y + y
                path.addLine(to: here)
            case UInt8(ascii: "c"):
                guard let a = point(), let b = point(), let to = point() else { return finished(path) }
                path.addCurve(to: to, control1: a, control2: b)
                (here, cubic) = (to, b)
            case UInt8(ascii: "s"):
                guard let b = point(), let to = point() else { return finished(path) }
                path.addCurve(to: to, control1: mirrored(lastCubic, at: here), control2: b)
                (here, cubic) = (to, b)
            case UInt8(ascii: "q"):
                guard let a = point(), let to = point() else { return finished(path) }
                path.addQuadCurve(to: to, control: a)
                (here, quad) = (to, a)
            case UInt8(ascii: "t"):
                guard let to = point() else { return finished(path) }
                let a = mirrored(lastQuad, at: here)
                path.addQuadCurve(to: to, control: a)
                (here, quad) = (to, a)
            case UInt8(ascii: "a"):
                guard let rx = numbers.next(), let ry = numbers.next(), let turn = numbers.next(), let large = numbers.flag(),
                      let sweep = numbers.flag(), let to = point() else { return finished(path) }
                arc(path, from: here, to: to, rx: abs(rx), ry: abs(ry), turn: turn * .pi / 180, large: large, sweep: sweep)
                here = to
            case UInt8(ascii: "z"):
                path.closeSubpath()
                here = start
            default: return finished(path)
            }
            (lastCubic, lastQuad) = (cubic, quad)
        }
        return finished(path)
    }

    /// Android draws what it understood up to a mistake; so does this.
    private static func finished(_ path: CGMutablePath) -> CGPath? {
        guard !path.isEmpty else { return nil }
        let box = path.boundingBox
        return box.width.isFinite && box.height.isFinite && box.width + box.height > 0 && work(path) <= mostWork ? path : nil
    }

    private static func mirrored(_ control: CGPoint?, at here: CGPoint) -> CGPoint {
        control.map { CGPoint(x: 2 * here.x - $0.x, y: 2 * here.y - $0.y) } ?? here
    }

    /// An arc of an ellipse, as SVG describes it, drawn as curves of a quarter turn at most.
    private static func arc(_ path: CGMutablePath, from: CGPoint, to: CGPoint, rx: CGFloat, ry: CGFloat, turn: CGFloat, large: Bool, sweep: Bool) {
        guard rx > 0, ry > 0, from != to else { return path.addLine(to: to) }
        var rx = rx, ry = ry
        let c = cos(turn), s = sin(turn)
        let dx = (from.x - to.x) / 2, dy = (from.y - to.y) / 2
        let x = c * dx + s * dy, y = -s * dx + c * dy
        let tooSmall = x * x / (rx * rx) + y * y / (ry * ry)
        if tooSmall > 1 { rx *= sqrt(tooSmall); ry *= sqrt(tooSmall) }
        let under = rx * rx * y * y + ry * ry * x * x
        guard under > 0, under.isFinite else { return path.addLine(to: to) }
        let factor = (large == sweep ? -1 : 1) * sqrt(max(0, (rx * rx * ry * ry - under) / under))
        let cx = factor * rx * y / ry, cy = -factor * ry * x / rx
        let center = CGPoint(x: c * cx - s * cy + (from.x + to.x) / 2, y: s * cx + c * cy + (from.y + to.y) / 2)
        let first = atan2((y - cy) / ry, (x - cx) / rx)
        var way = atan2((-y - cy) / ry, (-x - cx) / rx) - first
        if sweep, way < 0 { way += 2 * .pi } else if !sweep, way > 0 { way -= 2 * .pi }
        guard way.isFinite, first.isFinite else { return path.addLine(to: to) }
        let pieces = max(1, Int((abs(way) / (.pi / 2)).rounded(.up)))
        let step = way / CGFloat(pieces), reach = 4 / 3 * tan(step / 4)
        func place(_ a: CGFloat, _ b: CGFloat) -> CGPoint {
            CGPoint(x: center.x + c * rx * a - s * ry * b, y: center.y + s * rx * a + c * ry * b)
        }
        for piece in 0..<pieces {
            let a = first + CGFloat(piece) * step, b = a + step
            path.addCurve(to: piece == pieces - 1 ? to : place(cos(b), sin(b)), control1: place(cos(a) - reach * sin(a), sin(a) + reach * cos(a)),
                          control2: place(cos(b) + reach * sin(b), sin(b) - reach * cos(b)))
        }
    }

    /// The numbers of a path: "1-2" is two of them, ".5.5" too, and the two flags of an arc may stick together.
    private struct Numbers {
        private let text: [UInt8]
        private var at = 0
        init(_ text: String) { self.text = Array(text.utf8) }

        private mutating func skip() {
            while at < text.count, text[at] <= 32 || text[at] == UInt8(ascii: ",") { at += 1 }
        }

        /// The next letter, or the one before it again when numbers follow directly.
        mutating func command(after last: UInt8) -> UInt8? {
            skip()
            guard at < text.count else { return nil }
            let byte = text[at], letter = byte | 32
            if (97...122).contains(letter), letter != UInt8(ascii: "e") {
                at += 1
                return byte
            }
            return last == 0 || last | 32 == UInt8(ascii: "z") ? nil : last
        }

        mutating func flag() -> Bool? {
            skip()
            guard at < text.count, text[at] == 48 || text[at] == 49 else { return nil }
            at += 1
            return text[at - 1] == 49
        }

        mutating func next() -> CGFloat? {
            skip()
            let begin = at
            func isDigit(_ index: Int) -> Bool { index < text.count && (48...57).contains(text[index]) }
            if at < text.count, text[at] == UInt8(ascii: "-") || text[at] == UInt8(ascii: "+") { at += 1 }
            while isDigit(at) { at += 1 }
            if at < text.count, text[at] == UInt8(ascii: ".") {
                at += 1
                while isDigit(at) { at += 1 }
            }
            if at < text.count, text[at] | 32 == UInt8(ascii: "e") {
                let sign = at + 1 < text.count && (text[at + 1] == UInt8(ascii: "-") || text[at + 1] == UInt8(ascii: "+")) ? 1 : 0
                if isDigit(at + 1 + sign) {
                    at += 1 + sign
                    while isDigit(at) { at += 1 }
                }
            }
            guard at > begin, at - begin < 64, let value = Double(String(decoding: text[begin..<at], as: UTF8.self)),
                  value.isFinite, abs(value) < 1e9 else { return nil }
            return CGFloat(value)
        }
    }
}
