import Foundation

/// Something on the phone that is about to be copied to the Mac.
struct PhoneItem {
    let name: String
    let path: String      // full phone path, e.g. /sdcard/DCIM/Camera/IMG_1.jpg
    let isFolder: Bool
    let size: Int64
}

/// Copies files between the Mac and the phone, one at a time, in the background.
/// It never replaces a file: on the phone (and in the Mac's Downloads) a new name is
/// chosen, like "photo (2).jpg", and a copy that would land on an existing Mac file is
/// refused.
final class FileTransfers: @unchecked Sendable {

    /// How one batch of copies went.
    struct Summary: Equatable {
        var copied = 0
        var failures: [String] = []   // one plain-English line per item that failed
        var cancelled = false
        var changedPhone = false      // something was sent to the phone
        /// Mac files that did and didn't reach the phone, so that only the missing ones are sent again.
        var sent: [URL] = []
        var unsent: [URL] = []
    }

    /// A reason that can be shown to the person (also what Finder gets for a failed drag).
    struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    /// Every copy waits its turn here. Files dragged out of the window are written on
    /// this queue too (AppKit asks for it), so they line up with everything else.
    let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "phonemirror.transfers"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// Both are called on the main thread: what is being copied right now, and how the
    /// batch went once nothing is left to copy.
    var onActivity: ((String) -> Void)?
    var onFinished: ((Summary) -> Void)?
    /// Bytes that have reached the phone so far, counted over the whole batch. Called on the main thread. When
    /// somebody listens, the phone is asked once a second how much of a big file has arrived.
    var onProgress: ((Int64) -> Void)?

    private let lock = NSLock()
    private var running: RunningProgram?
    private var cancelRequested = false
    private var summary = Summary()
    private var finished: Summary?

    var isBusy: Bool { queue.operationCount > 0 }

    /// The result of the most recent batch (nil while one is running or before the first).
    var lastSummary: Summary? {
        lock.lock(); defer { lock.unlock() }
        return finished
    }

    // MARK: Mac → phone

    /// Copies Mac files or folders into a folder on the phone.
    func send(_ urls: [URL], into folder: PhoneFolder, using adb: ADB, serial: String) {
        queue.addOperation { [self] in
            Self.names.begin()
            defer {
                Self.names.end()
                jobEnded()
            }
            begin(changesPhone: true)

            // Look at what is already in the folder, so nothing gets replaced.
            announce("Checking the folder on your phone…")
            guard case .files(let existing, _) = adb.listBlocking(folder, serial: serial) else {
                note(unsent: urls)
                record(folder.title, failure: "couldn’t look inside that folder on the phone, so nothing was copied")
                return
            }
            var taken = Set(existing.map { Self.diskName($0.name) })
            var arrived: Int64 = 0
            var newOnPhone: [String] = []
            // Also after "Stop": what has arrived should be seen.
            func showInGallery() {
                adb.showInGalleryBlocking(newOnPhone, serial: serial) { [self] process in
                    lock.lock(); defer { lock.unlock() }
                    running = process
                }
                newOnPhone = []
            }
            defer { showInGallery() }

            for (index, url) in urls.enumerated() {
                if isCancelled {
                    note(unsent: Array(urls[index...]))
                    break
                }
                // A file URL takes letters like "é" or "한" apart. The phone gets the name as people type it, or
                // searching for it there finds nothing.
                let original = url.lastPathComponent.precomposedStringWithCanonicalMapping
                guard Validation.isSafeFileName(original) else {
                    note(unsent: [url])
                    record(original, failure: "its name has characters the phone can’t use")
                    continue
                }
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]) else {
                    note(unsent: [url])
                    record(original, failure: "it can’t be read on this Mac")
                    continue
                }
                let name = Self.names.free(for: original, in: adb.executable.path + ":" + folder.path, taken: &taken)
                announce("Copying to your phone: \(original)" + Self.counter(index, of: urls.count))

                let bytes = values.isDirectory == true ? nil : values.fileSize.map(Int64.init)
                let growth = onProgress == nil || (bytes ?? 0) < Self.bigFile ? nil
                    : GrowthWatch(of: folder.path(of: name), using: adb, serial: serial) { [arrived] size in
                        self.report(arrived + min(size, bytes ?? 0))
                    }
                let result = adb.pushBlocking(url, to: folder.path(of: name), serial: serial,
                                              timeout: Self.timeout(forBytes: bytes), onStart: track)
                growth?.stop()
                arrived += bytes ?? 0
                report(arrived)
                if result.succeeded { note(sent: url) } else { note(unsent: [url]) }
                record(name, failure: result.succeeded ? nil : failureText(for: result))
                if result.succeeded { newOnPhone.append(folder.path(of: name)) }
                if newOnPhone.count == 20 { showInGallery() }
            }
        }
    }

    // MARK: Phone → Mac

    /// Copies phone files or folders into a folder on the Mac (used by "Save to Downloads").
    /// `whenDone` gets the new files, on the main thread.
    func save(_ items: [PhoneItem], into directory: URL, using adb: ADB, serial: String,
              whenDone: @escaping ([URL]) -> Void) {
        queue.addOperation { [self] in
            Self.names.begin()
            begin(changesPhone: false)
            let existing = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            var taken = Set(existing.map(Self.diskName))
            var saved: [URL] = []

            for (index, item) in items.enumerated() {
                if isCancelled { break }
                let destination = directory.appendingPathComponent(Self.names.free(for: item.name, in: "Mac:" + directory.path, taken: &taken))
                announce("Copying to your Mac: \(item.name)" + Self.counter(index, of: items.count))
                let failure = pull(item, to: destination, using: adb, serial: serial)
                record(item.name, failure: failure)
                if failure == nil { saved.append(destination) }
            }

            let result = saved
            Self.names.end()
            jobEnded()
            DispatchQueue.main.async { whenDone(result) }
        }
    }

    /// Writes one file that was dragged out of the window to the place it was dropped.
    /// AppKit calls this on `queue`; it returns nil when the copy worked.
    func writePromised(_ item: PhoneItem, to destination: URL, using adb: ADB, serial: String) -> Error? {
        defer { jobEnded() }
        begin(changesPhone: false)
        announce("Copying to your Mac: \(item.name)")
        let failure = pull(item, to: destination, using: adb, serial: serial)
        record(item.name, failure: failure)
        guard let failure else { return nil }
        return failure == Self.stopped ? CocoaError(.userCancelled) : Failure(reason: "\(item.name): \(failure)")
    }

    /// One `adb pull`. Returns nil when it worked, otherwise the reason.
    private func pull(_ item: PhoneItem, to destination: URL, using adb: ADB, serial: String) -> String? {
        if isCancelled { return Self.stopped }
        // Never replace something that is already on the Mac. (An empty file is fine: it
        // holds nothing, and may be a placeholder put there for this very copy.)
        guard !FileManager.default.fileExists(atPath: destination.path) || Self.isEmptyFile(destination) else {
            return "something with that name is already there"
        }
        let result = adb.pullBlocking(item.path, to: destination, serial: serial,
                                      timeout: Self.timeout(forBytes: item.isFolder ? nil : item.size),
                                      onStart: track)
        if result.succeeded {
            markAsFromPhone(destination, isFolder: item.isFolder)
            return nil
        }
        try? FileManager.default.removeItem(at: destination) // a half-copied file is of no use
        return failureText(for: result)
    }

    /// Marked like a download, and like a file that came with Quick Share: macOS looks at a program or a disk image
    /// before it is opened for the first time.
    private func markAsFromPhone(_ copy: URL, isFolder: Bool) {
        guard isFolder else { return copy.markAsFromPhone() }
        let inside = FileManager.default.enumerator(at: copy, includingPropertiesForKeys: [.isRegularFileKey])
        while let file = inside?.nextObject() as? URL {
            if (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { file.markAsFromPhone() }
        }
    }

    // MARK: Cancel

    /// Stops the copy that is running and skips the ones still waiting.
    func cancel() {
        guard isBusy else { return }
        lock.lock()
        cancelRequested = true
        let process = running
        lock.unlock()
        if let process, process.isRunning { process.terminate() }
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelRequested
    }

    /// Remembers the running adb so `cancel()` can stop it.
    private func track(_ process: RunningProgram) {
        lock.lock()
        running = process
        let stopNow = cancelRequested
        lock.unlock()
        if stopNow { process.terminate() }
    }

    // MARK: Keeping score

    private static let stopped = "stopped"

    private func begin(changesPhone: Bool) {
        lock.lock()
        finished = nil
        if changesPhone { summary.changedPhone = true }
        lock.unlock()
    }

    private func failureText(for result: ProcessResult) -> String {
        isCancelled ? Self.stopped : Self.reason(from: result)
    }

    private func record(_ name: String, failure: String?) {
        lock.lock(); defer { lock.unlock() }
        running = nil
        if let failure {
            if failure != Self.stopped { summary.failures.append("\(name): \(failure)") }
        } else {
            summary.copied += 1
        }
    }

    private func note(sent url: URL) {
        lock.lock(); defer { lock.unlock() }
        summary.sent.append(url)
    }

    private func note(unsent urls: [URL]) {
        lock.lock(); defer { lock.unlock() }
        summary.unsent += urls
    }

    private static let bigFile: Int64 = 8 << 20

    private func report(_ bytes: Int64) {
        DispatchQueue.main.async { self.onProgress?(bytes) }
    }

    private func announce(_ text: String) {
        let waiting = queue.operationCount - 1 // everything except the copy that is running
        let line = waiting > 0 ? "\(text) · \(waiting) more waiting" : text
        DispatchQueue.main.async { self.onActivity?(line) }
    }

    /// Called at the end of every job. When it was the last one, the batch is over.
    private func jobEnded() {
        lock.lock()
        running = nil
        let isLast = queue.operationCount <= 1 // only this job is left
        var result = summary
        if isLast {
            result.cancelled = cancelRequested
            summary = Summary()
            cancelRequested = false
            finished = result
        }
        lock.unlock()
        if isLast { DispatchQueue.main.async { self.onFinished?(result) } }
    }

    // MARK: Small helpers

    /// " (2 of 5)" when several things are copied together.
    private static func counter(_ index: Int, of total: Int) -> String {
        total > 1 ? " (\(index + 1) of \(total))" : ""
    }

    /// The names chosen by all copies that are under way. Files, Recent Photos and Send to Phone each have their own queue,
    /// and a file that another one is about to copy isn't in the folder yet when this one looks. (Whose phone it is
    /// doesn't matter here: the same phone has two names while it is connected twice.)
    private static let names = ChosenNames()

    private final class ChosenNames: @unchecked Sendable {
        private let lock = NSLock()
        private var underWay = 0
        private var chosen: [String: Set<String>] = [:]

        /// Before the folder is looked at.
        func begin() {
            lock.lock(); defer { lock.unlock() }
            underWay += 1
        }

        /// Whoever looks into a folder from now on sees what was copied.
        func end() {
            lock.lock(); defer { lock.unlock() }
            underWay -= 1
            if underWay == 0 { chosen = [:] }
        }

        func free(for name: String, in folder: String, taken: inout Set<String>) -> String {
            lock.lock(); defer { lock.unlock() }
            let folder = FileTransfers.diskName(folder)
            let free = FileTransfers.freeName(for: name, taken: &taken, chosen: chosen[folder] ?? [])
            chosen[folder, default: []].insert(FileTransfers.diskName(free))
            return free
        }
    }

    /// "photo.jpg" → "photo (2).jpg" → "photo (3).jpg" … until the name is free.
    /// `taken` and `chosen` hold names as `diskName` writes them.
    static func freeName(for name: String, taken: inout Set<String>, chosen: Set<String> = []) -> String {
        var base = name, ending = ""
        if let dot = name.lastIndex(of: "."), dot != name.startIndex, name[dot...].utf8.count <= 20 { // else it is no ending
            base = String(name[..<dot])
            ending = String(name[dot...])
        }
        var candidate = name
        var number = 2
        while taken.contains(diskName(candidate)) || chosen.contains(diskName(candidate)) {
            let mark = " (\(number))\(ending)"
            // No disk takes more than 255 bytes: a long name makes room for the number.
            while base.utf8.count + mark.utf8.count > 255, !base.isEmpty { base.removeLast() }
            candidate = base + mark
            number += 1
        }
        taken.insert(diskName(candidate))
        return candidate
    }

    /// Two names with the same `diskName` are one file on phone storage and mostly on a Mac disk, too: "Photo.JPG"
    /// and "photo.jpg", "Straße" and "STRASSE", and on Android also "❤️" with and without its invisible sign.
    static func diskName(_ name: String) -> String {
        let visible = name.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint }
        return String(String.UnicodeScalarView(visible)).folding(options: .caseInsensitive, locale: nil)
    }

    private static func isEmptyFile(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        return values?.isRegularFile == true && values?.fileSize == 0
    }

    /// How long one copy may take before it is stopped. Generous: slow 2.4 GHz Wi-Fi
    /// manages about 1 MB a second, and this allows a tenth of that.
    static func timeout(forBytes bytes: Int64?) -> TimeInterval {
        guard let bytes else { return 2 * 3600 } // a folder: size not known
        return min(4 * 3600, 120 + Double(bytes) / 100_000)
    }

    /// Turns adb's output into a short reason.
    static func reason(from result: ProcessResult) -> String {
        if result.timedOut { return "it took too long and was stopped" }
        let text = result.combinedOutput.lowercased()
        let blocked = text.contains("permission denied") || text.contains("not permitted")

        if text.contains("no space left") { return "there isn’t enough free space" }
        if text.contains("remote symlink failed") { return "the folder contains a link to another place, which the phone can’t take" }
        if blocked && text.contains("remote") { return "the phone doesn’t allow using that folder" }
        if text.contains("operation not permitted") {
            return "macOS blocked that folder (allow Phone Mirror in System Settings → Privacy & Security → Files and Folders)"
        }
        if blocked { return "that folder can’t be used" }
        if text.contains("device offline") || text.contains("no devices") || text.contains("connection reset")
            || (text.contains("device") && text.contains("not found")) || text.hasSuffix("closed")
            // When the link breaks off in the middle, a copy to the phone says one of these, and one from the phone nothing.
            || text.contains(": no response: ") || text.contains("-byte write failed") || text.contains("failed to read copy response") || text.isEmpty {
            return "the phone was disconnected"
        }
        if text.contains("does not exist") || text.contains("no such file") { return "it is no longer there" }

        // Anything else: adb's own last line.
        let lastLine = result.combinedOutput.split(separator: "\n").last.map(String.init) ?? "adb gave no reason"
        return lastLine.replacingOccurrences(of: "adb: error: ", with: "")
    }
}

/// Asks the phone once a second how big a file has become there, while it is being copied. `adb push` itself only
/// shows its progress in a Terminal. If the phone doesn't say, there is simply no number.
private final class GrowthWatch: @unchecked Sendable {
    private let timer: DispatchSourceTimer
    private let lock = NSLock()
    private var stopped = false

    init(of path: String, using adb: ADB, serial: String, grown: @escaping (Int64) -> Void) {
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "phonemirror.transfers.growth", qos: .utility))
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            guard let size = adb.sizeBlocking(of: path, serial: serial), let self else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            if !self.stopped { grown(size) }
        }
        timer.resume()
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        stopped = true
        timer.cancel()
    }
}
