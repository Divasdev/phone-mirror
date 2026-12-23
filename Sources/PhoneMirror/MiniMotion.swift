import CoreGraphics
import Foundation

/// The sums behind Mini Mirror: its size, the corner it belongs to, and the spring that takes it there.
/// No windows in here, so all of it can be tested.
enum MiniCorner: String, CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight
    var isTop: Bool { self == .topLeft || self == .topRight }
    var isLeft: Bool { self == .topLeft || self == .bottomLeft }

    init(top: Bool, left: Bool) { self = top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight) }
}

/// Where Mini Mirror rests: a corner of a display, and how long its longer side is. Turning the phone turns the
/// picture and leaves this alone.
struct MiniPlace: Equatable {
    var screen = 0
    var corner = MiniCorner.bottomRight
    var length: CGFloat = 440

    static let margin: CGFloat = 14, narrowest: CGFloat = 164, shortest: CGFloat = 260

    /// The size of the picture when its longer side is `length`.
    static func size(_ length: CGFloat, picture: CGSize) -> CGSize {
        let long = max(picture.width, picture.height)
        guard long > 0, picture.width > 0, picture.height > 0 else { return CGSize(width: length * 0.45, height: length) }
        return CGSize(width: (picture.width / long * length).rounded(), height: (picture.height / long * length).rounded())
    }

    /// Not so small that the buttons don't fit, not bigger than the display.
    static func allowed(_ length: CGFloat, picture: CGSize, on screen: CGRect, strip: CGFloat) -> CGFloat {
        let shape = size(1000, picture: picture)
        let smallest = max(shortest, narrowest * 1000 / max(shape.width, 1))
        let biggest = min((screen.width - 2 * margin) * 1000 / max(shape.width, 1), (screen.height - 2 * margin - strip) * 1000 / max(shape.height, 1))
        return min(max(length, smallest), max(biggest, 100))
    }

    /// The picture's place (AppKit's way: counted from the bottom left).
    static func frame(_ size: CGSize, in corner: MiniCorner, of screen: CGRect) -> CGRect {
        CGRect(x: corner.isLeft ? screen.minX + margin : screen.maxX - margin - size.width,
               y: corner.isTop ? screen.maxY - margin - size.height : screen.minY + margin, width: size.width, height: size.height)
    }

    /// Where a window that is let go with this speed (points per second) is heading: the display and the corner.
    static func heading(_ frame: CGRect, velocity: CGVector, screens: [CGRect], pointer: CGPoint) -> (screen: Int, corner: MiniCorner) {
        let reach = 0.22 // seconds: how far a throw carries
        let end = CGPoint(x: frame.midX + velocity.dx * reach, y: frame.midY + velocity.dy * reach)
        func distance(_ screen: CGRect, _ point: CGPoint) -> CGFloat {
            hypot(max(screen.minX - point.x, 0, point.x - screen.maxX), max(screen.minY - point.y, 0, point.y - screen.maxY))
        }
        func nearest(_ point: CGPoint) -> Int { screens.indices.min { distance(screens[$0], point) < distance(screens[$1], point) } ?? 0 }
        // To another display only when it is thrown well into it; at the edge the one under the pointer counts.
        let aimed = nearest(end)
        let index = screens.indices.contains(aimed) && screens[aimed].insetBy(dx: 40, dy: 0).contains(end) ? aimed : nearest(pointer)
        guard screens.indices.contains(index) else { return (0, .bottomRight) }
        return (index, MiniCorner(top: end.y > screens[index].midY, left: end.x < screens[index].midX))
    }

    // MARK: Remembered, for every arrangement of displays

    static let key = "miniMirrorPlaces", most = 8

    /// A name for the displays as they are now, made of their sizes and places: "1440x900+0+0 1920x1080-1920+0".
    static func arrangement(_ screens: [CGRect]) -> String {
        screens.map { String(format: "%.0fx%.0f%+.0f%+.0f", $0.width, $0.height, $0.minX, $0.minY) }.joined(separator: " ")
    }

    static func saved(_ defaults: UserDefaults, arrangement: String, screens: Int) -> MiniPlace {
        let all = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        // For displays it wasn't used with yet: the same size and corner as last time, on the main one.
        guard let text = all[arrangement] ?? all["last"] else { return MiniPlace() }
        let parts = text.split(separator: ",")
        guard parts.count == 3, let screen = Int(parts[0]), let corner = MiniCorner(rawValue: String(parts[1])),
              let length = Double(parts[2]), length.isFinite, (100...5000).contains(length) else { return MiniPlace() }
        return MiniPlace(screen: all[arrangement] != nil && (0..<screens).contains(screen) ? screen : 0, corner: corner, length: length)
    }

    func save(_ defaults: UserDefaults, arrangement name: String) {
        var all = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        let text = "\(screen),\(corner.rawValue),\(Int(length.rounded()))"
        if all[name] == nil, all.count > Self.most, let any = all.keys.filter({ $0 != "last" }).sorted().first { all[any] = nil }
        all[name] = text
        all["last"] = text
        defaults.set(all, forKey: Self.key)
    }
}

/// A spring that can be caught and thrown at any moment: it always starts from where the window is and how fast it
/// moves. It swings a little past its goal and settles in about a third of a second.
struct MiniSpring {
    var position: CGPoint, velocity: CGVector
    var goal: CGPoint
    static let stiffness = 260.0, damping = 26.0 // 0.8 of what would stop it from swinging at all

    mutating func step(_ seconds: Double) {
        // In small steps, so that a slow display or a hiccup can't make it explode.
        var left = min(max(seconds, 0), 0.1)
        while left > 0 {
            let dt = min(left, 1.0 / 240)
            velocity.dx += (Self.stiffness * (goal.x - position.x) - Self.damping * velocity.dx) * dt
            velocity.dy += (Self.stiffness * (goal.y - position.y) - Self.damping * velocity.dy) * dt
            position.x += velocity.dx * dt
            position.y += velocity.dy * dt
            left -= dt
        }
    }

    var isAtRest: Bool { hypot(goal.x - position.x, goal.y - position.y) < 0.4 && hypot(velocity.dx, velocity.dy) < 8 }
}

/// How fast the pointer moved in the last moments of a drag.
struct MiniThrow {
    private var samples: [(time: TimeInterval, point: CGPoint)] = []

    mutating func add(_ point: CGPoint, at time: TimeInterval) {
        samples.append((time, point))
        samples.removeAll { time - $0.time > 0.1 }
    }

    /// Points per second. Zero when the pointer rested before letting go.
    func velocity(at time: TimeInterval) -> CGVector {
        guard let first = samples.first, let last = samples.last, time - last.time < 0.06, last.time - first.time > 0.008 else { return .zero }
        let span = last.time - first.time
        func limited(_ value: CGFloat) -> CGFloat { min(max(value / span, -6000), 6000) }
        return CGVector(dx: limited(last.point.x - first.point.x), dy: limited(last.point.y - first.point.y))
    }
}
