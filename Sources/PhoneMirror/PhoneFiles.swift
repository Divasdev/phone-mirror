import Foundation

/// One file or folder on the phone, as reported by `adb ls`.
struct PhoneFile: Equatable {
    enum Kind { case file, folder, other }

    let name: String
    let kind: Kind
    let size: Int64
    let modified: Date

    var isFolder: Bool { kind == .folder }
    /// Shown in the Files window: real files and folders, without hidden "dot" files.
    var isListed: Bool { kind != .other && !name.hasPrefix(".") }
}

/// A folder inside the phone's shared storage, e.g. DCIM › Camera.
struct PhoneFolder: Hashable {
    /// The folder names below the shared storage; empty = the top of it.
    var names: [String] = []

    /// e.g. "/sdcard/DCIM/Camera"
    var path: String { ([Validation.phoneStorageRoot] + names).joined(separator: "/") }
    var title: String { names.last ?? "Internal storage" }
    /// e.g. "Internal storage › DCIM › Camera"
    var breadcrumb: String { (["Internal storage"] + names).joined(separator: " › ") }
    var parent: PhoneFolder? { names.isEmpty ? nil : PhoneFolder(names: Array(names.dropLast())) }

    func child(_ name: String) -> PhoneFolder { PhoneFolder(names: names + [name]) }
    /// The full phone path of something inside this folder.
    func path(of name: String) -> String { path + "/" + name }

    static let downloads = PhoneFolder(names: ["Download"])

    /// Shortcuts offered in the Files window.
    static let places: [(title: String, folder: PhoneFolder)] = [
        ("Downloads", .downloads),
        ("Camera", PhoneFolder(names: ["DCIM", "Camera"])),
        ("Screenshots", PhoneFolder(names: ["DCIM", "Screenshots"])),
        ("Pictures", PhoneFolder(names: ["Pictures"])),
        ("Movies", PhoneFolder(names: ["Movies"])),
        ("Documents", PhoneFolder(names: ["Documents"])),
        ("Internal storage", PhoneFolder()),
    ]
}

/// What `adb ls` found in a folder.
enum FolderListing {
    /// `folderSeen` is false when the phone sent nothing at all: the folder is empty,
    /// missing, or the phone doesn't allow reading it.
    case files([PhoneFile], folderSeen: Bool)
    case failed(String)
}

/// File commands. Like everything else in ADB, each one is an arguments array (no
/// shell on the Mac). They also use adb's own file service, so no shell runs on the
/// phone either: a file name can never be misread as a command.
extension ADB {

    private static func refused(_ why: String) -> ProcessResult {
        ProcessResult(exitCode: -1, stdout: "", stderr: "Refused: \(why)", timedOut: false)
    }

    /// Lists a folder (read-only).
    func list(_ folder: PhoneFolder, serial: String, timeout: TimeInterval = 20) async -> FolderListing {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: listBlocking(folder, serial: serial, timeout: timeout))
            }
        }
    }

    func listBlocking(_ folder: PhoneFolder, serial: String, timeout: TimeInterval = 20) -> FolderListing {
        guard Validation.isSafeSerial(serial), Validation.isSafePhonePath(folder.path) else {
            return .failed("Refused: that is not a folder in the phone’s shared storage.")
        }
        // A camera folder can hold thousands of photos, so keep a long output.
        let result = ProcessRunner.runBlocking(executable, ["-s", serial, "ls", folder.path],
                                               environment: environment, timeout: timeout,
                                               outputLimit: 8 * 1024 * 1024)
        guard result.succeeded else { return .failed(result.combinedOutput) }
        let parsed = ADB.parseListing(result.stdout)
        return .files(parsed.files, folderSeen: parsed.folderSeen)
    }

    /// `adb ls` prints one line per entry: three hexadecimal numbers (type and
    /// permissions, size, date), then the name exactly as it is:
    ///   000081b0 0003d090 66f6a1b2 Holiday photo.jpg
    static func parseListing(_ text: String) -> (files: [PhoneFile], folderSeen: Bool) {
        var files: [PhoneFile] = []
        var folderSeen = false
        // The bytes are cut, not Swift's characters: to Swift a space before an accent, or a line break after "\r", is
        // one other character, and a file would be missing here (and its name look free).
        for line in text.utf8.split(separator: UInt8(ascii: "\n")) {
            // At most 3 cuts, so a name with spaces stays in one piece.
            let fields = line.split(separator: UInt8(ascii: " "), maxSplits: 3, omittingEmptySubsequences: false).map(Substring.init)
            guard fields.count == 4,
                  let mode = UInt32(fields[0], radix: 16),
                  let size = UInt64(fields[1], radix: 16),
                  let seconds = UInt64(fields[2], radix: 16) else { continue }

            let name = String(fields[3])
            if name == "." || name == ".." { // the folder itself and its parent
                folderSeen = true
                continue
            }
            guard Validation.isSafeFileName(name) else { continue }

            let kind: PhoneFile.Kind
            switch mode & 0o170000 { // the "what is it" part of the number
            case 0o040000: kind = .folder
            case 0o100000: kind = .file
            default:       kind = .other // links and other special entries
            }
            files.append(PhoneFile(name: name, kind: kind,
                                   // A damaged entry can say anything. Kept to what can be added up and shown:
                                   // 16 TB, and the years 1 to 9999. A date before 1970 is a negative number.
                                   size: Int64(min(size, 1 << 44)),
                                   modified: Date(timeIntervalSince1970: min(max(TimeInterval(Int64(bitPattern: seconds)),
                                                                                 -62_135_596_800), 253_402_300_799))))
        }
        return (files, folderSeen)
    }

    /// `adb push`: copies a Mac file or folder to this exact path on the phone.
    func pushBlocking(_ local: URL, to phonePath: String, serial: String, timeout: TimeInterval,
                      onStart: ((RunningProgram) -> Void)? = nil) -> ProcessResult {
        guard Validation.isSafeSerial(serial), Validation.isSafePhonePath(phonePath),
              phonePath != Validation.phoneStorageRoot else {
            return ADB.refused("that is not a place in the phone’s shared storage.")
        }
        guard local.isFileURL, local.path.hasPrefix("/") else { return ADB.refused("not a file on this Mac.") }
        return ProcessRunner.runBlocking(executable, ["-s", serial, "push", local.path, phonePath],
                                         environment: environment, timeout: timeout, onStart: onStart)
    }

    /// Tells the phone's gallery about files that were just sent. Android keeps a file that came over adb hidden from gallery
    /// apps until it looks through its storage by itself, often only after a restart. This asks it to look at these files now,
    /// the way apps do. The phone's shell reads the command: every byte of a path that isn't a plain letter, digit, "/", "."
    /// "_" or "-" is written as "%" and two digits. Without an answer nothing is lost but time.
    func showInGalleryBlocking(_ phonePaths: [String], serial: String, onStart: ((RunningProgram) -> Void)? = nil) {
        guard Validation.isSafeSerial(serial) else { return }
        let longest = 3000 // old phones take 4 KB at once
        var line = ""
        func ask() {
            if !line.isEmpty { _ = ProcessRunner.runBlocking(executable, ["-s", serial, "shell", line], environment: environment, timeout: 20, onStart: onStart) }
            line = ""
        }
        for path in phonePaths where Validation.isSafePhonePath(path) {
            // (The number lets the message through to a part of Android that isn't running at the moment.)
            let command = "am broadcast --user 0 -f 0x01000000 -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file://" + ADB.percentEncoded(path)
            guard command.utf8.count <= longest else { continue }
            if line.utf8.count + command.utf8.count + 2 > longest { ask() }
            line += (line.isEmpty ? "" : "; ") + command
        }
        ask()
    }

    static func percentEncoded(_ path: String) -> String {
        path.utf8.map { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "/"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"): return String(UnicodeScalar(byte))
            default: return String(format: "%%%02X", byte)
            }
        }.joined()
    }

    /// How big a file on the phone is right now, or nil. The phone's shell reads this command, so the path is
    /// checked and quoted; a path with a quote in it isn't asked about.
    func sizeBlocking(of phonePath: String, serial: String) -> Int64? {
        guard Validation.isSafeSerial(serial), let quoted = Validation.quotedPhonePath(phonePath) else { return nil }
        let result = ProcessRunner.runBlocking(executable, ["-s", serial, "shell", "stat", "-c", "%s", quoted],
                                               environment: environment, timeout: 5)
        return result.succeeded ? Int64(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0 >= 0 ? $0 : nil } : nil
    }

    /// `adb pull -a`: copies a phone file or folder to this exact path on the Mac,
    /// keeping its date.
    func pullBlocking(_ phonePath: String, to local: URL, serial: String, timeout: TimeInterval,
                      onStart: ((RunningProgram) -> Void)? = nil) -> ProcessResult {
        guard Validation.isSafeSerial(serial), Validation.isSafePhonePath(phonePath),
              phonePath != Validation.phoneStorageRoot else {
            return ADB.refused("that is not a file in the phone’s shared storage.")
        }
        guard local.isFileURL, local.path.hasPrefix("/") else { return ADB.refused("not a place on this Mac.") }
        return ProcessRunner.runBlocking(executable, ["-s", serial, "pull", "-a", phonePath, local.path],
                                         environment: environment, timeout: timeout, onStart: onStart)
    }
}
