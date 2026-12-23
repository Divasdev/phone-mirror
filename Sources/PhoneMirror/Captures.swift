import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// What the capture tools touch outside the app. The tests put in their own, so that they never write to the
/// real Desktop, change the clipboard or make a sound.
struct CaptureWorld {
    var desktop: () -> URL? = { FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first }
    var movies: () -> URL? = { FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first }
    var pasteboard: () -> NSPasteboard = { .general }
    var playSound: () -> Void = { NSSound(named: "Tink")?.play() }
    var showsWindows = true
}

enum CaptureKind: String, Codable {
    case screenshot, recording, camera

    var prefix: String {
        switch self {
        case .screenshot: return "Phone Screenshot"
        case .recording:  return "Phone Recording"
        case .camera:     return "Phone Camera"
        }
    }
    var ending: String { self == .screenshot ? "png" : "mp4" }
    var symbol: String { self == .screenshot ? "photo" : self == .camera ? "video" : "record.circle" }
}

// MARK: - Where they are saved

/// The two folders: screenshots go to the Desktop and recordings to Movies, unless the person chose others.
/// A chosen folder is remembered as a bookmark, macOS's own way of finding a folder again after it was
/// moved or renamed. It is looked at before every use: if it is gone, in the Trash or can't be written to,
/// the usual folder is used and the person is told.
struct CaptureFolders {
    let defaults: UserDefaults
    let world: CaptureWorld

    struct Place: Equatable {
        let url: URL
        /// Said on the card when it isn't the folder that was chosen.
        var note: String?
    }

    static func key(_ kind: CaptureKind) -> String { kind == .screenshot ? "screenshotFolder" : "recordingFolder" }

    func hasChoice(_ kind: CaptureKind) -> Bool { defaults.data(forKey: Self.key(kind)) != nil }

    func usual(_ kind: CaptureKind) -> URL? { kind == .screenshot ? world.desktop() : world.movies() }

    /// Remembers a folder; nil goes back to the usual one. Returns false when it can't be used.
    func choose(_ folder: URL?, for kind: CaptureKind) -> Bool {
        guard let folder else {
            defaults.removeObject(forKey: Self.key(kind))
            return true
        }
        guard Self.isUsable(folder), let bookmark = try? folder.bookmarkData() else { return false }
        defaults.set(bookmark, forKey: Self.key(kind))
        return true
    }

    func place(for kind: CaptureKind) -> Place? {
        let key = Self.key(kind)
        var name: String?
        if let bookmark = defaults.data(forKey: key) {
            var isStale = false
            // Without asking for a password or mounting a disk: a screenshot mustn't start with a question.
            if let folder = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                     relativeTo: nil, bookmarkDataIsStale: &isStale) {
                name = folder.lastPathComponent
                if Self.isUsable(folder) {
                    if isStale, let fresh = try? folder.bookmarkData() { defaults.set(fresh, forKey: key) }
                    return Place(url: folder)
                }
            }
            name = name ?? URL.resourceValues(forKeys: [.nameKey], fromBookmarkData: bookmark)?.name
        }
        guard let usual = usual(kind) else { return nil }
        guard hasChoice(kind) else { return Place(url: usual) }
        let chosen = name.map { "“\($0)”" } ?? "The folder you chose"
        return Place(url: usual, note: "\(chosen) can’t be used right now, so this is in “\(Self.name(usual))”.")
    }

    static func name(_ folder: URL) -> String { FileManager.default.displayName(atPath: folder.path) }

    static func isUsable(_ folder: URL) -> Bool {
        var isFolder: ObjCBool = false
        guard folder.isFileURL, FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue,
              access(folder.path, W_OK) == 0 else { return false }
        var relation = FileManager.URLRelationship.other
        try? FileManager.default.getRelationship(&relation, of: .trashDirectory, in: [], toItemAt: folder)
        return relation == .other
    }
}

// MARK: - The list of recent ones

/// One screenshot or recording that this app made.
struct Capture: Identifiable, Equatable {
    let id: UUID
    let kind: CaptureKind
    let date: Date
    /// Finds the file again, also after it was moved or renamed.
    let bookmark: Data

    /// Where the file is now. nil when it was deleted, or is on a disk that isn't connected.
    func locate() -> URL? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                 relativeTo: nil, bookmarkDataIsStale: &isStale),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// The name it had when it was made.
    var name: String { URL.resourceValues(forKeys: [.nameKey], fromBookmarkData: bookmark)?.name ?? kind.prefix }
}

/// Remembers the newest screenshots and recordings the app made: which kind, when, and a bookmark that leads to
/// the file. No pictures and nothing about the phone. At most 50. Taking one off the list, or clearing the
/// list, never touches the files.
@MainActor
final class CaptureStore: ObservableObject {
    static let limit = 50
    private static let key = "captures"
    private struct Saved: Codable {
        let kind: CaptureKind
        let date: Date
        let bookmark: Data
    }

    @Published private(set) var items: [Capture] = []
    /// Off: the list only lives as long as the app runs, and nothing is saved.
    @Published var isRemembered: Bool {
        didSet {
            defaults.set(isRemembered, forKey: "rememberCaptures")
            save()
        }
    }
    private let defaults: UserDefaults
    private var hasLoaded = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
        isRemembered = defaults.object(forKey: "rememberCaptures") as? Bool ?? true
    }

    /// Reads what was saved, the first time it is needed.
    func load() {
        guard !hasLoaded else { return }
        hasLoaded = true
        guard isRemembered, let data = defaults.data(forKey: Self.key),
              let saved = try? JSONDecoder().decode([Saved].self, from: data) else { return }
        items += saved.prefix(Self.limit - items.count).map { Capture(id: UUID(), kind: $0.kind, date: $0.date, bookmark: $0.bookmark) }
    }

    func add(_ file: URL, kind: CaptureKind, date: Date = Date()) {
        load()
        guard let bookmark = try? file.bookmarkData() else { return }
        items.insert(Capture(id: UUID(), kind: kind, date: date, bookmark: bookmark), at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        save()
    }

    func remove(_ ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
        save()
    }

    func clear() {
        hasLoaded = true
        items = []
        save()
    }

    private func save() {
        guard isRemembered, hasLoaded, !items.isEmpty,
              let data = try? JSONEncoder().encode(items.map { Saved(kind: $0.kind, date: $0.date, bookmark: $0.bookmark) }) else {
            // Switched on again before the list was ever read: leave what is saved alone.
            if !isRemembered || hasLoaded { defaults.removeObject(forKey: Self.key) }
            return
        }
        defaults.set(data, forKey: Self.key)
    }
}

/// A small picture of a screenshot or a video, and a few words about it.
enum CapturePreview {
    struct Look: @unchecked Sendable {
        var image: NSImage?
        var detail = ""
    }

    static func look(at file: URL, kind: CaptureKind, pixels: Int = 320) async -> Look {
        await Task.detached(priority: .userInitiated) {
            var look = Look()
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            let bytes = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            if kind == .screenshot {
                look.image = CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { small($0, pixels: pixels) }
                look.detail = bytes
            } else {
                let asset = AVURLAsset(url: file)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: pixels, height: pixels)
                if let picture = try? await generator.image(at: .zero).image { look.image = NSImage(cgImage: picture, size: .zero) }
                let seconds = (try? await asset.load(.duration))?.seconds ?? 0
                look.detail = seconds > 0 && seconds < 1e6 ? "\(RecordingClock.text(Int(seconds.rounded()))) · \(bytes)" : bytes
            }
            return look
        }.value
    }

    static func look(at png: Data, pixels: Int = 320) -> NSImage? {
        CGImageSourceCreateWithData(png as CFData, nil).flatMap { small($0, pixels: pixels) }
    }

    private static func small(_ source: CGImageSource, pixels: Int) -> NSImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { NSImage(cgImage: $0, size: .zero) }
    }
}

// MARK: - The clipboard

enum CaptureClipboard {
    /// The picture itself: PNG, and TIFF for the few apps that only know that.
    static func write(png: Data, to pasteboard: NSPasteboard) {
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        if let tiff = NSBitmapImageRep(data: png)?.representation(using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue]) {
            item.setData(tiff, forType: .tiff)
        }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    /// Screenshots as pictures, videos as files (that is what Finder, Mail and chat apps take).
    @discardableResult
    static func write(_ files: [URL], kinds: [CaptureKind], to pasteboard: NSPasteboard) -> Bool {
        if files.count == 1, kinds == [.screenshot], let png = try? Data(contentsOf: files[0]) {
            write(png: png, to: pasteboard)
            return true
        }
        guard !files.isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects(files as [NSURL])
    }
}
