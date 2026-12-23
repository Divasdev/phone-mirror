import AppKit
import Testing
import UniformTypeIdentifiers

@testable @preconcurrency import PhoneMirror

/// "Send to Android" in Finder's menu. The tests call it the way macOS does, with a clipboard of their own;
/// that the entries show up in Finder can only be seen with the app installed.

private func infoPlist() throws -> [String: Any] {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Info.plist")
    return try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
}

@MainActor
@Test func theMenuEntriesAndTheAppAgree() throws {
    let plist = try infoPlist(), services = try #require(plist["NSServices"] as? [[String: Any]])
    let provider = SendServices { _ in }
    #expect(services.count == 2)
    for service in services {
        let message = try #require(service["NSMessage"] as? String)
        #expect(provider.responds(to: Selector("\(message):userData:error:")), "\(message)")
        #expect(service["NSPortName"] as? String == plist["CFBundleExecutable"] as? String)
        #expect(service["NSRequiredContext"] is [String: Any]) // without it macOS keeps the entry hidden
        #expect(((service["NSMenuItem"] as? [String: String])?["default"] ?? "").hasSuffix("to Android"))
        #expect(service["NSReturnTypes"] == nil) // it never changes the text it was given
    }
    // Every kind of file, but no folder.
    let types = try #require(services[0]["NSSendFileTypes"] as? [String]).compactMap { UTType($0) }
    #expect(types == [.data])
    for type in [UTType.jpeg, .pdf, .mpeg4Movie, .plainText, .zip, .heic, .mp3] { #expect(type.conforms(to: types[0])) }
    for type in [UTType.folder, .volume, .applicationBundle] { #expect(!type.conforms(to: types[0])) }
}

@MainActor
@Test func whatIsSelectedElsewhereIsHandedToTheWindow() async throws {
    let phone = try FakePhone(), board = ownPasteboard()
    defer { phone.remove(); board.releaseGlobally() }
    let folder = try phone.macFolder("mac")
    let files = try ["a.txt", "Grüße 👋.pdf", "it's; $(x).txt"].map { name in
        let url = folder.appendingPathComponent(name)
        try "x".write(to: url, atomically: true, encoding: .utf8)
        return url
    }
    var handed: [HandOver] = []
    let provider = SendServices { handed.append($0) }
    func call(_ message: String) -> String? {
        // As macOS does it: a place for an answer that belongs to nobody yet.
        let place = UnsafeMutablePointer<Unmanaged<NSString>?>.allocate(capacity: 1)
        place.initialize(to: nil)
        defer { place.deallocate() }
        let error = AutoreleasingUnsafeMutablePointer<NSString>(UnsafeMutableRawPointer(place).assumingMemoryBound(to: NSString.self))
        if message == "sendFilesToPhone" { provider.sendFilesToPhone(board, userData: nil, error: error) }
        else { provider.sendTextToPhone(board, userData: "", error: error) }
        return place.pointee?.takeUnretainedValue() as String?
    }

    board.clearContents()
    board.writeObjects(files.map { $0 as NSURL })
    #expect(call("sendFilesToPhone") == nil)
    #expect(handed.isEmpty) // the other app isn't kept waiting
    try await eventually { !handed.isEmpty }
    guard case .files(let got)? = handed.first else { Issue.record("no files"); return }
    #expect(got.map { $0.resolvingSymlinksInPath().path } == files.map { $0.resolvingSymlinksInPath().path })

    board.clearContents()
    board.setString("A text\nwith two lines", forType: .string)
    #expect(call("sendTextToPhone") == nil)
    try await eventually { handed.count == 2 }
    #expect(handed[1] == .text("A text\nwith two lines"))
    board.clearContents()
    board.setString("https://example.com/a", forType: .URL)
    #expect(call("sendTextToPhone") == nil)
    try await eventually { handed.count == 3 }
    #expect(handed[2] == .text("https://example.com/a"))

    // Nothing useful: the other app is told so, and no window opens.
    board.clearContents()
    board.setString(" \n", forType: .string)
    #expect(call("sendTextToPhone") != nil)
    #expect(call("sendFilesToPhone") != nil)
    try await Task.sleep(for: .milliseconds(100))
    #expect(handed.count == 3)

    // In the window: shown with the phone's name, and nothing is sent.
    let sending = PhoneSending(link: .init(adb: phone.adb), connected: .init(name: "Pixel 8", serial: phone.serial))
    handed.forEach(sending.take)
    #expect(sending.step == .choosing && phone.calls.isEmpty)
    sending.kind = .files
    #expect(sending.files == got)
}
