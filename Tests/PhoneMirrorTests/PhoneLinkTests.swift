import AppKit
import CoreMedia
import Testing
import VideoToolbox

@testable @preconcurrency import PhoneMirror

/// Real H.264, made on this Mac: what a phone would send, in scrcpy's format.
struct FakeVideo {
    static func header(_ flags: UInt64, _ count: UInt32) -> Data {
        var data = Data()
        withUnsafeBytes(of: flags.bigEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: count.bigEndian) { data.append(contentsOf: $0) }
        return data
    }

    /// The codec, the size, the settings of the encoder, and `frames` pictures. Every picture is one grey, a little lighter each time.
    static func stream(width: Int = 320, height: Int = 640, frames: Int = 5) throws -> Data {
        final class Box: @unchecked Sendable { var samples: [CMSampleBuffer] = [] }
        let box = Box()
        var made: VTCompressionSession?
        try #require(VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
                                                encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &made) == noErr)
        let session = try #require(made)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        for index in 0..<frames {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels)!, Int32(60 + index * 20), CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            VTCompressionSessionEncodeFrame(session, imageBuffer: pixels, presentationTimeStamp: CMTime(value: CMTimeValue(index), timescale: 30),
                                            duration: .invalid, frameProperties: nil, infoFlagsOut: nil) { _, _, sample in
                if let sample { box.samples.append(sample) }
            }
        }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(session)

        let mark = Data([0, 0, 0, 1])
        var out = Data("h264".utf8) + header(1 << 63 | UInt64(width), UInt32(height))
        let format = try #require(box.samples.first.flatMap(CMSampleBufferGetFormatDescription))
        var settings = Data()
        for index in 0..<2 {
            var pointer: UnsafePointer<UInt8>?, size = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                                                               parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
            settings += mark + Data(bytes: try #require(pointer), count: size)
        }
        out += header(1 << 62, UInt32(settings.count)) + settings
        for (index, sample) in box.samples.enumerated() {
            let block = try #require(CMSampleBufferGetDataBuffer(sample))
            var bytes = Data(count: CMBlockBufferGetDataLength(block))
            _ = bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            var packet = Data(), at = 0
            while at + 4 <= bytes.count { // lengths → start marks, as Android writes it
                let length = Int(bytes.bigEndianNumber(at: at, bytes: 4))
                packet += mark + bytes[(at + 4)..<(at + 4 + length)]
                at += 4 + length
            }
            out += header(UInt64(index * 33_333) | (index == 0 ? 1 << 61 : 0), UInt32(packet.count)) + packet
        }
        return out
    }
}

private let server = PhoneLink.Server(file: URL(fileURLWithPath: "/dev/null"), version: "5.0.1")

private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.withLock { values.append(value) } }
    var all: [String] { lock.withLock { values } }
}

private func waitUntil(_ seconds: Double = 8, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

@Test(.timeLimit(.minutes(1))) func aLinkBringsThePictureAndTakesTouches() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("link-video.bin", data: FakeVideo.stream())
    let link = PhoneLink(adb: phone.adb, serial: phone.serial, options: .init(video: .init(maxSize: 640), control: true), server: server)
    let heard = Heard()
    let pictures = PhonePictures { buffer, _ in heard.add("\(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer))") }
    link.onFrame = { pictures.decode($0) }
    try await link.open()
    #expect(await waitUntil { heard.all.count == 5 })
    #expect(Set(heard.all) == ["320x640"])
    #expect(link.size == CGSize(width: 320, height: 640))

    link.send(.touch(.down, at: CGPoint(x: 10, y: 20), in: link.size))
    link.send(.type("Hi"))
    #expect(await link.setPhoneClipboard("Grüße 👋", pasting: true))
    #expect(await link.phoneClipboard() == "Grüße 👋")
    let sent = try Data(contentsOf: phone.root.appendingPathComponent("link-control.bin"))
    #expect(sent.starts(with: PhoneCommand.touch(.down, at: CGPoint(x: 10, y: 20), in: link.size).data + PhoneCommand.type("Hi").data))
    #expect(phone.has("forward-removed")) // the door on this Mac is closed again
    link.close()
    #expect(!link.isOpen)
    #expect(await link.phoneClipboard() == nil)
}

@Test(.timeLimit(.minutes(1))) func aLinkSaysWhyItCouldNotOpenAndWhenItEnds() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("link-refuses", "")
    let refused = PhoneLink(adb: phone.adb, serial: phone.serial, options: .init(video: .init(source: .camera(front: true))), server: server)
    await #expect(throws: PhoneLink.Problem.self) { try await refused.open(timeout: 5) }
    #expect(!refused.isOpen)

    // Never started for names and options that don't look right, or without scrcpy's part.
    for (serial, options, server) in [("-x; rm", PhoneLink.Options(control: true), server as PhoneLink.Server?), ("FAKE123", .init(), server),
                                      ("FAKE123", .init(video: .init(maxSize: 0)), server), ("FAKE123", .init(control: true), nil)] {
        let link = PhoneLink(adb: phone.adb, serial: serial, options: options, server: server)
        await #expect(throws: PhoneLink.Problem.self) { try await link.open(timeout: 1) }
    }

    // A question the phone never answers ends by itself, and so does everything that waits when the link closes.
    try FileManager.default.removeItem(at: phone.root.appendingPathComponent("link-refuses"))
    try phone.set("link-silent", "")
    let silent = PhoneLink(adb: phone.adb, serial: phone.serial, options: .init(control: true), server: server)
    try await silent.open()
    #expect(await silent.phoneClipboard(timeout: 0.3) == nil)
    async let answer = silent.setPhoneClipboard("x", timeout: 20)
    try await Task.sleep(for: .milliseconds(100))
    silent.close()
    #expect(await answer == false)
}

@Test func commandsAreWrittenTheWayThePhoneReadsThem() {
    #expect(PhoneCommand.key(4, down: true).data == Data([0, 0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0]))
    #expect(PhoneCommand.type("é").data == Data([1, 0, 0, 0, 2, 0xC3, 0xA9]))
    let touch = PhoneCommand.touch(.up, at: CGPoint(x: 5000, y: -3), in: CGSize(width: 320, height: 640), finger: 1).data
    #expect(touch.count == 32)
    #expect(Array(touch[10..<22]) == [0, 0, 1, 63, 0, 0, 0, 0, 1, 64, 2, 128]) // kept inside the picture
    #expect(PhoneCommand.scroll(CGVector(dx: 0, dy: -99), at: .zero, in: CGSize(width: 1, height: 1)).data.count == 21)
    #expect(PhoneCommand.touch(.move, at: CGPoint(x: CGFloat.nan, y: .infinity), in: .zero).data.count == 32)
    #expect(PhoneCommand.setClipboard("ab", sequence: 7, paste: true).data == Data([9, 0, 0, 0, 0, 0, 0, 0, 7, 1, 0, 0, 0, 2, 97, 98]))
    // Too long: cut between two characters, never in the middle of one.
    let typed = PhoneCommand.type(String(repeating: "€", count: 200)).data
    #expect(typed.count == 5 + 300 && String(data: typed.dropFirst(5), encoding: .utf8) != nil)
    let cut = PhoneCommand.type("a" + String(repeating: "€", count: 200)).data
    #expect(cut.count == 5 + 298 && String(data: cut.dropFirst(5), encoding: .utf8) != nil)
}

@Test func damagedVideoNeverCrashesAndHugeOnesAreRefused() throws {
    #expect(throws: PhoneLink.Problem.self) { try PhoneVideoReader.header(FakeVideo.header(0, 100_000_000)) }
    #expect(throws: PhoneLink.Problem.self) { try PhoneVideoReader.header(FakeVideo.header(1 << 63 | 99_999, 5)) }
    #expect(throws: PhoneLink.Problem.self) { try PhoneVideoReader.header(Data([1, 2, 3])) }
    #expect(PhoneVideoReader.pieces(Data([0, 0, 0, 1, 7, 8, 0, 0, 1, 9])) == [Data([7, 8]), Data([9])])
    var random = SystemRandomNumberGenerator()
    let good = Data(try FakeVideo.stream(frames: 2).dropFirst(16 + 12))
    for _ in 0..<400 {
        var bad = good
        for _ in 0..<Int.random(in: 1...40, using: &random) { bad[bad.startIndex + Int.random(in: 0..<bad.count, using: &random)] = UInt8.random(in: 0...255, using: &random) }
        var reader = PhoneVideoReader()
        try? reader.configure(bad.prefix(Int.random(in: 0...60, using: &random)))
        _ = reader.sample(bad, microseconds: 0, isKey: true)
        _ = try? PhoneVideoReader.header(bad.prefix(12))
    }
}

@Test func placesInTheViewBecomePlacesOnThePhone() {
    let picture = CGSize(width: 300, height: 600), bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
    #expect(PhoneScreenView.pictureFrame(picture, in: bounds) == CGRect(x: 50, y: 0, width: 100, height: 200))
    #expect(PhoneScreenView.pointInPicture(CGPoint(x: 100, y: 100), picture: picture, bounds: bounds) == CGPoint(x: 150, y: 300))
    #expect(PhoneScreenView.pointInPicture(CGPoint(x: 10, y: 100), picture: picture, bounds: bounds) == nil)
    #expect(PhoneScreenView.pointInPicture(CGPoint(x: 10, y: 999), picture: picture, bounds: bounds, clamped: true) == CGPoint(x: 0, y: 599))
    #expect(PhoneScreenView.pointInPicture(.zero, picture: .zero, bounds: bounds, clamped: true) == nil)
}

/// Like the mirror window: sideways Android counts the other way round, and a slow click of a wheel (0.1 for macOS) is a whole one.
@MainActor
@Test func scrollingGoesTheSameWayAsInTheMirror() throws {
    func scroll(_ units: CGScrollEventUnit, x: Double, y: Double) throws -> CGVector {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0))
        if units == .line {
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: y)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: x)
        }
        return PhoneScreenView.scroll(try #require(NSEvent(cgEvent: event)))
    }
    #expect(try scroll(.pixel, x: 30, y: -20) == CGVector(dx: -3, dy: -2)) // two fingers on a trackpad
    #expect(try scroll(.line, x: 0, y: 0.1) == CGVector(dx: 0, dy: 1))
    #expect(try scroll(.line, x: 0, y: -0.1) == CGVector(dx: 0, dy: -1))
    #expect(try scroll(.line, x: 0.1, y: 0) == CGVector(dx: -1, dy: 0))
    #expect(try scroll(.line, x: 0, y: 3) == CGVector(dx: 0, dy: 3))
}

/// The phone may send a little more than this Mac may send to it.
@Test(.timeLimit(.minutes(1))) func theLongestClipboardOfAPhoneArrives() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let longest = (1 << 18) - 5
    try phone.set("clipboard.txt", String(repeating: "x", count: longest))
    let link = PhoneLink(adb: phone.adb, serial: phone.serial, options: .init(control: true), server: server)
    try await link.open()
    #expect(await link.phoneClipboard(timeout: 20)?.utf8.count == longest)
    #expect(link.isOpen)
    // More than that never comes from a phone.
    try phone.set("clipboard.txt", String(repeating: "x", count: longest + 1))
    #expect(await link.phoneClipboard(timeout: 20) == nil)
    #expect(!link.isOpen)
}

/// "é" goes in through the phone's clipboard, and whoever shares the clipboard hears about it first. "e" is simply typed.
@MainActor
@Test(.timeLimit(.minutes(1))) func aTypedAccentIsAnnouncedBeforeItGoesThroughTheClipboard() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let link = PhoneLink(adb: phone.adb, serial: phone.serial, options: .init(control: true), server: server)
    var announced: [String] = []
    link.onTypedPaste = { announced.append($0) }
    try await link.open()
    defer { link.close() }
    let view = PhoneScreenView(frame: NSRect(x: 0, y: 0, width: 100, height: 200))
    view.show(link)
    for letter in ["e", "é"] {
        view.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                        characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: 14)))
    }
    #expect(announced == ["é"])
    #expect(await waitUntil { phone.has("clipboard.txt") })
    #expect(await link.phoneClipboard() == "é")
}

@Test func theServerIsToldTheRightVersion() {
    #expect(PhoneLink.Server.version("scrcpy 5.0.1 <https://github.com/Genymobile/scrcpy>\n\nDependencies") == "5.0.1")
    #expect(PhoneLink.Server.version("scrcpy 5.0.1;reboot") == nil)
    #expect(PhoneLink.Server.version("") == nil)
    #expect(PhoneLink.serverOptions(.init(control: true), scid: "1234567;") == nil)
    #expect(PhoneLink.serverOptions(.init(video: .init(source: .camera(front: false), cameraRatio: "16:9;x")), scid: "12345678") == nil)
}
