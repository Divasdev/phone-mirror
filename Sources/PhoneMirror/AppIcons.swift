import Compression
import ImageIO
import SwiftUI

/// The real icons of the phone's apps.
///
/// An icon is inside its app on the phone. Copying whole apps to the Mac for that would take minutes, so the
/// phone is asked only for the few small files an icon is made of (`unzip -p`, which reads and never writes),
/// and the Mac puts them together (ApkIcon.swift). Until an icon is there, and when an app has none that can
/// be drawn, the coloured letter tile is shown.
///
/// - Only icons that are on the screen are read, one or a few at a time, and it stops when they are gone.
/// - Privacy: which apps somebody has is their business. Icons are kept in memory only. On the Mac's disk are
///   just the icons of apps the person chose to keep here (pinned, in a workspace, or added to the Mac), in the
///   app's own cache folder, under names that say nothing. They are removed when the app isn't kept any more.
@MainActor
final class AppIcons {
    struct Picture: Equatable {
        let image: CGImage
        /// Drawn to the edges, so it gets the rounded shape. Otherwise it has a shape of its own.
        let fillsSquare: Bool
    }

    /// One app's icon. A tile watches only its own, so a new icon doesn't redraw the whole panel.
    final class Slot: ObservableObject {
        @Published fileprivate(set) var picture: Picture?
        fileprivate var viewers = 0, panelViewers = 0, version: String?, failedAt: Date?, used = 0
    }

    /// In memory: small pictures, enough for a tile on a sharp screen.
    nonisolated static let tileSize = 160
    static let mostInMemory = 250, mostOnDisk = 60

    let folder: URL
    private let hash: (String) -> String
    private var slots: [String: Slot] = [:]
    private var waiting: [String] = []
    private var running: [String: Task<Void, Never>] = [:]
    private var index: (serial: String, apps: [String: ApkOnPhone], readAt: Date)?
    private var indexing: Task<Void, Never>?
    private var clock = 0, panelIsOpen = true
    /// Off in tests that didn't bring a pretend phone: they must not talk to a real one.
    var mayRead = true
    private weak var state: AppState?

    /// - folder: where kept icons are saved.
    /// - hash: a name for something that only this Mac can make (PhoneProfiles.id).
    init(folder: URL, hash: @escaping (String) -> String) {
        self.folder = folder
        self.hash = hash
    }

    nonisolated static var cacheFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("in.phonemirror.app/App Icons")
    }

    func slot(_ package: String) -> Slot {
        if let slot = slots[package] { return slot }
        let slot = Slot()
        slots[package] = slot
        return slot
    }

    /// The apps whose icons may be on this Mac's disk.
    private var kept: Set<String> { state.map { $0.mac.keptApps($0) } ?? [] }

    /// For the tests: an icon without a phone.
    func put(_ picture: Picture, for package: String) { slot(package).picture = Self.small(picture) }

    // MARK: On the screen

    /// A tile for this app has appeared.
    func appeared(_ package: String, _ state: AppState, inPanel: Bool = false) {
        self.state = state
        let slot = slot(package)
        if inPanel { slot.panelViewers += 1 } else { slot.viewers += 1 }
        clock += 1
        slot.used = clock
        look(package, slot)
    }

    func disappeared(_ package: String, inPanel: Bool = false) {
        guard let slot = slots[package] else { return }
        if inPanel { slot.panelViewers = max(0, slot.panelViewers - 1) } else { slot.viewers = max(0, slot.viewers - 1) }
        stopReadingUnseen()
        forgetOldest()
    }

    /// The panel only hides when it is closed, so its tiles don't disappear. Nothing is read for them until it opens again.
    func panelChanged(isOpen: Bool) {
        panelIsOpen = isOpen
        stopReadingUnseen()
        if isOpen { for (package, slot) in slots where slot.panelViewers > 0 { look(package, slot) } }
    }

    private func isSeen(_ slot: Slot) -> Bool { slot.viewers > 0 || (panelIsOpen && slot.panelViewers > 0) }

    private func stopReadingUnseen() {
        waiting.removeAll { slots[$0].map(isSeen) != true }
        for (package, task) in running where slots[package].map(isSeen) != true { task.cancel() }
        if waiting.isEmpty, running.isEmpty { indexing?.cancel() }
    }

    /// Another phone is in use, or one has just been connected.
    func check(_ package: String, _ state: AppState) {
        self.state = state
        if let slot = slots[package], isSeen(slot) { look(package, slot) }
    }

    /// The list of the phone's apps was read again: try what didn't work before, and look for new versions.
    func listRead(_ state: AppState) {
        self.state = state
        index = nil
        for (package, slot) in slots {
            slot.failedAt = nil
            if isSeen(slot) { look(package, slot, afterNewList: true) }
        }
    }

    private func look(_ package: String, _ slot: Slot, afterNewList: Bool = false) {
        if slot.picture == nil, let saved = saved(package) { slot.picture = Self.small(saved) }
        let isMissing = slot.picture == nil || (kept.contains(package) && savedFile(package) == nil)
        if let failedAt = slot.failedAt, Date().timeIntervalSince(failedAt) < 60 { return }
        guard mayRead, isMissing || afterNewList || isOutdated(package, slot), state?.currentPhone?.isReady == true,
              running[package] == nil, !waiting.contains(package) else { return }
        waiting.append(package)
        next()
    }

    /// The phone has another version of the app than the one this icon is from.
    private func isOutdated(_ package: String, _ slot: Slot) -> Bool {
        guard let index, index.serial == state?.currentPhone?.serial, let app = index.apps[package] else { return false }
        if slot.version == nil, let file = savedFile(package), file.lastPathComponent.contains("-\(hash(package + app.version))-") {
            slot.version = app.version
        }
        return slot.version != app.version
    }

    // MARK: Reading

    private func next() {
        guard !waiting.isEmpty, let state, let adb = state.adb, let phone = state.currentPhone, phone.isReady else { return }
        guard let index, index.serial == phone.serial else {
            guard indexing == nil else { return }
            indexing = Task {
                let apps = await adb.appFiles(serial: phone.serial)
                indexing = nil
                guard !Task.isCancelled else { return }
                self.index = (phone.serial, apps, Date())
                next()
            }
            return
        }
        // Over Wi-Fi one after the other, so that a mirror keeps its share of the connection.
        while running.count < (phone.connection == .usb ? 3 : 1), !waiting.isEmpty {
            let package = waiting.removeFirst(), slot = slot(package)
            guard let app = index.apps[package] else { slot.failedAt = Date(); continue }
            let isMissing = slot.picture == nil || (kept.contains(package) && savedFile(package) == nil)
            guard isMissing || isOutdated(package, slot) else { continue }
            running[package] = Task {
                let icon = await app.icon(adb: adb, serial: phone.serial)
                running[package] = nil
                if let icon {
                    let picture = Picture(image: icon.image, fillsSquare: icon.fillsSquare)
                    slot.picture = Self.small(picture)
                    slot.version = app.version
                    if kept.contains(package) { save(picture, package, version: app.version) }
                } else if !Task.isCancelled {
                    // An app that was updated in the meantime is somewhere else now: ask once more where.
                    if let read = self.index?.readAt, Date().timeIntervalSince(read) > 30 {
                        self.index = nil
                        waiting.append(package)
                    } else { slot.failedAt = Date() }
                }
                next()
            }
        }
    }

    /// The icon in full size, for an app that is added to the Mac: from the disk, otherwise from the phone.
    func full(_ package: String, adb: ADB, phone: Device) async -> Picture? {
        if let saved = saved(package) { return saved }
        guard let app = await adb.appFiles(serial: phone.serial)[package], let icon = await app.icon(adb: adb, serial: phone.serial) else { return nil }
        let picture = Picture(image: icon.image, fillsSquare: icon.fillsSquare)
        let slot = slot(package)
        slot.picture = Self.small(picture)
        slot.version = app.version
        if kept.contains(package) { save(picture, package, version: app.version) }
        return picture
    }

    /// What is here already, as sharp as possible, without asking the phone.
    func picture(_ package: String) -> Picture? { saved(package) ?? slots[package]?.picture }

    var isIdle: Bool { waiting.isEmpty && running.isEmpty && indexing == nil }

    func stop() {
        waiting = []
        indexing?.cancel()
        for task in running.values { task.cancel() }
    }

    private func forgetOldest() {
        guard slots.count > Self.mostInMemory else { return }
        for (package, slot) in slots.sorted(by: { $0.value.used < $1.value.used }) where slot.viewers + slot.panelViewers == 0 && running[package] == nil {
            slots[package] = nil
            if slots.count <= Self.mostInMemory * 3 / 4 { return }
        }
    }

    // MARK: On disk

    // "<which app>-<which version>-<shape>.png", the first two as hashes that only this Mac can make.
    private func savedFile(_ package: String) -> URL? {
        guard kept.contains(package) else { return nil }
        let start = hash(package) + "-"
        guard let name = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.first(where: { $0.hasPrefix(start) }) else { return nil }
        return folder.appendingPathComponent(name)
    }

    private func saved(_ package: String) -> Picture? {
        guard let file = savedFile(package), let data = try? Data(contentsOf: file), data.count < 4_000_000,
              let image = IconPainter.picture(data) else { return nil }
        return Picture(image: image, fillsSquare: file.lastPathComponent.hasSuffix("-s.png"))
    }

    private func save(_ picture: Picture, _ package: String, version: String) {
        guard let data = Self.png(picture.image) else { return }
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let old = savedFile(package)
        let file = folder.appendingPathComponent("\(hash(package))-\(hash(package + version))-\(picture.fillsSquare ? "s" : "o").png")
        if let old, old != file { try? files.removeItem(at: old) }
        try? data.write(to: file, options: .atomic)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        tidy()
    }

    /// Removes the icons of apps that aren't kept any more.
    func tidy(_ state: AppState? = nil) {
        if let state { self.state = state }
        guard self.state != nil else { return }
        let starts = Set(kept.map(hash))
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        var count = 0
        for name in names where name.hasSuffix(".png") {
            count += 1
            if count > Self.mostOnDisk || !starts.contains(String(name.prefix { $0 != "-" })) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    // MARK: Pictures

    static func small(_ picture: Picture) -> Picture {
        guard picture.image.width > tileSize, let context = IconPainter.canvas(tileSize, tileSize) else { return picture }
        context.interpolationQuality = .high
        context.draw(picture.image, in: CGRect(x: 0, y: 0, width: tileSize, height: tileSize))
        return context.makeImage().map { Picture(image: $0, fillsSquare: picture.fillsSquare) } ?? picture
    }

    nonisolated static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, image, nil)
        return CGImageDestinationFinalize(to) ? data as Data : nil
    }
}

// MARK: - The app's file on the phone

/// Where an app is on the phone, and which version it is.
struct ApkOnPhone: Equatable {
    let package: String, path: String, version: String

    /// Lines like "package:/data/app/~~x==/com.example.a-y==/base.apk=com.example.a versionCode:123".
    static func list(_ text: String) -> [String: ApkOnPhone] {
        var apps: [String: ApkOnPhone] = [:]
        for line in text.split(whereSeparator: \.isNewline).prefix(5000) where line.hasPrefix("package:") {
            let words = line.dropFirst(8).split(separator: " ")
            guard let first = words.first, let equals = first.lastIndex(of: "=") else { continue }
            let package = String(first[first.index(after: equals)...]), path = String(first[..<equals])
            let version = words.first { $0.hasPrefix("versionCode:") }.map { String($0.dropFirst(12).prefix(20)) } ?? "0"
            guard Validation.isSafePackageName(package), isSafePath(path) else { continue }
            apps[package] = ApkOnPhone(package: package, path: path, version: version)
        }
        return apps
    }

    /// These two go into a line that the phone's shell reads, so only harmless characters get through.
    static func isSafePath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.hasSuffix(".apk") && path.utf8.count <= 400 && !path.contains("..")
            && path.utf8.allSatisfy { isPlain($0) || "/~=+,@-".utf8.contains($0) }
    }

    static func isSafeEntry(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 256 && !name.hasPrefix("-")
            && name.utf8.allSatisfy { isPlain($0) || "/-+$ ".utf8.contains($0) }
    }

    private static func isPlain(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 46 || byte == 95
    }

    static let mostPerFile = 4 << 20, mostPerTable = 32 << 20

    /// The line for the phone: one file out of an app, straight to the Mac, never more than the limit.
    static func command(_ path: String, _ entry: String) -> String? {
        guard isSafePath(path), isSafeEntry(entry) else { return nil }
        let line = "unzip -p '\(path)' '\(entry)' 2>/dev/null | head -c "
        // The table of an app's names, texts and colours is big, and shrinks well.
        return entry == "resources.arsc" ? line + "\(mostPerTable) | gzip -c" : line + "\(mostPerFile)"
    }

    /// Asks the phone for the pieces of the icon and draws it.
    func icon(adb: ADB, serial: String) async -> ApkIconReader.Icon? {
        var addOn: String?? = .none
        return await ApkIconReader(parts: 2) { part, name in
            var file = path
            if part == 1 {
                if addOn == nil {
                    let answer = await adb.bytes("pm path \(package) 2>/dev/null", serial: serial, limit: 64 * 1024) ?? Data()
                    addOn = .some(Self.addOn(String(decoding: answer, as: UTF8.self)))
                }
                guard let found = addOn ?? nil else { return nil }
                file = found
            }
            guard let line = Self.command(file, name),
                  let data = await adb.bytes(line, serial: serial, limit: Self.mostPerTable), !data.isEmpty else { return nil }
            return name == "resources.arsc" ? Gunzip.data(data, limit: Self.mostPerTable) : data
        }.icon()
    }

    /// Apps from the Play Store come in several files; one has the pictures for this phone's screen.
    static func addOn(_ text: String) -> String? {
        text.split(whereSeparator: \.isNewline).lazy.filter { $0.hasPrefix("package:") }.map { String($0.dropFirst(8)) }
            .first { path in
                let name = path.split(separator: "/").last ?? ""
                return name.hasPrefix("split_") && name.hasSuffix("dpi.apk") && isSafePath(path)
            }
    }
}

extension ADB {
    /// The files of all apps, asked for once for the whole list.
    func appFiles(serial: String) async -> [String: ApkOnPhone] {
        let answer = await bytes("pm list packages -f --show-versioncode --user 0 2>/dev/null", serial: serial, limit: 4 << 20)
        return ApkOnPhone.list(String(decoding: answer ?? Data(), as: UTF8.self))
    }

    /// What a command on the phone answers, byte for byte. Gives up at `limit`, after `timeout`, and when the task is cancelled.
    /// - command: read by the phone's shell, so it must be a fixed line or made of checked parts.
    func bytes(_ command: String, serial: String, limit: Int, timeout: TimeInterval = 20) async -> Data? {
        guard Validation.isSafeSerial(serial) else { return nil }
        let running = RunningProcess()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    let pipe = Pipe(), done = DispatchSemaphore(value: 0)
                    nonisolated(unsafe) var data = Data() // only read after `done`
                    DispatchQueue.global(qos: .utility).async {
                        while let more = try? pipe.fileHandleForReading.read(upToCount: 256 * 1024), !more.isEmpty {
                            guard data.count + more.count <= limit else { running.stop(); break }
                            data.append(more)
                        }
                        done.signal()
                    }
                    let result = ProcessRunner.runBlocking(executable, ["-s", serial, "exec-out", command], environment: environment,
                                                           timeout: timeout, standardOutput: pipe.fileHandleForWriting) { running.started($0) }
                    try? pipe.fileHandleForWriting.close()
                    done.wait()
                    continuation.resume(returning: result.succeeded && !running.isStopped ? data : nil)
                }
            }
        } onCancel: { running.stop() }
    }

    /// Lets a cancelled task end its program, also when it is just being started.
    private final class RunningProcess: @unchecked Sendable {
        private let lock = NSLock()
        private var process: RunningProgram?, stopped = false
        var isStopped: Bool { lock.withLock { stopped } }
        func started(_ process: RunningProgram) {
            lock.withLock {
                self.process = process
                if stopped { process.terminate() }
            }
        }
        func stop() {
            lock.withLock {
                stopped = true
                if let process, process.isRunning { process.terminate() }
            }
        }
    }
}

/// Unpacks what `gzip` has packed, up to a limit: a small file can claim to become a gigantic one.
enum Gunzip {
    static func data(_ packed: Data, limit: Int) -> Data? {
        let bytes = [UInt8](packed)
        guard bytes.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var at = 10
        if flags & 4 != 0 { at += 2 + Int(bytes[10]) + Int(bytes[11]) << 8 }
        for flag in [UInt8(8), 16] where flags & flag != 0 { // a name, a note: up to the next zero
            while at < bytes.count, bytes[at] != 0 { at += 1 }
            at += 1
        }
        if flags & 2 != 0 { at += 2 }
        guard at < bytes.count - 8 else { return nil }

        let room = 256 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: room)
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { buffer.deallocate(); stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(stream) }
        var result = Data()
        return bytes.withUnsafeBufferPointer { source -> Data? in
            stream.pointee.src_ptr = source.baseAddress! + at
            stream.pointee.src_size = source.count - at
            while true {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = room
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                guard status != COMPRESSION_STATUS_ERROR else { return nil }
                let count = room - stream.pointee.dst_size
                guard result.count + count <= limit else { return nil }
                result.append(buffer, count: count)
                if status == COMPRESSION_STATUS_END { return result }
                if count == 0 { return nil } // it ends in the middle
            }
        }
    }
}

// MARK: - Tiles

private struct IsInPanel: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Inside the menu bar panel, which stays alive while it is closed.
    var isInPanel: Bool {
        get { self[IsInPanel.self] }
        set { self[IsInPanel.self] = newValue }
    }
}

/// An app's icon, or a coloured tile with its first letter while there is none.
struct AppTile: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.isInPanel) private var isInPanel
    let app: PhoneApp
    var size: CGFloat = 26

    var body: some View {
        let icons = state.mac.icons
        TilePicture(slot: icons.slot(app.package), app: app, size: size)
            .onAppear { icons.appeared(app.package, state, inPanel: isInPanel) }
            .onDisappear { icons.disappeared(app.package, inPanel: isInPanel) }
            .onChange(of: state.currentPhone?.serial) { icons.check(app.package, state) }
            .id(app.package) // another app in the same place is another icon
    }

    private struct TilePicture: View {
        @ObservedObject var slot: AppIcons.Slot
        let app: PhoneApp
        let size: CGFloat

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            Group {
                if let picture = slot.picture {
                    let image = Image(decorative: picture.image, scale: 1).resizable().interpolation(.high)
                    if picture.fillsSquare {
                        image.clipShape(shape).overlay { shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                    } else { image }
                } else {
                    shape.fill(AppTile.palette[AppTile.colour(app.package)].gradient).overlay {
                        Text(app.name.first.map { String($0).uppercased() } ?? "?")
                            .font(.system(size: size * 0.5, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                    }
                }
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
        }
    }

    fileprivate static let palette: [Color] = rgb.map { Color(red: $0.0, green: $0.1, blue: $0.2) }
    static let rgb: [(Double, Double, Double)] = [
        (0.20, 0.48, 0.86), (0.16, 0.62, 0.48), (0.86, 0.42, 0.24), (0.53, 0.38, 0.80),
        (0.80, 0.30, 0.46), (0.15, 0.58, 0.68), (0.78, 0.56, 0.14), (0.38, 0.45, 0.56),
    ]

    /// The same colour for the same app, every time (Swift's own hash changes with every launch).
    static func colour(_ package: String) -> Int {
        let hash = package.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return Int((hash ^ (hash >> 13)) % 8)
    }
}
