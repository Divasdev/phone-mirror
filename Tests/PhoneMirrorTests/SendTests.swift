import CryptoKit
import Foundation
import Network
import Testing
@testable import PhoneMirror

// "Send to Phone": the app's sending side, against the app's own receiving side (over this Mac's
// loopback) and against the separately written Python phone in Tools/quickshare_fake_phone.py.

/// A device as it would be found on the Wi-Fi.
func nearbyDevice(_ name: String, kind: EndpointInfo.Kind = .phone, qr: ShareQRCode = ShareQRCode(),
                  qrData: Data? = nil) throws -> NearbyDevice {
    let service = QuickShareReceiver.serviceName()
    return try #require(NearbyDevice(serviceName: service,
                                     info: EndpointInfo(name: name, kind: kind, qrData: qrData).encoded.urlSafeBase64,
                                     endpoint: .hostPort(host: "127.0.0.1", port: 9), qr: qr))
}

/// Runs one transfer and collects what happened.
private final class Sender: @unchecked Sendable {
    let queue = DispatchQueue(label: "send-tests")
    private var outbound: QuickShareOutbound?
    private(set) var code: String?
    private(set) var progress: [Int64] = []
    private(set) var result: SendResult?
    var onProgress: (QuickShareOutbound, Int64) -> Void = { _, _ in }

    init(_ share: OutgoingShare, port: UInt16, qr: ShareQRCode? = nil, allowed: Bool = true) throws {
        outbound = try QuickShareOutbound(
            share, to: .hostPort(host: "127.0.0.1", port: .init(rawValue: port)!), queue: queue, macName: "Studio Mac",
            qr: qr, isAllowedPeer: { _ in allowed },
            events: .init(waiting: { [unowned self] in code = $0 },
                          progress: { [unowned self] done, _ in
                              progress.append(done)
                              onProgress(outbound!, done)
                          },
                          finished: { [unowned self] in result = $0 }))
    }

    func run() async throws -> SendResult {
        queue.async { [self] in outbound?.start() }
        let start = Date()
        while Date().timeIntervalSince(start) < 30 {
            if let result = queue.sync(execute: { result }) { return result }
            try await Task.sleep(for: .milliseconds(15))
        }
        Issue.record("the transfer never ended")
        return .failed("test timeout")
    }
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    let start = Date()
    while !condition(), Date().timeIntervalSince(start) < 15 { try await Task.sleep(for: .milliseconds(20)) }
}

private func temporaryFiles(_ contents: [(String, Data)]) throws -> (folder: URL, files: [URL]) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-send-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return (folder, try contents.map { name, data in
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    })
}

@MainActor
@Test(.timeLimit(.minutes(1))) func filesSentFromTheMacArriveUnchanged() async throws {
    let mac = try await TestMac()
    defer { mac.close() }
    let big = Data.random(1_700_003), exact = sampleData(512 * 1024)
    let (folder, files) = try temporaryFiles([("holiday video.mp4", big), ("one piece.jpg", exact), ("empty.txt", Data())])
    defer { try? FileManager.default.removeItem(at: folder) }

    let sender = try Sender(.files(files), port: mac.port)
    let result = try await sender.run()
    #expect(result == .sent)
    try await waitUntil { !mac.results.isEmpty }

    let share = try #require(mac.asked.first)
    #expect(share.sender == "Studio Mac")
    #expect(share.senderKind == .computer)
    #expect(share.code == sender.code)
    #expect(share.code.count == 4)
    #expect(mac.data("holiday video.mp4") == big)
    #expect(mac.data("one piece.jpg") == exact)
    #expect(mac.data("empty.txt") == Data())
    #expect(sender.progress.last == Int64(big.count + exact.count))
    #expect(sender.progress == sender.progress.sorted())
}

/// Files are opened when it is their turn (a program can't have hundreds open), so one of them can be
/// another file by then. That one isn't sent.
@MainActor
@Test(.timeLimit(.minutes(1))) func aFileThatWasExchangedMeanwhileIsNotSent() async throws {
    let mac = try await TestMac()
    defer { mac.close() }
    let (folder, files) = try temporaryFiles((0..<40).map { ("\($0).txt", Data("file \($0)".utf8)) })
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(try await Sender(.files(files), port: mac.port).run() == .sent)
    try await waitUntil { mac.files.count == 40 }
    #expect(mac.data("39.txt") == Data("file 39".utf8))

    let sender = try Sender(.files(files), port: mac.port)
    try FileManager.default.removeItem(at: files[20])
    let other = folder.appendingPathComponent("other")
    try Data("secret!".utf8).write(to: other)
    try FileManager.default.moveItem(at: other, to: files[20])
    guard case .failed(let why) = try await sender.run() else { Issue.record("it was sent"); return }
    #expect(why.contains("20.txt"))
}

@MainActor
@Test(.timeLimit(.minutes(1))) func textAndLinksCanBeSent() async throws {
    for (text, expected) in [("Buy milk 🥛\nand bread", ShareResult.text("Buy milk 🥛\nand bread")),
                             (" https://www.phonemirror.in/setup/ \n", .link("https://www.phonemirror.in/setup/"))] {
        let mac = try await TestMac()
        defer { mac.close() }
        let result = try await Sender(.text(text), port: mac.port).run()
        #expect(result == .sent)
        try await waitUntil { !mac.results.isEmpty }
        #expect(mac.results == [expected])
        #expect(mac.files.isEmpty)
    }
    #expect(!OutgoingShare.isLink("see https://example.com"))
    #expect(!OutgoingShare.isLink("ftp://example.com"))
    #expect(!OutgoingShare.isLink("milk"))
}

@MainActor
@Test(.timeLimit(.minutes(1))) func aDeclinedOrStoppedTransferSaysSo() async throws {
    let mac = try await TestMac()
    defer { mac.close() }
    let (folder, files) = try temporaryFiles([("video.mp4", Data(count: 12_000_000))])
    defer { try? FileManager.default.removeItem(at: folder) }

    mac.answer = false
    #expect(try await Sender(.files(files), port: mac.port).run() == .declined)
    #expect(mac.files.isEmpty)

    // Stopped on the sending Mac, half way through.
    mac.answer = true
    let sender = try Sender(.files(files), port: mac.port)
    sender.onProgress = { outbound, done in if done > 2_000_000 { outbound.stop() } }
    #expect(try await sender.run() == .stopped)
    try await waitUntil { mac.results.count == 2 }
    #expect(mac.results.last == .cancelledByPhone)
    #expect(mac.files.isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func sendingStaysOnTheLocalNetworkAndNeedsReadableFiles() async throws {
    let mac = try await TestMac()
    defer { mac.close() }
    let outside = try await Sender(.text("hi"), port: mac.port, allowed: false).run()
    guard case .failed = outside else {
        Issue.record("a device outside the local network must be refused, got \(outside)")
        return
    }
    #expect(mac.asked.isEmpty)
    #expect(throws: QuickShareOutbound.Unreadable.self) {
        _ = try Sender(.files([URL(fileURLWithPath: "/tmp/phonemirror-not-there.jpg")]), port: mac.port)
    }
    #expect(throws: QuickShareOutbound.Unreadable.self) { // a folder
        _ = try Sender(.files([FileManager.default.temporaryDirectory]), port: mac.port)
    }
}

@Test func aPhoneThatScannedTheCodeIsRecognised() throws {
    let qr = ShareQRCode(), other = ShareQRCode()
    #expect(qr.text.hasPrefix("https://quickshare.google/qrcode#key=AAAC")) // 00 00 02, then the key
    let key = try #require(Data(urlSafeBase64: String(qr.text.split(separator: "=")[1])))
    #expect(key.count == 35)
    #expect(qr.token.count == 16 && qr.token != other.token)

    // A phone that is visible to everyone.
    let visible = try nearbyDevice("Pixel 8", qr: qr, qrData: qr.token)
    #expect(visible.scanned && visible.name == "Pixel 8")
    #expect(try !nearbyDevice("Pixel 8", qr: other, qrData: qr.token).scanned)
    #expect(try !nearbyDevice("Pixel 8", qr: qr).scanned)

    // A hidden phone: no name of its own, the encrypted one inside.
    func hidden(_ data: Data?) -> NearbyDevice? {
        var bytes = Data([0x12]) + Data.random(16)
        if let data { bytes += Data([9, 2, 0, 0, 1, UInt8(data.count)]) + data }
        return NearbyDevice(serviceName: QuickShareReceiver.serviceName(), info: bytes.urlSafeBase64,
                            endpoint: .hostPort(host: "127.0.0.1", port: 9), qr: qr)
    }
    #expect(hidden(nil) == nil)
    #expect(try hidden(other.hiddenName("Mallory")) == nil)
    let found = try #require(try hidden(qr.hiddenName("My Phone")))
    #expect(found.scanned && found.name == "My Phone" && found.kind == .phone)

    // Announcements that aren't Quick Share's.
    let info = EndpointInfo(name: "x", kind: .phone).encoded.urlSafeBase64
    for name in ["", "printer", Data(repeating: 0x23, count: 10).urlSafeBase64] {
        #expect(NearbyDevice(serviceName: name, info: info, endpoint: .hostPort(host: "127.0.0.1", port: 9), qr: qr) == nil)
    }

    let auth = Data.random(32)
    let signature = try #require(qr.signature(for: auth))
    #expect(signature.count == 64 && qr.isValid(signature, for: auth))
    #expect(!qr.isValid(signature, for: Data.random(32)) && !other.isValid(signature, for: auth))
}

@MainActor
@Test(.timeLimit(.minutes(1))) func scanningTheCodeStartsTheTransferOnceAndOnlyForOneDevice() async throws {
    let mac = try await TestMac()
    defer { mac.close() }
    mac.answer = false
    let sending = PhoneSending()
    func scanned(_ name: String) throws -> NearbyDevice {
        let info = EndpointInfo(name: name, kind: .phone, qrData: sending.qr.token).encoded.urlSafeBase64
        return try #require(NearbyDevice(serviceName: QuickShareReceiver.serviceName(), info: info,
                                         endpoint: .hostPort(host: "127.0.0.1", port: .init(rawValue: mac.port)!), qr: sending.qr))
    }
    let phone = try scanned("Pixel 8"), copycat = try scanned("Pixel 8")

    // Nothing chosen yet: nothing happens. Two devices claiming the same scan: the person chooses.
    sending.show([phone])
    try await Task.sleep(for: .milliseconds(900))
    #expect(sending.step == .choosing && mac.asked.isEmpty)
    sending.kind = .text
    sending.text = "hello"
    sending.show([phone, copycat])
    try await waitUntil { sending.note != nil }
    #expect(sending.step == .choosing && sending.note != nil && mac.asked.isEmpty)

    let real = try scanned("Real phone")
    sending.show([real])
    try await waitUntil { sending.step == .done("Real phone", .declined) }
    #expect(mac.asked.count == 1)
    // After a "no", it takes a click to try again.
    sending.again(keepingFiles: true)
    sending.show([real])
    try await Task.sleep(for: .milliseconds(900))
    #expect(sending.step == .choosing && mac.asked.count == 1)
    mac.answer = true
    sending.send(to: real)
    try await waitUntil { sending.step == .done("Real phone", .sent) }
    #expect(sending.step == .done("Real phone", .sent))
}

@MainActor
@Test func onlyFilesCanBeAdded() throws {
    let (folder, files) = try temporaryFiles([("a.txt", Data("a".utf8)), ("b.txt", Data("bb".utf8))])
    defer { try? FileManager.default.removeItem(at: folder) }
    let sending = PhoneSending()
    #expect(sending.share == nil)
    sending.add(files + [files[0]])
    #expect(sending.files == files && sending.totalBytes == 3 && sending.note == nil)
    sending.add([folder])
    #expect(sending.files == files && sending.note?.contains("Compress") == true)
    sending.remove(files[0])
    #expect(sending.share == .files([files[1]]))
    sending.kind = .text
    sending.text = "  \n"
    #expect(sending.share == nil)
}

@MainActor
@Test(.timeLimit(.minutes(2))) func theSeparatelyWrittenPhoneCanReceive() async throws {
    guard let python = PythonPhone() else { return }
    let big = Data.random(1_300_000)
    let (folder, files) = try temporaryFiles([("holiday video.mp4", big), ("note.txt", Data("hello".utf8)), ("app.apk", Data("x".utf8)),
                                              ("nothing.bin", Data())])
    let saved = folder.appendingPathComponent("phone")
    try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    // Files, after "scanning" the QR code: the phone checks the Mac's signature with Google's rules.
    let qr = ShareQRCode()
    var code: String?
    let printed = try await python.receive(into: saved, ["--qr", qr.text]) { port in
        let sender = try Sender(.files(files), port: port, qr: qr)
        let result = try await sender.run()
        #expect(result == .sent)
        code = sender.code
    }
    #expect(printed.contains("QR VERIFIED") && printed.last == "DONE", "\(printed)")
    #expect(printed.contains("SENDER Studio Mac"))
    #expect(printed.contains("CODE \(code ?? "?")"))
    #expect(printed.contains("FILE VIDEO video/mp4 1300000 holiday video.mp4"))
    #expect(printed.contains("FILE UNKNOWN text/plain 5 note.txt"))
    #expect(printed.contains("FILE ANDROID_APP application/vnd.android.package-archive 1 app.apk"))
    #expect(try Data(contentsOf: saved.appendingPathComponent("holiday video.mp4")) == big)
    #expect(try Data(contentsOf: saved.appendingPathComponent("note.txt")) == Data("hello".utf8))
    #expect(try Data(contentsOf: saved.appendingPathComponent("nothing.bin")).isEmpty)

    // A phone that waits for the Mac to close, and one without room.
    let link = try await python.receive(into: saved, ["--wait-for-sender-to-close"]) { port in
        let result = try await Sender(.text("https://example.com/a?b=c"), port: port).run()
        #expect(result == .sent)
    }
    #expect(link.contains("TEXT URL 25 example.com") && link.contains("BODY 'https://example.com/a?b=c'") && link.last == "DONE", "\(link)")
    _ = try await python.receive(into: saved, ["--answer", "NOT_ENOUGH_SPACE"]) { port in
        let result = try await Sender(.text("hi"), port: port).run()
        #expect(result == .noSpace)
    }
}

@Test func randomAnnouncementsNeverCrashTheList() {
    var generator = SystemRandomNumberGenerator()
    let qr = ShareQRCode()
    for round in 0..<4000 {
        var info = EndpointInfo(name: "Pixel", kind: .phone, qrData: qr.token).encoded
        for _ in 0...(round % 6) { info[Int.random(in: 0..<info.count, using: &generator)] = .random(in: 0...255) }
        if round % 3 == 0 { info = info.prefix(Int.random(in: 0...info.count, using: &generator)) }
        let device = NearbyDevice(serviceName: QuickShareReceiver.serviceName(), info: Data(info).urlSafeBase64,
                                  endpoint: .hostPort(host: "127.0.0.1", port: 9), qr: qr)
        if let device { #expect(!device.name.isEmpty && device.name.count <= 60) }
    }
}
