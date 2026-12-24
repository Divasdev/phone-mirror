import CryptoKit
import Foundation
import Testing
@testable import PhoneMirror

// "Update Now", from the signed announcement to the swapped app. Nothing here goes online or touches the
// installed app: the "app" is a tiny signed bundle in a temporary folder, and the key is a throwaway one.

private struct Workshop {
    let folder: URL
    let key = Curve25519.Signing.PrivateKey()
    var installed: URL { folder.appendingPathComponent("Applications/Phone Mirror.app") }

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("updater-\(UUID())")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Applications"), withIntermediateDirectories: true)
        try makeApp(at: installed, version: "1.0", build: 1)
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }

    func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "\(tool) \(arguments)")
    }

    func makeApp(at app: URL, version: String, build: Int, id: String = "in.phonemirror.app", system: String = "14.0") throws {
        let contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: contents.appendingPathComponent("MacOS/PhoneMirror").path)
        try Data("notes \(version)".utf8).write(to: contents.appendingPathComponent("Resources/notes.txt"))
        let info = ["CFBundleIdentifier": id, "CFBundleExecutable": "PhoneMirror", "CFBundlePackageType": "APPL",
                    "CFBundleShortVersionString": version, "CFBundleVersion": String(build), "LSMinimumSystemVersion": system]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
    }

    /// A disk image with an app in it, as release.sh makes them.
    func makeImage(version: String = "2.0", build: Int = 2, id: String = "in.phonemirror.app", system: String = "14.0",
                   spoil: (URL) throws -> Void = { _ in }) throws -> URL {
        let stage = folder.appendingPathComponent("stage-\(UUID())")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        let app = stage.appendingPathComponent("Phone Mirror.app")
        try makeApp(at: app, version: version, build: build, id: id, system: system)
        try spoil(app)
        let image = folder.appendingPathComponent("\(UUID()).dmg")
        try run("/usr/bin/hdiutil", ["create", "-volname", "Phone Mirror test", "-srcfolder", stage.path, "-fs", "HFS+", "-format", "UDZO", image.path])
        return image
    }

    /// What version.json would say about that image.
    func announce(_ image: URL, version: String = "2.0", build: Int = 2, signer: Curve25519.Signing.PrivateKey? = nil) throws -> NewVersion {
        let data = try Data(contentsOf: image)
        let sum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let text = "phone-mirror-update\n\(version)\n\(build)\n\(data.count)\n\(sum)"
        let signature = try (signer ?? key).signature(for: Data(text.utf8)).base64EncodedString()
        let feed: [String: Any] = ["version": version, "build": build, "headline": "New", "news": ["One thing"],
                                   "size": data.count, "sha256": sum, "signature": signature]
        return try #require(NewVersion.parse(JSONSerialization.data(withJSONObject: feed)))
    }

    func updater(serving image: URL, free: Bool = true) -> Updater {
        Updater(app: installed, key: key.publicKey,
                download: { _, target, progress in
                    try FileManager.default.copyItem(at: image, to: target)
                    progress(1)
                }, isFree: { free })
    }

    var installedVersion: String? {
        NSDictionary(contentsOf: installed.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    /// Runs the update and returns why it didn't work (nil if it did).
    func problem(_ updater: Updater, _ version: NewVersion) async -> String? {
        do { try await updater.install(version) { _ in }; return nil } catch { return (error as? Updater.Problem)?.reason ?? "\(error)" }
    }
}

private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Updater.Step] = []
    func add(_ step: Updater.Step) { lock.withLock { list.append(step) } }
    var all: [Updater.Step] { lock.withLock { list } }
}

/// Made away from the main thread: making a disk image takes a second or two, and other tests need that thread.
private func openWorkshop() async throws -> (shop: Workshop, image: URL, version: NewVersion) {
    try await Task.detached {
        let shop = try Workshop(), image = try shop.makeImage()
        return (shop, image, try shop.announce(image))
    }.value
}

/// One after the other: signing apps and making disk images keeps a thread waiting each time, and the other
/// tests need those threads.
@Suite(.serialized) struct UpdaterTests {
    @Test func anUpdateReplacesTheAppAndLeavesNothingBehind() async throws {
        let shop = try Workshop()
        defer { shop.remove() }
        let image = try shop.makeImage()
        let steps = Steps()
        try await shop.updater(serving: image).install(shop.announce(image)) { steps.add($0) }
        #expect(shop.installedVersion == "2.0")
        #expect(ToolLocator.BuiltInTools.isExactlyAsSigned(shop.installed))
        #expect(try FileManager.default.contentsOfDirectory(atPath: shop.folder.appendingPathComponent("Applications").path) == ["Phone Mirror.app"])
        #expect(steps.all == [.downloading(0), .downloading(1), .checking, .installing])
    }

    @Test func anUpdateThatIsNotExactlyWhatWasSignedIsRefused() async throws {
        let shop = try Workshop()
        defer { shop.remove() }
        let image = try shop.makeImage()
        let good = try shop.announce(image)

        // Signed by somebody else: refused before anything is downloaded.
        let stranger = try shop.announce(image, signer: Curve25519.Signing.PrivateKey())
        let never = Updater(app: shop.installed, key: shop.key.publicKey, download: { _, _, _ in Issue.record("downloaded an unsigned update") })
        #expect(await shop.problem(never, stranger)?.contains("isn’t signed") == true)
        // No signature at all.
        var bare = good
        bare.package = nil
        #expect(await shop.problem(never, bare)?.contains("isn’t signed") == true)

        // The announced file was swapped for another one, or one byte of it changed.
        let other = try shop.makeImage(version: "6.6", build: 66)
        #expect(await shop.problem(shop.updater(serving: other), good)?.contains("isn’t the file") == true)
        var bytes = try Data(contentsOf: image)
        bytes[bytes.count / 2] ^= 1
        let damaged = shop.folder.appendingPathComponent("damaged.dmg")
        try bytes.write(to: damaged)
        #expect(await shop.problem(shop.updater(serving: damaged), good)?.contains("isn’t the file") == true)

        // Correctly signed, but the app inside is another version, another program, broken, or too new for this Mac.
        let mislabelled = try shop.announce(other)
        #expect(await shop.problem(shop.updater(serving: other), mislabelled)?.contains("different version") == true)
        let foreign = try shop.makeImage(id: "com.example.other")
        #expect(await shop.problem(shop.updater(serving: foreign), try shop.announce(foreign))?.contains("different version") == true)
        let broken = try shop.makeImage { try Data("changed".utf8).write(to: $0.appendingPathComponent("Contents/Resources/notes.txt")) }
        #expect(await shop.problem(shop.updater(serving: broken), try shop.announce(broken))?.contains("damaged") == true)
        let future = try shop.makeImage(system: "99.0")
        #expect(await shop.problem(shop.updater(serving: future), try shop.announce(future))?.contains("needs macOS 99.0") == true)

        // Fine, but the phone is in use.
        #expect(await shop.problem(shop.updater(serving: image, free: false), good)?.contains("in use") == true)

        #expect(shop.installedVersion == "1.0")
        #expect(ToolLocator.BuiltInTools.isExactlyAsSigned(shop.installed))
    }

    @Test func onlyACopyThatCanBeReplacedOffersToUpdateItself() throws {
        let shop = try Workshop()
        defer { shop.remove() }
        #expect(Updater.canReplace(shop.installed))
        #expect(!Updater.canReplace(shop.folder))                                             // not an app
        #expect(!Updater.canReplace(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/1/d/Phone Mirror.app")))
        #expect(!Updater.canReplace(URL(fileURLWithPath: "/System/Applications/Calculator.app"))) // a folder nobody may change
    }

    @Test func theAnnouncementOfADownloadIsReadStrictly() throws {
        let sum = String(repeating: "a", count: 64), signature = Data(count: 64).base64EncodedString()
        #expect(UpdatePackage(["size": 5, "sha256": sum, "signature": signature]) != nil)
        let wrong: [[String: Any]] = [
            [:], ["size": 0, "sha256": sum, "signature": signature], ["size": UpdatePackage.maxBytes + 1, "sha256": sum, "signature": signature],
            ["size": "5", "sha256": sum, "signature": signature], ["size": 5, "sha256": sum.uppercased(), "signature": signature],
            ["size": 5, "sha256": "abc", "signature": signature], ["size": 5, "sha256": sum, "signature": "AAAA"], ["size": 5, "sha256": sum],
        ]
        for object in wrong { #expect(UpdatePackage(object) == nil) }
        // A feed without it (or with a broken one) is still news: the window then offers the download page.
        let feed = Data(#"{"version": "9.0", "build": 900, "headline": "New", "news": ["One"], "size": 1}"#.utf8)
        let version = try #require(NewVersion.parse(feed))
        #expect(version.package == nil)
    }

    @Test func theNewCopyWaitsForTheOldOneToQuit() async throws {
        #expect(Updater.previousProcess(["PhoneMirror"]) == nil)
        #expect(Updater.previousProcess(["PhoneMirror", "--after-update"]) == nil)
        #expect(Updater.previousProcess(["PhoneMirror", "--after-update", "1"]) == nil)
        #expect(Updater.previousProcess(["PhoneMirror", "--after-update", "4321"]) == 4321)

        let old = Process()
        old.executableURL = URL(fileURLWithPath: "/bin/sleep")
        old.arguments = ["0.6"]
        try old.run()
        let start = Date()
        await Updater.waitForPrevious(old.processIdentifier)
        #expect(Date().timeIntervalSince(start) > 0.3)
        #expect(Date().timeIntervalSince(start) < 15)
    }

    @MainActor
    @Test func theWindowTellsWhyAnUpdateDidNotWork() async throws {
        let (shop, image, version) = try await openWorkshop()
        defer { shop.remove() }

        var restarted = false
        let good = UpdateWindowModel(version: version, updater: shop.updater(serving: image), restart: { restarted = true; return true })
        #expect(good.canUpdateItself)
        let busy = UpdateWindowModel(version: version, updater: shop.updater(serving: image, free: false), restart: { restarted = true; return true })
        busy.updateNow()
        #expect(busy.isUpdating)
        for _ in 0..<600 where busy.isUpdating { try await Task.sleep(for: .milliseconds(50)) }
        #expect(busy.problem?.contains("in use") == true)
        #expect(!restarted && shop.installedVersion == "1.0")

        good.updateNow()
        for _ in 0..<600 where !restarted { try await Task.sleep(for: .milliseconds(50)) }
        #expect(restarted && shop.installedVersion == "2.0")
        #expect(good.step == .installing) // stays until the app has quit

        // Called off while downloading: no error, nothing changed.
        let slow = Updater(app: shop.installed, key: shop.key.publicKey, download: { _, _, _ in try await Task.sleep(for: .seconds(60)) })
        let cancelled = UpdateWindowModel(version: version, updater: slow, restart: { Issue.record("restarted after a cancel"); return true })
        cancelled.updateNow()
        try await Task.sleep(for: .milliseconds(100))
        cancelled.cancel()
        for _ in 0..<200 where cancelled.isUpdating { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!cancelled.isUpdating && cancelled.problem == nil)

        // An announcement signed by another key offers the download page only.
        let stranger = try shop.announce(image, signer: Curve25519.Signing.PrivateKey())
        #expect(!UpdateWindowModel(version: stranger, updater: shop.updater(serving: image)).canUpdateItself)
    }

    /// Cancel right after Update Now: macOS can report the end of the download before the app waits for it. The window
    /// then said “Downloading…” until the app was quit. (The request is never sent.)
    @Test(.timeLimit(.minutes(1))) func aDownloadThatEndsBeforeAnybodyWaitsStillAnswers() async throws {
        let package = try #require(UpdatePackage(["size": 5, "sha256": String(repeating: "a", count: 64), "signature": Data(count: 64).base64EncodedString()]))
        let download = UpdateDownload(package, handle: .nullDevice, progress: { _ in })
        let task = URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:9/")!)
        download.urlSession(.shared, task: task, didCompleteWithError: URLError(.cancelled))
        await #expect(throws: CancellationError.self) { try await withCheckedThrowingContinuation { download.wait($0) } }
    }
}
