import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable @preconcurrency import PhoneMirror

private func photo(_ name: String, _ size: Int64) -> PhoneFile {
    PhoneFile(name: name, kind: .file, size: size, modified: Date(timeIntervalSince1970: 1_760_000_000))
}

@Test func theSmallCopyInsideAJPEGIsFoundInItsFirstPart() throws {
    let whole = TestPicture.file(.jpeg, 2400, 1800, orientation: 6)
    let start = whole.prefix(80 * 1024)
    let found = try #require(JPEGStart(start))
    #expect(found.orientation == 6)
    #expect(found.pixels?.width == 2400 && found.pixels?.height == 1800)
    #expect(found.thumbnail != nil)

    // Upright: a photo taken with the phone held upright is higher than wide.
    let picture = try #require(PhoneThumbnail.embedded(in: start, isJPEG: true))
    #expect(picture.height > picture.width)
    // It is the same picture as the one ImageIO makes from the complete file.
    let complete = try #require(PhoneThumbnail.make(from: whole))
    for (x, y) in [(0.1, 0.1), (0.9, 0.1), (0.1, 0.9), (0.9, 0.9), (0.45, 0.5)] as [(CGFloat, CGFloat)] {
        let a = TestPicture.colour(of: picture, x: x, y: y), b = TestPicture.colour(of: complete, x: x, y: y)
        #expect(zip(a, b).allSatisfy { abs($0 - $1) < 28 }, "at \(x), \(y): \(a) and \(b)")
    }
}

@Test func everyWayOfHoldingTheCameraComesOutUpright() throws {
    for orientation in 1...8 {
        let whole = TestPicture.file(.jpeg, 1200, 800, orientation: orientation)
        let picture = try #require(PhoneThumbnail.embedded(in: whole.prefix(80 * 1024), isJPEG: true))
        let complete = try #require(PhoneThumbnail.make(from: whole))
        #expect((picture.width > picture.height) == (complete.width > complete.height))
        for (x, y) in [(0.08, 0.08), (0.92, 0.08), (0.08, 0.92), (0.92, 0.92), (0.68, 0.7), (0.3, 0.7), (0.3, 0.3)] as [(CGFloat, CGFloat)] {
            let a = TestPicture.colour(of: picture, x: x, y: y), b = TestPicture.colour(of: complete, x: x, y: y)
            #expect(zip(a, b).allSatisfy { abs($0 - $1) < 30 }, "way \(orientation) at \(x), \(y): \(a) and \(b)")
        }
    }
}

@Test func blackBarsAroundTheSmallCopyAreCutOff() {
    let small = TestPicture.draw(160, 120)
    let wide = PhoneThumbnail.upright(small, orientation: 1, shape: (4000, 1800))
    #expect(wide.width == 160 && wide.height == 72)
    let same = PhoneThumbnail.upright(small, orientation: 1, shape: (4000, 3000))
    #expect(same.width == 160 && same.height == 120)
    let turned = PhoneThumbnail.upright(small, orientation: 8, shape: (4000, 2000))
    #expect(turned.width == 80 && turned.height == 160)
}

@Test func aJPEGWithoutASmallCopyNeverShowsAHalfPicture() throws {
    // ImageIO alone would answer with a picture that is mostly empty here.
    let whole = TestPicture.file(.jpeg, 2400, 1800, small: false)
    #expect(PhoneThumbnail.embedded(in: whole.prefix(20_000), isJPEG: true) == nil)
    #expect(PhoneThumbnail.make(from: whole) != nil)
    // Cut off in the middle of the small copy.
    let withSmall = TestPicture.file(.jpeg, 2400, 1800)
    #expect(PhoneThumbnail.embedded(in: withSmall.prefix(700), isJPEG: true) == nil)
}

@Test func theSmallCopyInsideAHEICIsFoundToo() throws {
    let whole = TestPicture.file(.heic, 2400, 1800)
    #expect(PhoneThumbnail.embedded(in: whole.prefix(256 * 1024), isJPEG: false) != nil)
    // Listed, but its data isn't here: ImageIO answers with a black picture, which must not be shown.
    #expect(PhoneThumbnail.embedded(in: whole.prefix(1000), isJPEG: false) == nil)
    let without = TestPicture.file(.heic, 2400, 1800, small: false)
    #expect(PhoneThumbnail.embedded(in: without.prefix(without.count / 2), isJPEG: false) == nil)
}

@Test func damagedAndHostilePicturesAreRefusedWithoutACrash() throws {
    var dice = SplitMix(seed: 42)
    let good = TestPicture.file(.jpeg, 640, 480)
    let start = [UInt8](good.prefix(9000))
    for round in 0..<4000 {
        var bytes = start
        for _ in 0..<Int.random(in: 1...12, using: &dice) { // mostly in the part that holds the tables
            bytes[Int.random(in: 0..<(round % 3 == 0 ? bytes.count : 300), using: &dice)] = UInt8.random(in: 0...255, using: &dice)
        }
        _ = JPEGStart(Data(bytes.prefix(Int.random(in: 0...bytes.count, using: &dice))))
    }
    // A table that points at itself, and one that claims a small copy beyond the end.
    #expect(JPEGStart(Data([0xFF, 0xD8, 0xFF, 0xE1, 0, 30] + Array("Exif".utf8) + [0, 0, 0x49, 0x49, 42, 0, 8, 0, 0, 0, 1, 0]))?.thumbnail == nil)
    #expect(JPEGStart(Data()) == nil)
    #expect(PhoneThumbnail.make(from: Data("not a picture".utf8)) == nil)

    // A tiny PNG that claims to be 60,000 x 60,000 pixels.
    var png = [UInt8](TestPicture.file(.png, 20, 20, small: false))
    png.replaceSubrange(16..<24, with: [0, 0, 0xEA, 0x60, 0, 0, 0xEA, 0x60])
    #expect(PhoneThumbnail.make(from: Data(png)) == nil)
}

@Test func onlyTheStartOfABigPhotoIsRead() throws {
    #expect(PhoneThumbnail.bytesToTryFirst(for: photo("IMG_1.jpg", 4_000_000)) == Int64(80 * 1024))
    #expect(PhoneThumbnail.bytesToTryFirst(for: photo("IMG_1.HEIC", 2_000_000)) == Int64(256 * 1024))
    #expect(PhoneThumbnail.bytesToTryFirst(for: photo("small.jpg", 90_000)) == nil)
    #expect(PhoneThumbnail.bytesToTryFirst(for: photo("Screenshot_2026-12-01.jpg", 900_000)) == nil)
    #expect(PhoneThumbnail.isPossible(for: photo("Screenshot.png", 3_000_000)))
    #expect(!PhoneThumbnail.isPossible(for: photo("Panorama.png", 40_000_000)))
    #expect(PhoneThumbnail.isPossible(for: photo("200 megapixels.jpg", 60_000_000)))
    #expect(!PhoneThumbnail.isPossible(for: photo("clip.mp4", 1000)))
    #expect(!PhoneThumbnail.isPossible(for: photo("empty.jpg", 0)))
}

@Test func thePhonesShellOnlyGetsCheckedPaths() throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.add("DCIM/Camera/a b $(x) `y`.jpg", "0123456789")
    let mac = try phone.macFolder("mac")
    func read(_ path: String, _ name: String, serial: String = "FAKE123", bytes: Int64 = 81920) -> Bool {
        phone.adb.readStartBlocking(of: path, bytes: bytes, into: mac.appendingPathComponent(name), serial: serial)
    }
    #expect(read("/sdcard/DCIM/Camera/a b $(x) `y`.jpg", "1"))
    #expect(try String(contentsOf: mac.appendingPathComponent("1"), encoding: .utf8) == "0123456789")
    #expect(!read("/sdcard/it's.jpg", "2"))
    #expect(!read("/sdcard/../data/x.jpg", "3"))
    #expect(!read("/data/x.jpg", "4"))
    #expect(!read("/sdcard/a\nb.jpg", "5"))
    #expect(!read("/sdcard/a.jpg", "6", serial: "a b"))
    #expect(!read("/sdcard/a.jpg", "7", bytes: 1 << 40))
    #expect(!read("/sdcard/DCIM/Camera/a b $(x) `y`.jpg", "1")) // that file exists already
    #expect(phone.calls.filter { $0.hasPrefix("exec-out") }.count == 1)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func thumbnailsComeFromTheStartOfTheFileAndAreRemembered() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    // A camera photo is much bigger than its first 80 KB. (Padding behind the picture is allowed in a JPEG.)
    let whole = TestPicture.file(.jpeg, 2400, 1800) + Data(count: 900_000)
    try phone.add("DCIM/Camera/IMG_1.jpg", data: whole)
    try phone.add("DCIM/Camera/it's.jpg", data: TestPicture.file(.jpeg, 600, 400))
    try phone.add("DCIM/Camera/broken.jpg", "nothing useful")
    let files = try #require(listed(phone.adb.listBlocking(PhoneFolder(names: ["DCIM", "Camera"]), serial: phone.serial)))

    let thumbnails = PhoneThumbnails()
    thumbnails.source = .init(adb: phone.adb, serial: phone.serial)
    var answers: [String: NSImage?] = [:]
    for file in files {
        thumbnails.want(file, at: "/sdcard/DCIM/Camera/" + file.name) { answers[file.name] = .some($0) }
    }
    try await soon { answers.count == 3 && thumbnails.isIdle }
    #expect(answers["IMG_1.jpg"].flatMap { $0 } != nil)
    #expect(answers["it's.jpg"].flatMap { $0 } != nil)
    #expect(answers["broken.jpg"].map { $0 == nil } == true)
    // The big one was never read completely.
    #expect(!phone.calls.contains { $0.hasPrefix("pull") && $0.contains("IMG_1.jpg") })
    #expect(phone.calls.contains { $0.hasPrefix("pull") && $0.contains("it's.jpg") })

    // Known now: no second question to the phone, also not for the broken one.
    let before = phone.calls.count
    let big = try #require(files.first { $0.name == "IMG_1.jpg" }), broken = try #require(files.first { $0.name == "broken.jpg" })
    #expect(thumbnails.known(big, at: "/sdcard/DCIM/Camera/IMG_1.jpg") != nil)
    var again = false
    thumbnails.want(broken, at: "/sdcard/DCIM/Camera/broken.jpg") { again = $0 == nil }
    #expect(again && phone.calls.count == before)
    thumbnails.stop()
    #expect(thumbnails.known(big, at: "/sdcard/DCIM/Camera/IMG_1.jpg") == nil)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func aLooseCableDoesntBlankAPictureForGood() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.add("DCIM/Camera/IMG_1.jpg", data: TestPicture.file(.jpeg, 2400, 1800) + Data(count: 900_000))
    try phone.add("DCIM/Camera/small.jpg", data: TestPicture.file(.jpeg, 300, 200))
    // Too big to be read completely, and its beginning holds no small copy.
    try phone.add("DCIM/Camera/huge.jpg", data: Data(count: 13_000_000))
    let files = try #require(listed(phone.adb.listBlocking(PhoneFolder(names: ["DCIM", "Camera"]), serial: phone.serial)))
    try phone.setCableLoose(true)
    let thumbnails = PhoneThumbnails()
    thumbnails.source = .init(adb: phone.adb, serial: phone.serial)
    var answers: [String: NSImage?] = [:]
    func ask() { for file in files { thumbnails.want(file, at: "/sdcard/DCIM/Camera/" + file.name) { answers[file.name] = .some($0) } } }

    // Three tries for each, then there is no picture for now.
    thumbnails.pauseBeforeNextTry = .milliseconds(10)
    ask()
    try await soon { answers.count == 3 }
    #expect(answers.values.allSatisfy { $0 == nil })
    #expect(phone.calls.filter { $0.hasPrefix("exec-out") && $0.contains("huge.jpg") }.count == 3)

    // Asked for again, and the cable is back before the next try.
    answers = [:]
    thumbnails.pauseBeforeNextTry = .seconds(1)
    let before = phone.calls.count
    ask()
    try await soon { phone.calls.count >= before + 3 && thumbnails.isIdle }
    #expect(answers.isEmpty)
    try phone.setCableLoose(false)
    try await soon { answers.count == 3 }
    #expect(answers["IMG_1.jpg"].flatMap { $0 } != nil && answers["small.jpg"].flatMap { $0 } != nil)
    // This one really has none, and that is remembered.
    let asked = phone.calls.count
    ask()
    #expect(answers["huge.jpg"].map { $0 == nil } == true && phone.calls.count == asked)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func whatScrollsAwayIsNeverRead() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let picture = TestPicture.file(.jpeg, 300, 200)
    let files = (0..<60).map { photo("IMG_\($0).jpg", Int64(picture.count)) }
    for file in files { try phone.add("DCIM/Camera/" + file.name, data: picture) }
    let thumbnails = PhoneThumbnails(atOnce: 2)
    thumbnails.source = .init(adb: phone.adb, serial: phone.serial)
    var shown: [String] = []
    for file in files { thumbnails.want(file, at: "/sdcard/DCIM/Camera/" + file.name) { if $0 != nil { shown.append(file.name) } } }
    for file in files.dropLast(5) { thumbnails.forget(file, at: "/sdcard/DCIM/Camera/" + file.name) }
    try await soon { thumbnails.isIdle }
    #expect(shown.sorted() == (55..<60).map { "IMG_\($0).jpg" })
    #expect(phone.calls.filter { $0.hasPrefix("pull") }.count <= 7) // the 5, and the 2 that were already running
}

@Test func theTemporaryFolderIsPrivateAndLeavesNothingBehind() throws {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    let folder = PrivateFolder(in: parent)
    #expect(folder.url == nil)
    let first = try #require(folder.place(for: "photo.jpg")), second = try #require(folder.place(for: "photo.jpg"))
    #expect(first != second && first.lastPathComponent == "photo.jpg")
    #expect(folder.place(for: "../x") == nil && folder.place(for: "a/b") == nil && folder.place(for: "") == nil)
    let made = try #require(folder.url)
    #expect(try FileManager.default.attributesOfItem(atPath: made.path)[.posixPermissions] as? Int == 0o700)
    try Data("x".utf8).write(to: first)
    try Data("y".utf8).write(to: second)
    folder.discard(first)
    #expect(!FileManager.default.fileExists(atPath: first.path) && FileManager.default.fileExists(atPath: second.path))
    folder.discard(URL(fileURLWithPath: "/etc/hosts")) // not ours: nothing happens
    folder.remove()
    #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)

    // What a killed copy of the app left behind goes; what a running one is using, and everything else, stays.
    for name in ["\(PrivateFolder.namePrefix)111-a", "\(PrivateFolder.namePrefix)222-b", "\(PrivateFolder.namePrefix)x-c", "other"] {
        try FileManager.default.createDirectory(at: parent.appendingPathComponent(name), withIntermediateDirectories: true)
    }
    #expect(PrivateFolder.removeLeftovers(in: parent, isRunning: { $0 == 222 }) == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).sorted()
        == ["\(PrivateFolder.namePrefix)222-b", "\(PrivateFolder.namePrefix)x-c", "other"])
}
