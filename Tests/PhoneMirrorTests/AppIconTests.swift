import AppKit
import SwiftUI
import Testing
@testable import PhoneMirror

// MARK: - Building compiled Android files

/// Writes the binary formats that ApkResources.swift reads, small and correct, so that tests don't need a real app.
enum ApkMaker {
    static func le16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)] }
    static func le32(_ value: Int) -> [UInt8] { le16(value & 0xFFFF) + le16(value >> 16 & 0xFFFF) }
    static func chunk(_ type: Int, header: [UInt8] = [], _ body: [UInt8]) -> [UInt8] {
        le16(type) + le16(8 + header.count) + le32(8 + header.count + body.count) + header + body
    }

    static func strings(_ all: [String], utf8: Bool) -> [UInt8] {
        var data: [UInt8] = [], offsets: [UInt8] = []
        for text in all {
            offsets += le32(data.count)
            if utf8 {
                func length(_ count: Int) -> [UInt8] { count > 127 ? [UInt8(count >> 8 | 0x80), UInt8(count & 0xFF)] : [UInt8(count)] }
                data += length(text.utf16.count) + length(text.utf8.count) + Array(text.utf8) + [0]
            } else { data += le16(text.utf16.count) + text.utf16.flatMap { le16(Int($0)) } + [0, 0] }
        }
        while data.count % 4 != 0 { data.append(0) }
        return chunk(1, header: le32(all.count) + le32(0) + le32(utf8 ? 0x100 : 0) + le32(28 + offsets.count) + le32(0), offsets + data)
    }

    indirect enum Value {
        case ref(UInt32), text(String), float(Float), int(Int), color(UInt32), dp(Int), bool(Bool)
    }
    struct Element {
        let name: String
        let attributes: [(String, Value)]
        let children: [Element]
        init(_ name: String, _ attributes: [(String, Value)] = [], _ children: [Element] = []) {
            self.name = name
            self.attributes = attributes
            self.children = children
        }
    }

    static func raw(_ value: Value, _ index: (String) -> Int) -> (Int, Int) {
        switch value {
        case .ref(let id): return (1, Int(id))
        case .text(let text): return (3, index(text))
        case .float(let number): return (4, Int(number.bitPattern))
        case .int(let number): return (0x10, number)
        case .color(let color): return (0x1C, Int(color))
        case .dp(let number): return (5, number << 8 | 1)
        case .bool(let yes): return (0x12, yes ? 0xFFFF_FFFF : 0)
        }
    }

    static func xml(_ root: Element, utf8: Bool = false) -> Data {
        var pool: [String] = []
        func index(_ text: String) -> Int {
            if let known = pool.firstIndex(of: text) { return known }
            pool.append(text)
            return pool.count - 1
        }
        func write(_ element: Element) -> [UInt8] {
            let node = le32(1) + le32(0xFFFF_FFFF)
            var body = le32(0xFFFF_FFFF) + le32(index(element.name)) + le16(20) + le16(20) + le16(element.attributes.count) + le16(0) + le16(0) + le16(0)
            for (name, value) in element.attributes {
                let (type, data) = raw(value, index)
                body += le32(0xFFFF_FFFF) + le32(index(name)) + le32(0xFFFF_FFFF) + le16(8) + [0, UInt8(type)] + le32(data)
            }
            return chunk(0x102, header: node, body) + element.children.flatMap(write)
                + chunk(0x103, header: node, le32(0xFFFF_FFFF) + le32(index(element.name)))
        }
        let content = write(root)
        return Data(chunk(3, strings(pool, utf8: utf8) + content))
    }

    struct Variant {
        let density: Int, version: Int, value: Value
        init(density: Int = 0, version: Int = 0, value: Value) {
            self.density = density
            self.version = version
            self.value = value
        }
    }

    /// One package 0x7F with types 1, 2, 3… Each type is a list of entries, each entry a list of variants.
    static func table(_ types: [[[Variant]]], utf8: Bool = true) -> Data {
        var pool: [String] = []
        func index(_ text: String) -> Int {
            if let known = pool.firstIndex(of: text) { return known }
            pool.append(text)
            return pool.count - 1
        }
        var inside: [UInt8] = []
        for (number, entries) in types.enumerated() {
            var kinds: [(Int, Int)] = []
            for variant in entries.joined() where !kinds.contains(where: { $0 == (variant.density, variant.version) }) { kinds.append((variant.density, variant.version)) }
            for kind in kinds {
                var offsets: [UInt8] = [], data: [UInt8] = []
                for entry in entries {
                    guard let variant = entry.first(where: { ($0.density, $0.version) == kind }) else { offsets += le32(0xFFFF_FFFF); continue }
                    offsets += le32(data.count)
                    let (type, value) = raw(variant.value, index)
                    data += le16(8) + le16(0) + le32(0) + le16(8) + [0, UInt8(type)] + le32(value)
                }
                var config = [UInt8](repeating: 0, count: 64)
                config.replaceSubrange(0..<4, with: le32(64))
                config.replaceSubrange(14..<16, with: le16(kind.0))
                config.replaceSubrange(24..<26, with: le16(kind.1))
                inside += chunk(0x201, header: [UInt8(number + 1), 0, 0, 0] + le32(entries.count) + le32(84 + offsets.count) + config, offsets + data)
            }
        }
        let package = chunk(0x200, header: le32(0x7F) + [UInt8](repeating: 0, count: 256 + 20), inside)
        return Data(chunk(2, header: le32(1), strings(pool, utf8: utf8) + package))
    }

    static func manifest(icon: UInt32, entries: [Element] = [], utf8: Bool = false) -> Data {
        xml(Element("manifest", [("package", .text("com.example.a"))], [Element("application", [("icon", .ref(icon))], entries)]), utf8: utf8)
    }

    static func png(_ color: NSColor, size: Int, hole: Bool = false) -> Data {
        let context = IconPainter.canvas(size, size)!
        context.setFillColor(color.usingColorSpace(.sRGB)!.cgColor)
        let whole = CGRect(x: 0, y: 0, width: size, height: size)
        if hole { context.fillEllipse(in: whole) } else { context.fill(whole) }
        return AppIcons.png(context.makeImage()!)!
    }

    /// An app with a two-layer icon: a blue background and a white square drawn in the middle.
    static var modern: [String: Data] {
        ["AndroidManifest.xml": manifest(icon: 0x7F01_0000),
         "resources.arsc": table([
            [[Variant(density: 0xFFFE, version: 26, value: .text("res/icon.xml")), Variant(density: 480, value: .text("res/old.png"))]],
            [[Variant(value: .color(0xFF20_40C0))]],
            [[Variant(density: 0xFFFE, version: 24, value: .text("res/front.xml"))]],
         ]),
         "res/icon.xml": xml(Element("adaptive-icon", [], [Element("background", [("drawable", .ref(0x7F02_0000))]),
                                                           Element("foreground", [("drawable", .ref(0x7F03_0000))])])),
         "res/front.xml": xml(Element("vector", [("viewportWidth", .float(108)), ("viewportHeight", .float(108))], [
            Element("group", [("translateX", .float(4)), ("translateY", .float(4))], [
                Element("path", [("pathData", .text("M40,40 h20 v20 h-20 z")), ("fillColor", .color(0xFFFF_FFFF))])])])),
         "res/old.png": png(.red, size: 96)]
    }
}

private func icon(_ files: [String: Data], addOn: [String: Data]? = nil) async -> ApkIconReader.Icon? {
    await ApkIconReader(parts: addOn == nil ? 1 : 2) { part, name in part == 0 ? files[name] : addOn?[name] }.icon()
}

/// The colour at a place, counted from the top left, as parts of the whole.
private func pixel(_ image: CGImage, _ x: Double, _ y: Double) -> [Int] {
    let context = IconPainter.canvas(image.width, image.height)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = context.data!.bindMemory(to: UInt8.self, capacity: image.width * image.height * 4)
    let at = (Int(y * Double(image.height)) * image.width + Int(x * Double(image.width))) * 4
    return (0..<4).map { Int(data[at + $0]) }
}

private func near(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 6 } }

private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: - Reading

@Test func aTwoLayerIconIsPutTogether() async throws {
    let icon = try #require(await icon(ApkMaker.modern))
    #expect(icon.fillsSquare && icon.image.width == ApkIconReader.size)
    // Only the middle 72 of 108 are seen: the square from 44 to 64 is in the middle of them.
    #expect(near(pixel(icon.image, 0.5, 0.5), [255, 255, 255, 255]))
    #expect(near(pixel(icon.image, 0.1, 0.1), [0x20, 0x40, 0xC0, 255]))
    #expect(near(pixel(icon.image, 0.5, 0.2), [0x20, 0x40, 0xC0, 255]))
}

@Test func theSharpestPictureIsChosenAndTheAddOnIsAsked() async throws {
    typealias Variant = ApkMaker.Variant
    let base = ["AndroidManifest.xml": ApkMaker.manifest(icon: 0x7F01_0000, utf8: true),
                "resources.arsc": ApkMaker.table([[[Variant(density: 160, value: .text("res/m.png")), Variant(density: 240, value: .text("res/h.png"))]]], utf8: false),
                "res/m.png": ApkMaker.png(.red, size: 48), "res/h.png": ApkMaker.png(.green, size: 72)]
    let first = try #require(await icon(base))
    #expect(pixel(first.image, 0.5, 0.5)[1] > pixel(first.image, 0.5, 0.5)[0])
    let addOn = ["resources.arsc": ApkMaker.table([[[Variant(density: 480, value: .text("res/xx.png"))]]]), "res/xx.png": ApkMaker.png(.blue, size: 144, hole: true)]
    let second = try #require(await icon(base, addOn: addOn))
    #expect(pixel(second.image, 0.5, 0.5)[2] > 200)
    #expect(!second.fillsSquare && pixel(second.image, 0.02, 0.02)[3] == 0) // a round icon keeps its own shape
}

@Test func theEntryOnTheHomeScreenDecidesWhichIcon() {
    typealias Element = ApkMaker.Element
    let filter = Element("intent-filter", [], [Element("category", [("name", .text("android.intent.category.LAUNCHER"))])])
    let manifest = ApkMaker.manifest(icon: 1, entries: [
        Element("activity", [("name", .text("x")), ("icon", .ref(5))]),
        Element("activity-alias", [("icon", .ref(6)), ("enabled", .bool(false))], [filter]),
        Element("activity-alias", [("icon", .ref(7))], [filter]),
    ])
    #expect(ApkXML.parse(manifest)?.iconNumbers() == [7, 1])
}

@Test func iconsThatPointAtThemselvesEnd() async {
    typealias Element = ApkMaker.Element
    var files = ApkMaker.modern
    files["res/icon.xml"] = ApkMaker.xml(Element("layer-list", [], (0..<30).map { _ in Element("item", [("drawable", .ref(0x7F01_0000))]) }))
    files["res/old.png"] = nil
    #expect(await icon(files) == nil)
    files["resources.arsc"] = ApkMaker.table([[[1, 2, 3].map { ApkMaker.Variant(density: $0 * 160, value: .ref(0x7F01_0000)) }]])
    #expect(await icon(files) == nil)
}

@Test func outlinesAreReadLikeAndroidDoes() throws {
    func box(_ text: String) -> CGRect? { IconPath.path(text)?.boundingBoxOfPath }
    #expect(box("M10 10h20v30H10z") == CGRect(x: 10, y: 10, width: 20, height: 30))
    #expect(box("m10,10 20,0 0,30-20,0Z") == CGRect(x: 10, y: 10, width: 20, height: 30)) // pairs after "m" are lines
    #expect(box("M.5.5L1.5,1.5e0") == CGRect(x: 0.5, y: 0.5, width: 1, height: 1))
    // A circle out of two arcs, with the flags stuck together as minifiers write them.
    let circle = try #require(box("M0,10a10,10 0 1120,0a10,10 0 11-20,0z"))
    #expect(abs(circle.minX) < 0.1 && abs(circle.width - 20) < 0.1 && abs(circle.height - 20) < 0.1)
    #expect(box("M0 0C0 10 10 10 10 0S20-10 20 0")?.width == 20)
    #expect(box("M0 0Q5 10 10 0T20 0")?.width == 20)
    #expect(box("M0 0 L5 5 L oops") == CGRect(x: 0, y: 0, width: 5, height: 5)) // up to the mistake
    #expect(box("") == nil && box("hello") == nil && box("L") == nil)
    #expect(IconPath.path(String(repeating: "M0 0", count: 100_000)) == nil)
}

@Test(.timeLimit(.minutes(5))) func damagedIconsNeverCrash() async {
    var dice = Dice(state: 20)
    let whole = ApkMaker.modern, names = whole.keys.sorted()
    for _ in 0..<6000 {
        var files = whole
        let name = names.randomElement(using: &dice)!
        var data = files[name]!
        switch Int.random(in: 0..<4, using: &dice) {
        case 0: data = data.prefix(Int.random(in: 0..<data.count, using: &dice))
        case 1: data.append(contentsOf: (0..<20).map { _ in UInt8.random(in: 0...255, using: &dice) })
        default:
            for _ in 0..<Int.random(in: 1...8, using: &dice) {
                data[Int.random(in: 0..<data.count, using: &dice)] = [0, 1, 0x7F, 0x80, 0xFF, UInt8.random(in: 0...255, using: &dice)].randomElement(using: &dice)!
            }
        }
        files[name] = Data(data)
        _ = await icon(files, addOn: Bool.random(using: &dice) ? files : nil)
    }
}

@Test func damagedTablesAndOutlinesNeverCrash() {
    var dice = Dice(state: 21)
    let table = ApkMaker.modern["resources.arsc"]!, manifest = ApkMaker.modern["AndroidManifest.xml"]!
    for _ in 0..<8000 {
        var a = table, b = manifest
        for _ in 0..<6 {
            a[Int.random(in: 0..<a.count, using: &dice)] = UInt8.random(in: 0...255, using: &dice)
            b[Int.random(in: 0..<b.count, using: &dice)] = UInt8.random(in: 0...255, using: &dice)
        }
        for id in [0x7F01_0000, 0x7F02_0000, 0x7F03_0001, 0xFFFF_FFFF] as [UInt32] { _ = ApkTable(a)?.entries(id) }
        _ = ApkXML.parse(b)?.iconNumbers()
        let text = String((0..<60).map { _ in "MmLlHhVvCcSsQqTtAaZz0123456789.,-+e ".randomElement(using: &dice)! })
        _ = IconPath.path(text)
        _ = ApkTable(Data((0..<200).map { _ in UInt8.random(in: 0...255, using: &dice) }))
        _ = Gunzip.data(Data([0x1F, 0x8B, 8, UInt8.random(in: 0...31, using: &dice)]) + a, limit: 100_000)
    }
}

@Test func hugeNumbersAndPicturesAreRefused() {
    // A picture that says it is 60,000 pixels wide.
    var png = ApkMaker.png(.red, size: 8)
    png.replaceSubrange(16..<20, with: [0, 0, 0xEA, 0x60])
    #expect(IconPainter.picture(png) == nil)
    #expect(IconPainter.picture(Data("GIF89a".utf8)) == nil)
    let far = IconVector(size: CGSize(width: 1, height: 1), alpha: 1, tint: nil,
                         parts: [.group(CGAffineTransform(scaleX: 1e5, y: 1e5), [.shape(.init(path: CGPath(rect: CGRect(x: -1e8, y: -1e8, width: 2e8, height: 2e8), transform: nil)))])])
    _ = IconPainter.icon(.adaptive(back: .vector(far), front: .color(0x8000_0000)), size: 64)
}

@Test func unpackingStopsAtTheLimit() throws {
    func gzip(_ data: Data) throws -> Data {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-c"]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        input.fileHandleForWriting.write(data)
        try input.fileHandleForWriting.close()
        let packed = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return packed
    }
    let text = Data(String(repeating: "Phone Mirror ", count: 40_000).utf8)
    let packed = try gzip(text)
    #expect(Gunzip.data(packed, limit: 1 << 20) == text)
    #expect(Gunzip.data(packed, limit: 100_000) == nil)
    #expect(Gunzip.data(packed.prefix(packed.count / 2), limit: 1 << 20) == nil)
    #expect(Gunzip.data(Data("not packed at all, just words".utf8), limit: 1000) == nil)
}

@Test func onlyHarmlessPathsReachThePhonesShell() {
    let path = "/data/app/~~Ab_c-1==/com.example.a-x9==/base.apk"
    let apps = ApkOnPhone.list("""
        package:\(path)=com.example.a versionCode:42
        package:/system/app/Notes/Notes.apk=com.example.notes versionCode:7
        package:/data/app/$(reboot)/base.apk=com.example.bad versionCode:1
        package:/data/app/../x.apk=com.example.up versionCode:1
        package:/data/x.apk=com.example;reboot versionCode:1
        nonsense
        """)
    #expect(apps.keys.sorted() == ["com.example.a", "com.example.notes"])
    #expect(apps["com.example.a"] == ApkOnPhone(package: "com.example.a", path: path, version: "42"))
    #expect(ApkOnPhone.command(path, "res/a-b.png") == "unzip -p '\(path)' 'res/a-b.png' 2>/dev/null | head -c 4194304")
    #expect(ApkOnPhone.command(path, "resources.arsc")?.hasSuffix("| gzip -c") == true)
    for bad in ["", "-x", "a'b", "a*b", "res/[x].png", "a;b", "a`b", "a\nb", "é", String(repeating: "a", count: 300)] {
        #expect(ApkOnPhone.command(path, bad) == nil, "\(bad)")
    }
    #expect(ApkOnPhone.addOn("package:/data/app/x/base.apk\npackage:/data/app/x/split_config.en.apk\npackage:/data/app/x/split_config.xxhdpi.apk\n")
        == "/data/app/x/split_config.xxhdpi.apk")
    #expect(ApkOnPhone.addOn("package:/data/app/x/base.apk") == nil)
}

// MARK: - From the pretend phone to the tile

/// A phone that only knows how to hand out the files of its apps.
struct IconPhone {
    let root: URL
    var adb: ADB { ADB(executable: root.appendingPathComponent("adb")) }
    let device = Device(serial: "ICON1", state: "device", model: "Icon_Phone", connection: .usb)

    init(apps: [String]) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-tests-icons-\(UUID().uuidString)")
        for app in apps {
            let folder = root.appendingPathComponent("apps/\(app)")
            for (name, data) in ApkMaker.modern {
                let file = folder.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file)
            }
        }
        try setVersion(1)
        let script = root.appendingPathComponent("adb")
        try #"""
        #!/usr/bin/python3
        import gzip, os, re, sys, time
        here = os.path.dirname(os.path.abspath(__file__))
        line = sys.argv[4]
        with open(os.path.join(here, "calls.txt"), "a") as log:
            log.write(line + "\n")
        if line.startswith("pm list packages"):
            version = open(os.path.join(here, "version")).read()
            for app in sorted(os.listdir(os.path.join(here, "apps"))):
                print("package:/data/app/%s/base.apk=%s versionCode:%s" % (app, app, version))
        elif line.startswith("pm path"):
            print("package:/data/app/x/base.apk")
        else:
            if os.path.exists(os.path.join(here, "slow")):
                time.sleep(20)
            app, name = re.match(r"unzip -p '/data/app/([^/]+)/base.apk' '([^']+)'", line).groups()
            path = os.path.join(here, "apps", app, name)
            data = open(path, "rb").read() if os.path.exists(path) else b""
            sys.stdout.buffer.write(gzip.compress(data) if "| gzip" in line else data)
        """#.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }

    func setVersion(_ version: Int) throws {
        try "\(version)".write(to: root.appendingPathComponent("version"), atomically: true, encoding: .utf8)
    }
    var calls: [String] {
        ((try? String(contentsOf: root.appendingPathComponent("calls.txt"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

@MainActor
private func waitUntil(_ seconds: Double = 30, _ done: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done() {
        if Date() > end { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

@MainActor
private func iconState(_ phone: IconPhone) throws -> (AppState, () -> Void) {
    let suite = "icon-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    let state = AppState(defaults: defaults, shareOptions: { nil }, tools: (phone.adb, URL(fileURLWithPath: "/usr/bin/false")))
    state.devices = [phone.device]
    return (state, { defaults.removePersistentDomain(forName: suite); phone.remove() })
}

@MainActor
@Test(.timeLimit(.minutes(2))) func onlyIconsOnTheScreenAreRead() async throws {
    let phone = try IconPhone(apps: ["com.example.a", "com.example.b", "com.example.c"])
    let (state, clean) = try iconState(phone)
    defer { clean() }
    let icons = state.mac.icons
    icons.appeared("com.example.a", state)
    icons.appeared("com.example.missing", state)
    #expect(await waitUntil { icons.slot("com.example.a").picture != nil })
    #expect(icons.slot("com.example.a").picture?.image.width == AppIcons.tileSize)
    #expect(icons.slot("com.example.b").picture == nil && icons.slot("com.example.missing").picture == nil)
    #expect(!phone.calls.contains { $0.contains("com.example.b") })
    // Seen again: nothing more is asked.
    let calls = phone.calls.count
    icons.disappeared("com.example.a")
    icons.appeared("com.example.a", state)
    try await Task.sleep(for: .milliseconds(200))
    #expect(phone.calls.count == calls)
    #expect(phone.calls.filter { $0.hasPrefix("pm list") }.count == 1)
}

@MainActor
@Test(.timeLimit(.minutes(2))) func closingThePageStopsReading() async throws {
    let phone = try IconPhone(apps: ["com.example.a", "com.example.b", "com.example.c", "com.example.d", "com.example.e"])
    let (state, clean) = try iconState(phone)
    defer { clean() }
    FileManager.default.createFile(atPath: phone.root.appendingPathComponent("slow").path, contents: nil)
    let icons = state.mac.icons, names = ["a", "b", "c", "d", "e"].map { "com.example.\($0)" }
    for name in names { icons.appeared(name, state) }
    #expect(await waitUntil { phone.calls.filter { $0.hasPrefix("unzip") }.count == 3 }) // no more than three at a time
    let begin = Date()
    for name in names { icons.disappeared(name) }
    #expect(await waitUntil { icons.isIdle })
    #expect(Date().timeIntervalSince(begin) < 10) // it didn't wait for the slow phone
    #expect(!phone.calls.contains { $0.contains("example.d") || $0.contains("example.e") })
}

@MainActor
@Test(.timeLimit(.minutes(2))) func onlyKeptAppsAreSavedOnTheMac() async throws {
    let phone = try IconPhone(apps: ["com.example.a", "com.example.b"])
    let (state, clean) = try iconState(phone)
    defer { clean() }
    let icons = state.mac.icons
    defer { try? FileManager.default.removeItem(at: icons.folder) }
    func files() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: icons.folder.path)) ?? []).sorted() }
    let pinned = PhoneApp(name: "A", package: "com.example.a", builtIn: false)
    state.toggleFavorite(pinned)
    icons.appeared("com.example.a", state)
    icons.appeared("com.example.b", state)
    #expect(await waitUntil { icons.slot("com.example.a").picture != nil && icons.slot("com.example.b").picture != nil })
    let first = files()
    #expect(first.count == 1 && !first[0].contains("example"))
    let mode = try FileManager.default.attributesOfItem(atPath: icons.folder.path)[.posixPermissions] as? Int
    #expect(mode == 0o700)

    // The next start of the app, without the phone: the pinned app has its icon at once.
    let later = AppState(defaults: state.defaults, shareOptions: { nil }, tools: (phone.adb, URL(fileURLWithPath: "/usr/bin/false")))
    let again = AppIcons(folder: icons.folder) { PhoneProfiles(defaults: state.defaults).id(for: $0) }
    again.appeared("com.example.a", later)
    #expect(again.slot("com.example.a").picture?.fillsSquare == true)

    // The app was updated on the phone: its icon is read again and replaces the old one.
    try phone.setVersion(2)
    icons.listRead(state)
    #expect(await waitUntil { files().count == 1 && files() != first })

    state.toggleFavorite(pinned)
    #expect(files().isEmpty)
}
