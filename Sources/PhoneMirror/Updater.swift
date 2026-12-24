import AppKit
import CryptoKit
import Foundation

/// "Update Now": the owner's decision of 2026-12-22, which ends the old "no updater" rule.
///  - Only ever after a click. Nothing is downloaded or changed by itself.
///  - The download comes from one fixed address on www.phonemirror.in. It is installed only if it is,
///    byte for byte, the file that was signed with the key on the maker's own Mac (`UpdatePackage`), and
///    if the app in it is Phone Mirror, unbroken, and the version that was announced. So neither the
///    network nor a break-in at the web host can put another program on this Mac.
///  - If anything at all isn't right, the installed app stays as it is and the window offers the download
///    page, as before.

/// What version.json says about the download itself. Without it (or if it doesn't check out) there is no
/// "Update Now", only the download page.
struct UpdatePackage: Equatable {
    let size: Int
    let sha256: String
    let signature: Data

    static let maxBytes = 120 * 1024 * 1024

    init?(_ object: [String: Any]) {
        guard let size = object["size"] as? Int, (1...Self.maxBytes).contains(size),
              let sha256 = object["sha256"] as? String, sha256.count == 64,
              sha256.allSatisfy({ $0.isASCII && $0.isHexDigit && !$0.isUppercase }),
              let signature = (object["signature"] as? String).flatMap({ Data(base64Encoded: $0) }), signature.count == 64
        else { return nil }
        self.size = size
        self.sha256 = sha256
        self.signature = signature
    }

    /// The words that are signed: which version this is, and exactly which file.
    func signedText(version: String, build: Int) -> Data {
        Data("phone-mirror-update\n\(version)\n\(build)\n\(size)\n\(sha256)".utf8)
    }

    func isSigned(version: String, build: Int, by key: Curve25519.Signing.PublicKey) -> Bool {
        key.isValidSignature(signature, for: signedText(version: version, build: build))
    }
}

/// Downloads, checks and installs one update.
struct Updater {
    enum Step: Equatable {
        case downloading(Double)
        case checking
        case installing
    }

    /// Why it didn't work, in words that finish the sentence "Phone Mirror couldn't update itself: …".
    struct Problem: Error, Equatable {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    /// The public half of the update key (Scripts/release_key.swift has the other half's story).
    static let publicKey = try! Curve25519.Signing.PublicKey(
        rawRepresentation: Data(base64Encoded: "dXeiu9sbxaMjzo55dTFhNKJVz5iNVHn5tf6hIrXwtkQ=")!)
    static let address = URL(string: "https://www.phonemirror.in/download/Phone-Mirror.dmg")!
    static let bundleID = "in.phonemirror.app"

    /// Fetches the package into a file, reporting how much of it has arrived (0…1).
    typealias Download = @Sendable (UpdatePackage, URL, @escaping @Sendable (Double) -> Void) async throws -> Void

    let app: URL
    var key = Updater.publicKey
    var download: Download = { try await UpdateDownload.run($0, to: $1, progress: $2) }
    /// Asked right before the swap: a mirror may have been started while the download was running.
    var isFree: @Sendable () async -> Bool = { true }

    /// Can this copy of the app replace itself? Not when it runs from the disk image, from a folder this
    /// account can't change, or from the hidden place macOS puts an app that was never moved.
    static func canReplace(_ app: URL) -> Bool {
        guard app.pathExtension == "app", !app.path.contains("/AppTranslocation/") else { return false }
        return FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
            && FileManager.default.isWritableFile(atPath: app.path)
    }

    /// Runs the whole thing. When it returns, the new version is in place of the old one.
    func install(_ version: NewVersion, step: @escaping @Sendable (Step) -> Void) async throws {
        guard let package = version.package, package.isSigned(version: version.version, build: version.build, by: key) else {
            throw Problem("the update isn’t signed by Phone Mirror’s maker")
        }
        guard Self.canReplace(app) else { throw Problem("macOS doesn’t let this copy of the app be replaced") }
        let files = FileManager.default

        // A private folder on the same disk as the app, so that the last step is a plain swap.
        guard let work = try? files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true) else {
            throw Problem("there was no place to put the download")
        }
        defer { try? files.removeItem(at: work) }
        let image = work.appendingPathComponent("Phone-Mirror.dmg")

        step(.downloading(0))
        try await download(package, image) { step(.downloading($0)) }
        try Task.checkCancellation()

        step(.checking)
        try Self.check(image, is: package)
        let fresh = work.appendingPathComponent("Phone Mirror.app")
        try await Self.copyApp(outOf: image, to: fresh, work: work)
        try Self.check(app: fresh, is: version)
        guard await isFree() else { throw Problem("the phone is in use now. Stop the mirror, then click Update Now again") }
        try Task.checkCancellation()

        step(.installing)
        try Self.swap(app, with: fresh)
        // What was the old version is now in the work folder, and goes away with it.
    }

    // MARK: The checks

    static func check(_ image: URL, is package: UpdatePackage) throws {
        guard let handle = try? FileHandle(forReadingFrom: image) else { throw Problem("the download couldn’t be read") }
        defer { try? handle.close() }
        var hash = SHA256(), size = 0
        while let piece = try? handle.read(upToCount: 1 << 20), !piece.isEmpty {
            hash.update(data: piece)
            size += piece.count
        }
        let sum = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard size == package.size, sum == package.sha256 else {
            throw Problem("the download isn’t the file that was announced. Try again in a few minutes")
        }
    }

    /// Opens the disk image where nobody sees it, copies the app out, and closes it again.
    static func copyApp(outOf image: URL, to target: URL, work: URL) async throws {
        guard let hdiutil = ToolLocator.verifiedExecutable(atPath: "/usr/bin/hdiutil", allowedPrefixes: ["/usr/bin/"]) else {
            throw Problem("macOS’s disk image tool is missing")
        }
        let mount = work.appendingPathComponent("mount", isDirectory: true)
        try? FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        let environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let opened = await ProcessRunner.run(hdiutil, ["attach", image.path, "-readonly", "-nobrowse", "-noautoopen",
                                                       "-mountpoint", mount.path], environment: environment, timeout: 90)
        var problem: Problem?
        if opened.succeeded {
            let source = mount.appendingPathComponent("Phone Mirror.app")
            let type = (try? FileManager.default.attributesOfItem(atPath: source.path))?[.type] as? FileAttributeType
            if type != .typeDirectory {
                problem = Problem("the app wasn’t in the download")
            } else {
                do { try FileManager.default.copyItem(at: source, to: target) } catch { problem = Problem("the new version couldn’t be copied (is the disk full?)") }
            }
        } else {
            problem = Problem("the download couldn’t be opened")
        }
        // Also when attaching timed out: it may have been opened after all.
        _ = await ProcessRunner.run(hdiutil, ["detach", mount.path, "-force"], environment: environment, timeout: 30)
        if let problem { throw problem }
    }

    static func check(app: URL, is version: NewVersion) throws {
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == bundleID,
              info?["CFBundleVersion"] as? String == String(version.build),
              info?["CFBundleShortVersionString"] as? String == version.version else {
            throw Problem("the download is a different version than announced")
        }
        guard ToolLocator.BuiltInTools.isExactlyAsSigned(app) else { throw Problem("the new version is damaged") }
        if let needed = info?["LSMinimumSystemVersion"] as? String {
            let now = ProcessInfo.processInfo.operatingSystemVersion
            let mine = "\(now.majorVersion).\(now.minorVersion).\(now.patchVersion)"
            guard needed.compare(mine, options: .numeric) != .orderedDescending else { throw Problem("the new version needs macOS \(needed)") }
        }
    }

    /// Puts the new app in the old one's place in a single step: there is no moment without an app.
    static func swap(_ app: URL, with fresh: URL) throws {
        if renamex_np(fresh.path, app.path, UInt32(RENAME_SWAP)) == 0 { return }
        let why = errno
        if why == EPERM || why == EACCES {
            throw Problem("macOS didn’t allow it. Allow Phone Mirror in System Settings → Privacy & Security → App Management, or update by hand")
        }
        // A disk that can't swap: aside, in, and back again if that fails.
        let aside = fresh.deletingLastPathComponent().appendingPathComponent("old.app")
        guard rename(app.path, aside.path) == 0 else { throw Problem("the old version couldn’t be moved") }
        guard rename(fresh.path, app.path) == 0 else {
            rename(aside.path, app.path)
            throw Problem("the new version couldn’t be put in place")
        }
    }

    // MARK: Starting the new version

    static let afterUpdate = "--after-update"

    /// The process number of the old version, if this copy was just started by it.
    static func previousProcess(_ arguments: [String] = CommandLine.arguments) -> pid_t? {
        guard let index = arguments.firstIndex(of: afterUpdate), index + 1 < arguments.count,
              let number = pid_t(arguments[index + 1]), number > 1 else { return nil }
        return number
    }

    /// Waits until the old version has quit, so that the two never run side by side.
    static func waitForPrevious(_ process: pid_t, seconds: Double = 20) async {
        let end = Date().addingTimeInterval(seconds)
        while kill(process, 0) == 0, Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
    }
}

/// The download itself: one fixed address, no redirects, no cookies, no cache, and never more bytes than announced.
final class UpdateDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let package: UpdatePackage
    private let handle: FileHandle
    private let progress: @Sendable (Double) -> Void
    private var received = 0
    private var problem: Updater.Problem?
    /// Whoever waits for the end, or the end itself if it came first.
    private var waiting: CheckedContinuation<Void, Error>?
    private var ending: Result<Void, Error>?
    private let lock = NSLock()

    init(_ package: UpdatePackage, handle: FileHandle, progress: @escaping @Sendable (Double) -> Void) {
        self.package = package
        self.handle = handle
        self.progress = progress
    }

    static func run(_ package: UpdatePackage, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = try? FileHandle(forWritingTo: file) else { throw Updater.Problem("there was no place to put the download") }
        defer { try? handle.close() }
        let download = UpdateDownload(package, handle: handle, progress: progress)
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 30
        settings.timeoutIntervalForResource = 1800
        let session = URLSession(configuration: settings, delegate: download, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: Updater.address, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("PhoneMirror", forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download.wait(continuation)
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    /// A download that is called off before it has started reports its end at once, sometimes before anybody waits for
    /// it. Without this the window would say “Downloading…” until the app is quit.
    func wait(_ continuation: CheckedContinuation<Void, Error>) {
        lock.lock(); defer { lock.unlock() }
        if let ending { continuation.resume(with: ending) } else { waiting = continuation }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async
        -> URLSession.ResponseDisposition {
        if let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.host == Updater.address.host { return .allow }
        problem = .init("the website didn’t have the download")
        return .cancel
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard problem == nil else { return }
        received += data.count
        guard received <= package.size else {
            problem = .init("the download is bigger than announced. Try again in a few minutes")
            return dataTask.cancel()
        }
        do { try handle.write(contentsOf: data) } catch {
            problem = .init("the download couldn’t be saved (is the disk full?)")
            return dataTask.cancel()
        }
        progress(Double(received) / Double(package.size))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result: Result<Void, Error>
        if let problem { result = .failure(problem) }
        else if let error { result = .failure((error as? URLError)?.code == .cancelled ? CancellationError() : Updater.Problem("the download broke off. Check the internet connection")) }
        else { result = .success(()) }
        lock.lock(); defer { lock.unlock() }
        if let waiting { waiting.resume(with: result) } else { ending = result }
        waiting = nil
    }
}
