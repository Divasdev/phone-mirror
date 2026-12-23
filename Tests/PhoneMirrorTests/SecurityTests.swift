import Foundation
import Network
import Testing
@testable import PhoneMirror

// Attacks from the network and from odd input: everything that reads bytes or text from another
// device is fed random and damaged input here. The point is that nothing crashes the app (a crash
// is all an attacker on the same Wi-Fi would need to knock it over) and that nothing odd is let
// through. The random numbers come from a fixed seed, so every run feeds the same input.

/// A small, fast random number generator with a fixed starting point (SplitMix64).
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private func randomData(_ count: Int, _ rng: inout Seeded) -> Data {
    Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &rng) })
}

/// Damages a valid message the way a careless or hostile sender might: flipped bits, cut short,
/// stretched, a length byte set to its maximum, a piece repeated.
private func damaged(_ original: Data, _ rng: inout Seeded) -> Data {
    var bytes = [UInt8](original)
    for _ in 0..<Int.random(in: 1...4, using: &rng) {
        switch Int.random(in: 0..<6, using: &rng) {
        case 0 where !bytes.isEmpty:
            bytes[Int.random(in: 0..<bytes.count, using: &rng)] ^= UInt8(1 << Int.random(in: 0..<8, using: &rng))
        case 1 where !bytes.isEmpty:
            bytes.removeLast(Int.random(in: 1...bytes.count, using: &rng))
        case 2:
            let at = Int.random(in: 0...bytes.count, using: &rng)
            bytes.insert(contentsOf: [UInt8](randomData(Int.random(in: 1...16, using: &rng), &rng)), at: at)
        case 3 where !bytes.isEmpty:
            bytes[Int.random(in: 0..<bytes.count, using: &rng)] = [0xFF, 0x80, 0x00, 0x7F].randomElement(using: &rng)!
        case 4 where bytes.count > 2:
            let start = Int.random(in: 0..<bytes.count - 1, using: &rng)
            let piece = bytes[start..<min(bytes.count, start + Int.random(in: 1...8, using: &rng))]
            bytes.insert(contentsOf: piece, at: Int.random(in: 0...bytes.count, using: &rng))
        default:
            bytes.append(contentsOf: [0xFF, 0xFF, 0xFF, 0xFF, 0x0F])
        }
    }
    return Data(bytes)
}

/// Valid messages of every kind the Mac reads, as starting points for the damage.
private func sampleMessages() -> [Data] {
    let piece = OfflineFrame.PayloadPiece(id: 42, kind: .file, totalSize: 1000, offset: 0, isLast: false,
                                          body: Data("hello".utf8))
    var introduction = SharingFrame.Introduction()
    introduction.files = [.init(name: "photo.jpg", payloadID: 7, size: 1234),
                          .init(name: "../../etc/passwd", payloadID: 8, size: Int64.max)]
    introduction.texts = [.init(title: "a link", kind: .link, payloadID: 9, size: 20)]
    return [
        OfflineFrame.connectionRequest(endpointID: "ABCD", info: EndpointInfo(name: "Pixel 8", kind: .phone).encoded).encoded,
        OfflineFrame.connectionResponse(accepted: true).encoded,
        OfflineFrame.payload(piece).encoded,
        OfflineFrame.keepAlive(ack: false).encoded,
        OfflineFrame.disconnection.encoded,
        SharingFrame.introduction(introduction).encoded,
        SharingFrame.pairedKeyEncryption.encoded,
        SharingFrame.response(.accept).encoded,
        Ukey2.clientInit(random: Data(repeating: 1, count: 32), commitment: Data(repeating: 2, count: 64)),
        Ukey2.clientFinish(publicKey: QuickShareHandshake().publicKeyMessage),
        EndpointInfo(name: "A phone with a long name ✨", kind: .phone).encoded,
    ]
}

@Test func quickSharesMessageReadersNeverCrashOnDamagedOrRandomInput() {
    var rng = Seeded(state: 2026_11_26)
    let samples = sampleMessages()
    var refused = 0, read = 0
    for round in 0..<40_000 {
        let input = round % 4 == 0
            ? randomData(Int.random(in: 0...200, using: &rng), &rng)
            : damaged(samples[round % samples.count], &rng)
        // Each reader either understands the bytes or refuses them; it must never crash.
        if (try? ProtoMessage(input)) != nil { read += 1 } else { refused += 1 }
        _ = try? OfflineFrame(input)
        _ = try? SharingFrame(input)
        _ = EndpointInfo(input)
        for kind in [Ukey2.Kind.clientInit, .clientFinish, .alert] { _ = try? Ukey2.open(input, expecting: kind) }
        _ = QuickShareHandshake.fieldBytes(input)
        if let message = try? ProtoMessage(input) {
            for field in 1...6 {
                _ = message.string(field); _ = message.int(field); _ = message.int64(field)
                _ = try? message.messages(field)
            }
        }
    }
    #expect(read > 0 && refused > 0) // both kinds of input really were tried
}

@Test func theEncryptedLayerRefusesEverythingItDidNotSeal() throws {
    let phone = QuickShareHandshake(), mac = QuickShareHandshake()
    let hello = Data("client init".utf8), reply = Data("server init".utf8)
    var phoneSide = try phone.finish(peerKeyMessage: mac.publicKeyMessage, clientInit: hello, serverInit: reply, asServer: false)
    var macSide = try mac.finish(peerKeyMessage: phone.publicKeyMessage, clientInit: hello, serverInit: reply, asServer: true)
    var rng = Seeded(state: 7)
    let plain = OfflineFrame.keepAlive(ack: false).encoded
    let genuine = try phoneSide.seal(plain)

    // Each damaged or random message is tried on a fresh copy of the Mac's side (the channel is a
    // value, so a copy has its own message counter). Most are refused. A few are accepted: those
    // whose damage only touched the unsigned wrapper (an extra unknown field, say), which the
    // message format allows. What matters is that the content can never be changed: anything that
    // opens is exactly what the phone sealed.
    var accepted = 0
    for round in 0..<5_000 {
        let input = round % 2 == 0 ? damaged(genuine, &rng) : randomData(Int.random(in: 0...300, using: &rng), &rng)
        var attempt = macSide
        if let opened = try? attempt.open(input) {
            accepted += 1
            #expect(opened == plain)
        }
    }
    #expect(accepted < 250) // nearly everything damaged is refused outright
    // The real message opens once; the same message again is refused (no replays).
    #expect(try macSide.open(genuine) == plain)
    #expect(throws: SecureChannel.Failed.self) { try macSide.open(genuine) }

    // A key exchange with a damaged public key: either refused, or (when the damage only touched
    // the wrapper) the very same key. Only the phone's real key can open what the phone sealed.
    func point(_ message: Data) -> Data? {
        guard let key = try? ProtoMessage(message), let point = try? key.message(2),
              let x = point.bytes(1).flatMap(QuickShareHandshake.fieldBytes),
              let y = point.bytes(2).flatMap(QuickShareHandshake.fieldBytes) else { return nil }
        return x + y
    }
    let realPoint = point(phone.publicKeyMessage)
    var refusedKeys = 0
    for _ in 0..<2_000 {
        let junk = damaged(phone.publicKeyMessage, &rng)
        guard var channel = try? mac.finish(peerKeyMessage: junk, clientInit: hello, serverInit: reply, asServer: true) else {
            refusedKeys += 1
            continue
        }
        if (try? channel.open(genuine)) != nil { #expect(point(junk) == realPoint) }
    }
    #expect(refusedKeys > 1_500)
}

/// Names whose slashes Swift's characters don't show: glued to a joiner, an accent, a variation sign, or a sign
/// that belongs to what follows it. Found in the review of 2026-12-23; until then the first one left the folder.
private let hiddenSlashes = ["/\u{200D}../\u{200D}escaped.txt", "a/\u{301}b", "\u{600}/../\u{301}b", "/\u{FE0F}../\u{FE0F}c",
                             "..\u{200D}/\u{200D}..\u{200D}/\u{200D}d", "\\\u{200D}..\\\u{301}e"]

@Test func fileNamesAndLabelsFromAPhoneStayHarmless() {
    var rng = Seeded(state: 99)
    let nasty = ["../../../.ssh/authorized_keys", "/etc/passwd", ".hidden", "a\u{0}b", "a\nb.txt", "\u{202E}gpj.exe",
                 String(repeating: "x", count: 5000), "", ".", "..", "~/.zshrc", "con\u{7F}trol", "back\\slash",
                 "x" + String(repeating: "\u{301}", count: 400) + ".jpg"] + hiddenSlashes
    var inputs = nasty
    for _ in 0..<3_000 {
        let scalars = (0..<Int.random(in: 0...60, using: &rng)).compactMap { _ in
            Unicode.Scalar(UInt32.random(in: 0...0x2FFFF, using: &rng))
        }
        inputs.append(String(String.UnicodeScalarView(scalars)))
    }
    for raw in inputs {
        let name = QuickShareInbound.cleanFileName(raw)
        #expect(!name.isEmpty)
        // By code point: `contains("/")` doesn't see a "/" that is followed by an accent or a joiner.
        #expect(!name.unicodeScalars.contains("/") && name.unicodeScalars.first != ".", "\(raw.debugDescription)")
        #expect(Validation.isSafeFileName(name))
        #expect(!name.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F })
        #expect(name.utf8.count <= 255)
        _ = QuickShareInbound.cleanLabel(raw, fallback: "a phone")
    }
}

/// The few commands the phone's shell reads: no file name can end the quotes it stands in.
@Test func aFileNameCannotBecomeACommandOnThePhone() throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let mac = try phone.macFolder("mac")
    #expect(Validation.quotedPhonePath("/sdcard/DCIM/$(id) `id`; id.jpg") == "'/sdcard/DCIM/$(id) `id`; id.jpg'") // harmless in quotes
    for (number, name) in ["it's.jpg", "a'\u{301};id;'\u{301}.jpg", "a'\u{200D};id;'\u{200D}.jpg", "a\u{600}';id;\u{600}'.jpg"].enumerated() {
        let path = "/sdcard/DCIM/" + name
        #expect(Validation.quotedPhonePath(path) == nil)
        #expect(phone.adb.sizeBlocking(of: path, serial: phone.serial) == nil)
        #expect(!phone.adb.readStartBlocking(of: path, bytes: 65_536, into: mac.appendingPathComponent("\(number)"), serial: phone.serial))
    }
    #expect(phone.calls.isEmpty) // the phone was never asked
}

@Test func whatAdbAndScrcpyPrintIsReadSafely() {
    var rng = Seeded(state: 11)
    let pieces = ["List of devices attached", "device", "unauthorized", "model:", "\t", " ", ":", "5555",
                  "192.168.1.23", "8.8.8.8", "_adb-tls-pairing._tcp", "_adb-tls-connect._tcp", "List of apps:",
                  " * ", " - ", "com.example.app", "level:", "scale:", "status:", "-99999999999999999999",
                  "temperature:", "mWakefulness=", "fps", "(+", " frames skipped", "Frequency:", "src", "inet",
                  "Successfully paired", "[guid=", "]", "\n", "\r\n", "é", "😀", "\u{0}", "-s", ";", "$(reboot)"]
    for _ in 0..<5_000 {
        let text = (0..<Int.random(in: 0...40, using: &rng)).map { _ in pieces.randomElement(using: &rng)! }.joined()
        for device in ADB.parseDevices(text) { #expect(Validation.isSafeSerial(device.serial)) }
        for service in ADB.parseMDNSServices(text) {
            #expect(Validation.isPrivateLANIPv4(service.ip) && Validation.isValidPort(service.port))
            #expect(Validation.isSafeServiceName(service.name))
        }
        for app in ScrcpyOutput.apps(in: text) { #expect(Validation.isSafePackageName(app.package)) }
        if let battery = PhoneBattery(dumpsys: text) { #expect((0...100).contains(battery.percent)) }
        if let name = ADB.pairedName(text) { #expect(Validation.isSafeServiceName(name)) }
        if let encoder = ScrcpyOutput.hardwareH264Encoder(in: text) { #expect(Validation.isSafeEncoderName(encoder)) }
        _ = ADB.parseAwake(text); _ = ScrcpyOutput.fps(in: text); _ = ADB.parseWifiFrequency(text)
        if let ip = ADB.parseIPFromRoute(text) { #expect(Validation.parseIPv4(ip) != nil) }
        if let ip = ADB.parseIPFromAddr(text) { #expect(Validation.parseIPv4(ip) != nil) }
    }
}

@Test func aDeviceThatKeepsConnectingIsCutOff() {
    var budget = ConnectionBudget(perDevicePerMinute: 5)
    let start = Date()
    func allow(_ device: String, after seconds: Double) -> Bool {
        budget.allow(device, now: start.addingTimeInterval(seconds))
    }
    // A phone sharing five things in a minute is fine; the sixth try in that minute is not.
    let firstFive = (0..<5).map { allow("192.168.1.23", after: Double($0)) }
    #expect(firstFive == [true, true, true, true, true])
    let sixth = allow("192.168.1.23", after: 10)
    #expect(!sixth)
    // …and a minute later it may share again.
    let later = allow("192.168.1.23", after: 61)
    #expect(later)

    // A flood from many addresses never uses up another device's allowance: the person's own phone
    // still gets through while 100 other addresses are at their limit.
    for address in 0..<100 { for _ in 0..<6 { _ = allow("fe80::\(address)", after: 62) } }
    let ownPhone = allow("192.168.1.77", after: 63)
    #expect(ownPhone)

    // The port is not part of the device: every connection from a phone uses a new one.
    let a = NWEndpoint.hostPort(host: "192.168.1.23", port: 50001)
    let b = NWEndpoint.hostPort(host: "192.168.1.23", port: 50002)
    #expect(ConnectionBudget.device(a) == ConnectionBudget.device(b))
}
