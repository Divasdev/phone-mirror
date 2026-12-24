import Foundation
import Testing
@testable import PhoneMirror

// The review of 2026-12-24: input from outside that ended the app, made it stand still, or got past a check.

@Test func aNameOfMillionsOfAccentsIsCutShort() {
    // To Swift one letter with a million accents is ONE character, so counting characters doesn't shorten it.
    let raw = "a" + String(repeating: "\u{301}", count: 1_000_000)
    #expect(QuickShareInbound.cleanLabel(raw, fallback: "").utf8.count <= 1000)
    #expect(QuickShareInbound.cleanLabel(String(repeating: "😀 ", count: 100), fallback: "").count == 60)
}

@Test func noSignInFrontHidesAFileOrAPath() {
    for value in UInt32(0)...0x10FFFF {
        guard let sign = Unicode.Scalar(value) else { continue }
        for raw in ["\(sign).hidden", ".\(sign)hidden", "a/\(sign)../b", "a\(sign)/../\(sign)b"] {
            let name = QuickShareInbound.cleanFileName(raw)
            if name.unicodeScalars.first == "." || !Validation.isSafeFileName(name) {
                Issue.record("U+\(String(value, radix: 16)) \(raw.debugDescription) → \(name.debugDescription)")
            }
        }
        let path = "/sdcard/a\(sign)'\(sign);id"
        if Validation.quotedPhonePath(path) != nil { Issue.record("U+\(String(value, radix: 16)) hides a quote") }
        if Validation.isSafePhonePath("/sdcard/\(sign)/../x"), sign != "/" { Issue.record("U+\(String(value, radix: 16)) hides ..") }
    }
}

@Test func labelsStayOnOneLine() {
    var left: [String] = []
    for value in UInt32(0)...0x10FFFF {
        guard let sign = Unicode.Scalar(value) else { continue }
        let breaks = CharacterSet.newlines.contains(sign) || (0x2060...0x206F).contains(value) || value == 0x61C
        if breaks, QuickShareInbound.cleanLabel("a\(sign)b", fallback: "").unicodeScalars.contains(sign) { left.append(String(value, radix: 16)) }
    }
    #expect(left.isEmpty, "\(left)")
}

@Test func anAbsurdBatteryDoesNotEndTheApp() {
    #expect(PhoneBattery(dumpsys: "level: 9223372036854775807\nscale: 1")?.percent == 100)
}

@Test func anAddressOfNothingDoesNotEndTheApp() {
    #expect(ADB.parseIPFromAddr("    inet / brd 192.168.1.255 scope global wlan0") == nil)
}

@MainActor
@Test func aFileWithADamagedDateDoesNotEndTheApp() {
    // What adb prints for a picture dated before 1970, and one with a size and date that can't be.
    let (files, _) = ADB.parseListing("000081b0 00001000 ffffffffffffffff old.jpg\n000081b0 ffffffffffffffff 7fffffffffffffff odd.jpg\n")
    #expect(files.map(\.name) == ["old.jpg", "odd.jpg"])
    let pictures = PhoneThumbnails()
    for file in files { #expect(pictures.known(file, at: "/sdcard/DCIM/" + file.name) == nil) }
    #expect(files.reduce(0) { $0 + $1.size } > 0)
}

@Test func everyNameInAFolderIsSeen() {
    // The free name for a copy is chosen from this list: a name that is missing here could be replaced.
    let (files, _) = ADB.parseListing("000081b0 00000001 66f6a1b2 \u{301}a.jpg\n000081b0 00000001 66f6a1b2 b\r\n000081b0 00000001 66f6a1b2 c.jpg\n")
    #expect(files.map(\.name).contains("\u{301}a.jpg"))
    #expect(files.map(\.name).contains("c.jpg"))
}

/// Phone storage and Mac disks see "straße" and "STRASSE" as one name; so must the check for a free name.
@Test func aFileIsNotReplacedByOneWhoseNameTheDiskTakesForTheSame() throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.add("Download/Straße.txt", "already on the phone")
    let mac = try phone.macFolder("mac"), file = mac.appendingPathComponent("STRASSE.txt")
    try Data("new".utf8).write(to: file)
    let transfers = FileTransfers()
    transfers.send([file], into: .downloads, using: phone.adb, serial: phone.serial)
    transfers.queue.waitUntilAllOperationsAreFinished()
    #expect(phone.read("Download/Straße.txt") == "already on the phone")
    #expect(phone.names(in: "Download").count == 2)

    // Android's disks also ignore signs nobody sees: "❤️" with and without its variation sign is one name.
    for (there, new) in [("❤.jpg", "❤\u{FE0F}.jpg"), ("ab.txt", "a\u{AD}b.txt"), ("fi.txt", "ﬁ.txt")] {
        var taken = Set([there].map(FileTransfers.diskName))
        #expect(FileTransfers.freeName(for: new, taken: &taken) != new)
    }
}

@Test func aNameAsLongAsADiskAllowsGetsItsNumber() {
    for name in [String(repeating: "ह", count: 83) + ".pdf", String(repeating: "x", count: 255), "a." + String(repeating: "y", count: 253)] {
        var taken = Set([name].map(FileTransfers.diskName))
        for _ in 0..<12 {
            let free = FileTransfers.freeName(for: name, taken: &taken)
            #expect(free != name && Validation.isSafeFileName(free), "\(free.utf8.count) bytes")
        }
    }
}

/// What comes from the phone is marked like a download, so macOS looks at it before it is opened for the first time.
@Test func filesFromThePhoneAreMarkedLikeDownloads() throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.add("Download/tool.dmg")
    try phone.add("Download/Things/inside.zip")
    let mac = try phone.macFolder("mac"), transfers = FileTransfers()
    transfers.save([PhoneItem(name: "tool.dmg", path: "/sdcard/Download/tool.dmg", isFolder: false, size: 1),
                    PhoneItem(name: "Things", path: "/sdcard/Download/Things", isFolder: true, size: 0)],
                   into: mac, using: phone.adb, serial: phone.serial) { _ in }
    transfers.queue.waitUntilAllOperationsAreFinished()
    #expect(transfers.writePromised(PhoneItem(name: "tool.dmg", path: "/sdcard/Download/tool.dmg", isFolder: false, size: 1),
                                    to: mac.appendingPathComponent("dragged.dmg"), using: phone.adb, serial: phone.serial) == nil)
    for name in ["tool.dmg", "Things/inside.zip", "dragged.dmg"] {
        let mark = try mac.appendingPathComponent(name).resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
        #expect(mark?["LSQuarantineAgentName"] as? String == "Phone Mirror", "\(name)")
    }
}

/// An app on the phone can bring an icon that was made to be slow: a drawing of thousands of curves crossing each other
/// kept the Mac busy for minutes.
@Test(.timeLimit(.minutes(2))) func anIconMadeToBeSlowIsGivenUp() async throws {
    let curves = "M0,0" + (0..<900).map { "C\($0 * 37 % 100),\($0 * 91 % 100) \($0 * 53 % 100),\($0 * 17 % 100) \($0 * 71 % 100),\($0 * 29 % 100)" }.joined()
    let path = ApkMaker.Element("path", [("pathData", .text(curves)), ("strokeColor", .color(0x80FF_0000)), ("strokeWidth", .float(20)),
                                         ("strokeLineJoin", .int(1)), ("strokeLineCap", .int(1))])
    var files = ApkMaker.modern
    files["res/front.xml"] = ApkMaker.xml(.init("vector", [("viewportWidth", .float(100)), ("viewportHeight", .float(100))], Array(repeating: path, count: 60)))
    let start = clock()
    #expect(await ApkIconReader(parts: 1) { _, name in files[name] }.icon() == nil)
    #expect(Double(clock() - start) / Double(CLOCKS_PER_SEC) < 60)
    // One drawing alone may not be endless either, and what people have is far below that.
    #expect(IconPath.path("M0,0" + String(repeating: "c1,2 3,4 5,6", count: 4000)) == nil)
    #expect(IconPath.path("M0,0" + String(repeating: "c1,2 3,4 5,6", count: 2700)) != nil) // as long as Android's tools allow
}
