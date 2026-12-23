import Foundation

/// Reads the two binary formats inside an Android app that lead to its icon: compiled XML files
/// (AndroidManifest.xml, drawables) and the resource table (resources.arsc).
///
/// All of it comes from an app on the phone, so all of it is untrusted: every offset is checked before it is
/// used, nothing is believed about lengths, and there are limits on depth and amounts. A damaged or hostile
/// file ends in "no icon", never in a crash or an endless loop. (The formats: AOSP's ResourceTypes.h.)
struct ApkBytes {
    let bytes: [UInt8]
    init(_ data: Data) { bytes = [UInt8](data) }

    var count: Int { bytes.count }
    private func fits(_ at: Int, _ length: Int) -> Bool { at >= 0 && length >= 0 && at <= bytes.count - length }

    func u8(_ at: Int) -> Int? { fits(at, 1) ? Int(bytes[at]) : nil }
    func u16(_ at: Int) -> Int? { fits(at, 2) ? Int(bytes[at]) | Int(bytes[at + 1]) << 8 : nil }
    func u32(_ at: Int) -> UInt32? {
        guard fits(at, 4) else { return nil }
        return UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
    }
    /// A length or an offset. More than two gigabytes is never right.
    func int(_ at: Int) -> Int? { u32(at).flatMap { $0 < 0x8000_0000 ? Int($0) : nil } }

    /// The header every piece starts with. nil when it reaches beyond `end` or is too small to make progress.
    func chunk(_ at: Int, end: Int) -> (type: Int, header: Int, end: Int)? {
        guard let type = u16(at), let header = u16(at + 2), let size = int(at + 4),
              header >= 8, size >= header, at + size <= min(end, count) else { return nil }
        return (type, header, at + size)
    }
}

/// The list of texts at the start of both formats. Texts are only decoded when somebody asks for one.
/// Used by one reader at a time.
final class ApkStrings {
    private let file: ApkBytes
    private let offsets: Int, start: Int, end: Int, utf8: Bool
    let count: Int

    /// The longest text that is ever used: a vector's path can be long, everything else is short. And how much
    /// is decoded in all: a small file could name the same long text a million times.
    static let longest = 200_000, most = 16_000_000
    private var known: [Int: String] = [:]
    private var decoded = 0

    init?(_ file: ApkBytes, at: Int, end: Int) {
        guard let chunk = file.chunk(at, end: end), chunk.type == 0x0001, chunk.header >= 28,
              let count = file.int(at + 8), let flags = file.u32(at + 16), let start = file.int(at + 20),
              count <= (chunk.end - at - chunk.header) / 4, at + start <= chunk.end else { return nil }
        self.file = file
        self.count = count
        self.start = at + start
        self.end = chunk.end
        offsets = at + chunk.header
        utf8 = flags & 0x100 != 0
    }

    subscript(index: Int) -> String? {
        if let text = known[index] { return text }
        guard decoded < Self.most, let text = read(index) else { return nil }
        decoded += text.utf8.count + 16
        known[index] = text
        return text
    }

    private func read(_ index: Int) -> String? {
        guard index >= 0, index < count, let offset = file.int(offsets + index * 4) else { return nil }
        var at = start + offset
        if utf8 {
            // Two lengths: in UTF-16 units (not needed), then in bytes. Above 127 each takes two bytes.
            guard let first = file.u8(at) else { return nil }
            at += first & 0x80 != 0 ? 2 : 1
            guard var length = file.u8(at) else { return nil }
            at += 1
            if length & 0x80 != 0 {
                guard let more = file.u8(at) else { return nil }
                length = (length & 0x7F) << 8 | more
                at += 1
            }
            guard at + length <= end else { return nil }
            return String(decoding: file.bytes[at..<(at + length)], as: UTF8.self)
        }
        guard var length = file.u16(at) else { return nil }
        at += 2
        if length & 0x8000 != 0 {
            guard let more = file.u16(at) else { return nil }
            length = (length & 0x7FFF) << 16 | more
            at += 2
        }
        guard length <= Self.longest, at + length * 2 <= end else { return nil }
        let units = (0..<length).map { UInt16(file.bytes[at + $0 * 2]) | UInt16(file.bytes[at + $0 * 2 + 1]) << 8 }
        return String(decoding: units, as: UTF16.self)
    }
}

/// One value, as both formats store it.
enum ApkValue: Equatable {
    case reference(UInt32)
    case string(String)
    case number(Double)
    /// In dp. (sp, pt and so on don't occur in icons.)
    case dimension(Double)
    /// 1 is 100 %.
    case fraction(Double)
    case color(UInt32) // ARGB
    /// A colour or drawable from the app's theme, which only exists on the phone.
    case theme

    init?(type: Int, data: UInt32, strings: ApkStrings?) {
        switch type {
        case 0x01, 0x07: self = .reference(data)
        case 0x02, 0x08: self = .theme
        case 0x03:
            guard let text = strings?[Int(data)] else { return nil }
            self = .string(text)
        case 0x04:
            let value = Double(Float(bitPattern: data))
            guard value.isFinite else { return nil }
            self = .number(value)
        case 0x05: self = .dimension(Self.complex(data) * (data & 0xF == 0 ? 1.0 / 3 : 1)) // px (xxhdpi) or dp
        case 0x06: self = .fraction(Self.complex(data))
        case 0x10, 0x11: self = .number(Double(Int32(bitPattern: data)))
        case 0x12: self = .number(data == 0 ? 0 : 1)
        case 0x1C...0x1F: self = .color(data)
        default: return nil
        }
    }

    /// 24 bits of number and two bits that say where its point is.
    private static func complex(_ data: UInt32) -> Double {
        let scale = [1.0 / 256, 1.0 / 32768, 1.0 / 8_388_608, 1.0 / 2_147_483_648][Int(data >> 4 & 3)]
        return Double(Int32(bitPattern: data & 0xFFFF_FF00)) * scale
    }

    var number: Double? {
        switch self {
        case .number(let value), .dimension(let value), .fraction(let value): return value
        default: return nil
        }
    }
}

/// A compiled XML file, as a tree.
final class ApkXML {
    let name: String
    private(set) var attributes: [String: ApkValue] = [:]
    private(set) var children: [ApkXML] = []

    static let deepest = 40, mostElements = 60_000, mostAttributes = 200

    init(name: String, attributes: [String: ApkValue] = [:], children: [ApkXML] = []) {
        self.name = name
        self.attributes = attributes
        self.children = children
    }

    subscript(_ attribute: String) -> ApkValue? { attributes[attribute] }
    func number(_ attribute: String) -> Double? { attributes[attribute]?.number }
    /// For choices ("the second one"). A file can hold 1e38 there, and turning that into a whole number would end the app.
    func choice(_ attribute: String) -> Int? { number(attribute).flatMap { Int(exactly: $0.rounded(.towardZero)) } }

    static func parse(_ data: Data) -> ApkXML? {
        let file = ApkBytes(data)
        guard let whole = file.chunk(0, end: file.count), whole.type == 0x0003 else { return nil }
        var strings: ApkStrings?
        var ids: [UInt32] = []
        var root: ApkXML?
        var open: [ApkXML] = []
        var elements = 0
        var at = whole.header
        while at < whole.end, let chunk = file.chunk(at, end: whole.end) {
            switch chunk.type {
            case 0x0001:
                if strings == nil { strings = ApkStrings(file, at: at, end: chunk.end) }
            case 0x0180: // which attribute each of the first texts is, by number
                ids = stride(from: at + chunk.header, to: min(chunk.end, at + chunk.header + 40_000), by: 4).compactMap { file.u32($0) }
            case 0x0102:
                elements += 1
                guard let strings, elements <= mostElements, open.count < deepest else { return nil }
                let start = at + chunk.header
                guard let name = file.int(start + 4).flatMap({ strings[$0] }), let first = file.u16(start + 8),
                      let size = file.u16(start + 10), let count = file.u16(start + 12), size >= 20 || count == 0 else { return nil }
                let element = ApkXML(name: name)
                for index in 0..<min(count, mostAttributes) {
                    let field = start + first + index * size
                    guard field + 20 <= chunk.end, let key = file.int(field + 4), let type = file.u8(field + 15),
                          let data = file.u32(field + 16) else { break }
                    let known = key < ids.count ? attributeNames[ids[key]] : nil
                    guard let label = known ?? strings[key], let value = ApkValue(type: type, data: data, strings: strings) else { continue }
                    element.attributes[label] = value
                }
                if let parent = open.last { parent.children.append(element) } else if root == nil { root = element } else { return root }
                open.append(element)
            case 0x0103:
                if !open.isEmpty { open.removeLast() }
            default: break
            }
            at = chunk.end
        }
        return root
    }

    /// Android's own numbers for the attributes icons use (AOSP: public-final.xml). Some apps leave the names out.
    private static let attributeNames: [UInt32: String] = [
        0x01010002: "icon", 0x0101000e: "enabled", 0x0101052c: "roundIcon", 0x01010003: "name", 0x01010199: "drawable", 0x010101a5: "color",
        0x01010159: "width", 0x01010155: "height", 0x01010402: "viewportWidth", 0x01010403: "viewportHeight", 0x01010121: "tint",
        0x0101031f: "alpha", 0x01010405: "pathData", 0x01010404: "fillColor", 0x01010406: "strokeColor", 0x01010407: "strokeWidth",
        0x010104cc: "fillAlpha", 0x010104cb: "strokeAlpha", 0x0101051e: "fillType", 0x0101040b: "strokeLineCap",
        0x0101040c: "strokeLineJoin", 0x0101040d: "strokeMiterLimit", 0x01010326: "rotation", 0x010101b5: "pivotX",
        0x010101b6: "pivotY", 0x01010324: "scaleX", 0x01010325: "scaleY", 0x0101045a: "translateX", 0x0101045b: "translateY",
        0x010101b7: "insetLeft", 0x010101b8: "insetRight", 0x010101b9: "insetTop", 0x010101ba: "insetBottom", 0x010104b5: "inset",
        0x01010119: "src", 0x010100af: "gravity", 0x0101019d: "startColor", 0x0101019e: "endColor", 0x0101020b: "centerColor",
        0x010101a1: "type", 0x010101a0: "angle", 0x01010510: "startX", 0x01010511: "startY", 0x01010512: "endX", 0x01010513: "endY",
        0x010101a2: "centerX", 0x010101a3: "centerY", 0x010101a4: "gradientRadius", 0x01010514: "offset", 0x010101ad: "left",
        0x010101ae: "top", 0x010101af: "right", 0x010101b0: "bottom", 0x0101019a: "shape", 0x010101a8: "radius",
        0x010101b3: "fromDegrees",
    ]

    /// The numbers of the app's icons, the best first: the one of the entry on the home screen, then the app's own.
    func iconNumbers() -> [UInt32] {
        guard name == "manifest", let app = children.first(where: { $0.name == "application" }) else { return [] }
        func icon(_ element: ApkXML) -> UInt32? {
            for key in ["icon", "roundIcon"] { if case .reference(let id)? = element[key], id != 0 { return id } }
            return nil
        }
        let onHomeScreen = app.children.filter { element in
            guard element.name == "activity" || element.name == "activity-alias" else { return false }
            return element.children.contains { filter in
                filter.name == "intent-filter" && filter.children.contains { $0["name"] == .string("android.intent.category.LAUNCHER") }
            }
        }
        // Apps that let people choose an icon have many of these entries, and only one is switched on.
        let entry = onHomeScreen.first { $0.attributes["enabled"] != .number(0) }
        return [entry.flatMap(icon), icon(app)].compactMap { $0 }
    }
}

/// The resource table: what a number such as 0x7F0D0003 stands for, in every variant (screen density, language…).
struct ApkTable {
    struct Entry: Equatable {
        let value: ApkValue
        /// 0 for "any". 0xFFFE: not a picture but a drawing for every density. 0xFFFF: a picture that is never scaled.
        let density: Int
        let version: Int
        /// Only for something in particular: a language, a screen, night.
        let isSpecial: Bool
    }

    private let file: ApkBytes
    private let strings: ApkStrings
    /// Package and type → where its variants are.
    private var variants: [Int: [Int]] = [:]

    init?(_ data: Data) {
        file = ApkBytes(data)
        guard let whole = file.chunk(0, end: file.count), whole.type == 0x0002,
              let strings = ApkStrings(file, at: whole.header, end: whole.end),
              let pool = file.chunk(whole.header, end: whole.end) else { return nil }
        self.strings = strings
        var at = pool.end
        var found = 0
        while at < whole.end, let package = file.chunk(at, end: whole.end) {
            if package.type == 0x0200, let id = file.int(at + 8), id < 256 {
                var inner = at + package.header
                while inner < package.end, let chunk = file.chunk(inner, end: package.end) {
                    if chunk.type == 0x0201, let type = file.u8(inner + 8) {
                        found += 1
                        guard found <= 200_000 else { return nil }
                        variants[id << 8 | type, default: []].append(inner)
                    }
                    inner = chunk.end
                }
            }
            at = package.end
        }
    }

    /// Every variant of one resource.
    func entries(_ id: UInt32) -> [Entry] {
        let index = Int(id & 0xFFFF)
        return (variants[Int(id >> 16)] ?? []).prefix(2000).compactMap { entry(index, in: $0) }
    }

    private func entry(_ index: Int, in at: Int) -> Entry? {
        guard let chunk = file.chunk(at, end: file.count), let flags = file.u8(at + 9), let count = file.int(at + 12),
              let start = file.int(at + 16) else { return nil }
        let list = at + chunk.header
        var offset: Int?
        if flags & 1 != 0 { // sparse: number and place, in pairs, sorted
            var low = 0, high = min(count, (chunk.end - list) / 4)
            while low < high {
                let middle = (low + high) / 2
                guard let key = file.u16(list + middle * 4) else { return nil }
                if key == index { offset = file.u16(list + middle * 4 + 2).map { $0 * 4 }; break }
                if key < index { low = middle + 1 } else { high = middle }
            }
        } else if index < count {
            if flags & 2 != 0 { offset = file.u16(list + index * 2).flatMap { $0 == 0xFFFF ? nil : $0 * 4 } }
            else { offset = file.int(list + index * 4) } // "none" is 0xFFFFFFFF, which `int` refuses
        }
        guard let offset else { return nil }
        let place = at + start + offset
        guard place >= list, place + 8 <= chunk.end, let entryFlags = file.u16(place + 2) else { return nil }
        let type: Int?, data: UInt32?
        if entryFlags & 8 != 0 { // compact: the value is in the entry itself
            type = entryFlags >> 8
            data = file.u32(place + 4)
        } else {
            guard entryFlags & 1 == 0, let size = file.u16(place), place + size + 8 <= chunk.end else { return nil }
            type = file.u8(place + size + 3)
            data = file.u32(place + size + 4)
        }
        guard let type, let data, let value = ApkValue(type: type, data: data, strings: strings) else { return nil }

        // What this variant is for. Older files have a shorter description: what is missing is "any".
        let config = at + 20, size = file.int(config) ?? 0
        func field(_ offset: Int, _ read: (Int) -> Int?) -> Int { offset + 2 <= size ? read(config + offset) ?? 0 : 0 }
        let isSpecial = (4..<12).contains { $0 < size && file.u8(config + $0) != 0 }   // country, network, language
            || field(12, file.u16) != 0                                                // orientation, touchscreen
            || field(28, file.u16) & 0x3FCF != 0                                       // night, television, watch, right-to-left…
        return Entry(value: value, density: field(14, file.u16), version: field(24, file.u16), isSpecial: isSpecial)
    }

    /// The variants a phone would use for an icon, the best first: a drawing made for every density with the newest
    /// version, then pictures from the sharpest down.
    static func ranked(_ entries: [Entry]) -> [Entry] {
        func rank(_ entry: Entry) -> (Int, Int, Int) {
            let density = entry.density == 0 ? 160 : entry.density
            return (entry.isSpecial ? 0 : 1, density == 0xFFFE ? 100_000 : density == 0xFFFF ? 320 : density, entry.version)
        }
        return entries.filter { $0.version <= 40 }.sorted { rank($0) > rank($1) }
    }
}
