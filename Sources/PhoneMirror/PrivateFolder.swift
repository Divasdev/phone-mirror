import Foundation

/// A folder of the app's own for files it only needs for a while: thumbnails being read and previews being
/// looked at. Only this Mac's user can open it (0700), nothing in it is meant to stay, and it is removed
/// when the window closes and when the app quits. If the app was killed before it could tidy up, the next
/// start does it (`removeLeftovers`): the folder's name says which running program it belongs to, because
/// two copies of the app can be open at the same time and must not remove each other's files.
final class PrivateFolder: @unchecked Sendable {
    static let namePrefix = "in.phonemirror.app.temporary-"

    private let parent: URL
    private let lock = NSLock()
    private var made: URL?
    private var number = 0

    init(in parent: URL = FileManager.default.temporaryDirectory) {
        self.parent = parent
    }

    deinit { remove() }

    /// The folder, if there is one right now.
    var url: URL? {
        lock.lock(); defer { lock.unlock() }
        return made
    }

    /// A place for one more file, in a folder of its own, so that the file can keep its real name (which is
    /// what Quick Look and the apps it hands files to show). nil when the disk doesn't let us.
    func place(for name: String) -> URL? {
        guard Validation.isSafeFileName(name) else { return nil }
        lock.lock(); defer { lock.unlock() }
        if made == nil {
            let folder = parent.appendingPathComponent("\(Self.namePrefix)\(getpid())-\(UUID().uuidString)", isDirectory: true)
            guard mkdir(folder.path, 0o700) == 0 else { return nil }
            made = folder
        }
        guard let made else { return nil }
        number += 1
        let own = made.appendingPathComponent("\(number)", isDirectory: true)
        guard mkdir(own.path, 0o700) == 0 else { return nil }
        return own.appendingPathComponent(name, isDirectory: false)
    }

    /// Removes one file given by `place(for:)`, together with the folder around it.
    func discard(_ file: URL) {
        let own = file.deletingLastPathComponent()
        guard let url, own.deletingLastPathComponent().standardizedFileURL == url.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: own)
    }

    /// Removes everything. The next `place(for:)` starts a new folder.
    func remove() {
        lock.lock()
        let folder = made
        made = nil
        lock.unlock()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// Removes the folders of copies of the app that no longer run. Returns how many there were.
    @discardableResult
    static func removeLeftovers(in parent: URL = FileManager.default.temporaryDirectory,
                                isRunning: (pid_t) -> Bool = { kill($0, 0) == 0 || errno == EPERM }) -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        var removed = 0
        for name in names where name.hasPrefix(namePrefix) {
            guard let pid = pid_t(name.dropFirst(namePrefix.count).prefix { $0 != "-" }), pid > 0,
                  pid != getpid(), !isRunning(pid) else { continue }
            let folder = parent.appendingPathComponent(name)
            // Only a real folder that belongs to this user.
            var info = stat()
            guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { continue }
            if (try? FileManager.default.removeItem(at: folder)) != nil { removed += 1 }
        }
        return removed
    }
}

extension URL {
    /// Marks a file that came from a phone the way browsers mark downloads, so that macOS checks it (an app
    /// or a script, say) before it is opened for the first time.
    func markAsFromPhone() {
        var values = URLResourceValues()
        values.quarantineProperties = ["LSQuarantineType": "LSQuarantineTypeOtherDownload",
                                       "LSQuarantineAgentName": "Phone Mirror"]
        var url = self
        try? url.setResourceValues(values)
    }
}
