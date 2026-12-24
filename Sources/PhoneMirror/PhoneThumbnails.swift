import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Small pictures of the photos on the phone, for the Recent Photos window and the icons in Phone Files.
///
/// Fetching whole photos for that would be far too much: 4 MB each. Most camera photos carry a small copy of
/// themselves near the start of the file (the EXIF thumbnail), so only the first 80 KB are read: 2 % of a
/// 12-megapixel JPEG. A HEIC photo has its small copy inside too. Screenshots and pictures from chat apps
/// have none; they are small, so those are read completely, up to a limit. (Android's own ".thumbnails"
/// folders aren't used: their files are named by a number only Android can translate, so a wrong picture
/// could be shown.)
///
/// Only what is visible is asked for, a few at a time, newest request first; what scrolls away before its
/// turn is never read. The pictures live in memory. Everything is read-only for the phone.
@MainActor
final class PhoneThumbnails {
    /// Whose files these are. A new listing brings a new source, and old answers are ignored.
    struct Source {
        let adb: ADB
        let serial: String
    }

    var source: Source? {
        didSet { if source?.serial != oldValue?.serial { stop() } }
    }

    private let cache = NSCache<NSString, NSImage>()
    /// Files that have no usable small picture; asking again would only repeat the work.
    private var withoutPicture: Set<String> = []
    /// Files that couldn't be read just now (the cable moved, the phone was busy), and how often. That says nothing about
    /// the picture, so they are asked for again.
    private var unread: [String: Int] = [:]
    var pauseBeforeNextTry: Duration = .seconds(2)
    private var waiting: [(key: String, file: PhoneFile, path: String)] = []
    private var running: [String: Job] = [:]
    private var receivers: [String: (NSImage?) -> Void] = [:]
    private let folder = PrivateFolder()
    private let atOnce: Int

    init(atOnce: Int = 3) {
        self.atOnce = atOnce
        cache.totalCostLimit = 128 * 1024 * 1024
    }

    /// The same name with another size or date is another picture.
    private func key(_ file: PhoneFile, _ path: String) -> String {
        "\(file.size)|\(Int(file.modified.timeIntervalSince1970))|\(path)"
    }

    /// The picture, if it has been read already.
    func known(_ file: PhoneFile, at path: String) -> NSImage? {
        cache.object(forKey: key(file, path) as NSString)
    }

    /// Asks for the picture of a file that is on screen now. `then` is called once, later, unless
    /// `forget` comes first; nil means that there is none.
    func want(_ file: PhoneFile, at path: String, then: @escaping (NSImage?) -> Void) {
        let key = key(file, path)
        guard source != nil, PhoneThumbnail.isPossible(for: file), !withoutPicture.contains(key) else { return then(nil) }
        receivers[key] = then
        if running[key] == nil {
            waiting.removeAll { $0.key == key }
            waiting.append((key, file, path))
        }
        next()
    }

    /// The file is no longer on screen.
    func forget(_ file: PhoneFile, at path: String) {
        let key = key(file, path)
        receivers[key] = nil
        waiting.removeAll { $0.key == key }
        running[key]?.cancelIfLong()
    }

    /// Forgets everything, stops what is being read and removes the temporary files.
    func stop() {
        waiting = []
        receivers = [:]
        running.values.forEach { $0.cancel() }
        running = [:]
        withoutPicture = []
        unread = [:]
        cache.removeAllObjects()
        folder.remove()
    }

    var isIdle: Bool { waiting.isEmpty && running.isEmpty }

    private func next() {
        guard let source else { return }
        while running.count < atOnce, let (key, file, path) = waiting.popLast() {
            let job = Job(adb: source.adb, serial: source.serial, file: file, path: path, folder: folder)
            running[key] = job
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let (picture, wasRead) = job.run()
                let isFinal = !job.isCancelled
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.finished(key, job, picture, wasRead: wasRead, isFinal: isFinal) }
                }
            }
        }
    }

    private func finished(_ key: String, _ job: Job, _ picture: CGImage?, wasRead: Bool, isFinal: Bool) {
        guard running[key] === job else { return } // from before a `stop`
        running[key] = nil
        if picture != nil || wasRead { unread[key] = nil }
        if let picture {
            let image = NSImage(cgImage: picture, size: NSSize(width: picture.width, height: picture.height))
            cache.setObject(image, forKey: key as NSString, cost: picture.bytesPerRow * picture.height)
            receivers.removeValue(forKey: key)?(image)
        } else if isFinal, wasRead {
            withoutPicture.insert(key)
            receivers.removeValue(forKey: key)?(nil)
        } else if isFinal {
            tryLater(key, job)
        } else if receivers[key] != nil {
            // It scrolled away, was stopped, and is on screen again.
            waiting.append((key, job.file, job.path))
        }
        next()
    }

    /// Twice more while the file is on screen. After that there is no picture for now; scrolling back asks again.
    private func tryLater(_ key: String, _ job: Job) {
        guard receivers[key] != nil, unread[key, default: 0] < 2 else {
            unread[key] = nil
            receivers.removeValue(forKey: key)?(nil)
            return
        }
        unread[key, default: 0] += 1
        Task { [weak self, pauseBeforeNextTry] in
            try? await Task.sleep(for: pauseBeforeNextTry)
            guard let self, self.receivers[key] != nil, self.running[key] == nil, !self.waiting.contains(where: { $0.key == key }) else { return }
            self.waiting.append((key, job.file, job.path))
            self.next()
        }
    }

    /// Reads one small picture. Runs on a background thread.
    private final class Job: @unchecked Sendable {
        let adb: ADB, serial: String, file: PhoneFile, path: String, folder: PrivateFolder
        private let lock = NSLock()
        private var process: RunningProgram?
        private var cancelled = false
        private var isLong = false

        init(adb: ADB, serial: String, file: PhoneFile, path: String, folder: PrivateFolder) {
            self.adb = adb
            self.serial = serial
            self.file = file
            self.path = path
            self.folder = folder
        }

        var isCancelled: Bool {
            lock.lock(); defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let process = process
            lock.unlock()
            if let process, process.isRunning { process.terminate() }
        }

        /// The first part of a photo is here in a moment, and it will be useful when the person scrolls
        /// back. Only a complete file is worth stopping.
        func cancelIfLong() {
            lock.lock()
            let long = isLong
            lock.unlock()
            if long { cancel() }
        }

        private func track(_ process: RunningProgram) {
            lock.lock()
            self.process = process
            let stopNow = cancelled
            lock.unlock()
            if stopNow { process.terminate() }
        }

        /// The picture, and whether the file could be read: only then "no picture" is the last word.
        func run() -> (picture: CGImage?, wasRead: Bool) {
            // First only the beginning, where that can be enough.
            var wasRead = true
            if let bytes = PhoneThumbnail.bytesToTryFirst(for: file), file.size > bytes, !isCancelled {
                let start = read(firstBytes: bytes)
                if let start, let picture = PhoneThumbnail.embedded(in: start, isJPEG: file.isJPEG) { return (picture, true) }
                wasRead = start?.count == Int(bytes) // adb doesn't say when the link broke off in the middle
            }
            guard file.size <= PhoneThumbnail.largestCompleteFile, !isCancelled else { return (nil, wasRead) }
            lock.lock()
            isLong = file.size > 500_000
            lock.unlock()
            guard let whole = read(firstBytes: nil) else { return (nil, false) }
            return (PhoneThumbnail.make(from: whole), true)
        }

        private func read(firstBytes: Int64?) -> Data? {
            // The file on this Mac has a neutral name: only its contents matter here.
            guard let place = folder.place(for: "thumbnail") else { return nil }
            defer { folder.discard(place) }
            if let firstBytes {
                guard adb.readStartBlocking(of: path, bytes: firstBytes, into: place, serial: serial, onStart: track) else { return nil }
            } else {
                guard adb.pullBlocking(path, to: place, serial: serial, timeout: 45, onStart: track).succeeded else { return nil }
            }
            guard !isCancelled else { return nil }
            return try? Data(contentsOf: place)
        }
    }
}

extension PhoneFile {
    var fileExtension: String { (name as NSString).pathExtension.lowercased() }
    var isJPEG: Bool { ["jpg", "jpeg", "jpe"].contains(fileExtension) }
    var isHEIC: Bool { ["heic", "heif", "hif"].contains(fileExtension) }
    /// A picture this Mac can make a small version of.
    var isPicture: Bool {
        kind == .file && (isJPEG || isHEIC || ["png", "webp", "gif", "bmp", "avif"].contains(fileExtension))
    }
}

/// How a small picture is made from (part of) an image file. The files come from a phone and could be
/// anything, so sizes are checked before anything is decoded, and only Apple's ImageIO decodes.
enum PhoneThumbnail {
    /// Bigger than the cells need, also on a Retina screen.
    static let longestSide = 400
    /// Pictures without a small copy inside are read completely, but only up to this size.
    static let largestCompleteFile: Int64 = 12_000_000

    static func isPossible(for file: PhoneFile) -> Bool {
        guard file.isPicture, file.size > 0 else { return false }
        return file.size <= largestCompleteFile || bytesToTryFirst(for: file) != nil
    }

    /// How much of the file's start can already hold a small copy, or nil when it isn't worth trying.
    static func bytesToTryFirst(for file: PhoneFile) -> Int64? {
        // A small file is read completely right away. Screenshots carry no small copy.
        if file.size < 400_000 || file.name.lowercased().hasPrefix("screenshot") { return nil }
        if file.isJPEG { return 80 * 1024 }   // EXIF data ends within the first 64 KB and a bit
        if file.isHEIC { return 256 * 1024 }
        return nil
    }

    // MARK: From the beginning of a file

    /// The small copy inside the beginning of a photo, or nil when there is none (or not all of it).
    static func embedded(in start: Data, isJPEG: Bool) -> CGImage? {
        isJPEG ? embeddedInJPEG(start) : embeddedInHEIC(start)
    }

    /// ImageIO would make up a picture from the half file when there is no small copy inside, without saying
    /// so. That's why the file is looked through here first (`JPEGStart`).
    private static func embeddedInJPEG(_ start: Data) -> CGImage? {
        guard let found = JPEGStart(start), let small = found.thumbnail, let size = JPEGStart(small)?.pixels,
              (32...1600).contains(size.width), (32...1600).contains(size.height),
              let source = CGImageSourceCreateWithData(small as CFData, nil),
              let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return upright(picture, orientation: found.orientation, shape: found.pixels)
    }

    private static func embeddedInHEIC(_ start: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(start as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let contents = (CGImageSourceCopyProperties(source, nil) as? [CFString: Any])?[kCGImagePropertyFileContentsDictionary] as? [CFString: Any],
              let images = contents[kCGImagePropertyImages] as? [[CFString: Any]],
              let small = images.first?[kCGImagePropertyThumbnailImages] as? [[CFString: Any]],
              small.contains(where: { ($0[kCGImagePropertyWidth] as? Int ?? 0) >= 64 }) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: false,
                       kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceThumbnailMaxPixelSize: longestSide] as CFDictionary
        guard let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options), !isBlack(picture) else { return nil }
        return picture
    }

    /// When the small copy's data isn't in the part that was read, ImageIO answers with a black picture.
    static func isBlack(_ picture: CGImage) -> Bool {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return !drawn || pixels.allSatisfy { $0 < 6 }
    }

    // MARK: From a complete file

    private static let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                  kCGImageSourceCreateThumbnailWithTransform: true,
                                  kCGImageSourceShouldCacheImmediately: true,
                                  kCGImageSourceThumbnailMaxPixelSize: longestSide] as CFDictionary

    static func make(from file: Data) -> CGImage? {
        guard let source = safeSource(file) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    /// Opens an image only when its measurements are ones a camera or a screen could have made: a file of a
    /// few KB can claim to hold billions of pixels.
    static func safeSource(_ file: Data) -> CGImageSource? {
        guard let source = CGImageSourceCreateWithData(file as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 30_000, height <= 30_000 else { return nil }
        // JPEGs are decoded at a fraction of their size, so the biggest phone cameras (200 megapixels) are fine.
        let isJPEG = CGImageSourceGetType(source) as String? == UTType.jpeg.identifier
        guard width * height <= (isJPEG ? 220_000_000 : 64_000_000) else { return nil }
        return source
    }

    // MARK: Drawing

    /// Turns the small copy the way the photo is turned, and cuts off the black bars some cameras put around
    /// it (the small copy is often 4:3 when the photo isn't). `shape` is the photo's own size, if known.
    static func upright(_ picture: CGImage, orientation: Int, shape: (width: Int, height: Int)?) -> CGImage {
        var picture = picture
        if let shape, shape.width > 0, shape.height > 0 {
            let width = CGFloat(picture.width), height = CGFloat(picture.height)
            let wanted = CGFloat(shape.width) / CGFloat(shape.height)
            if abs(width / height / wanted - 1) > 0.03 {
                let cut = width / height > wanted ? CGSize(width: height * wanted, height: height)
                                                  : CGSize(width: width, height: width / wanted)
                let part = CGRect(x: (width - cut.width) / 2, y: (height - cut.height) / 2, width: cut.width, height: cut.height).integral
                if part.width >= 8, part.height >= 8 { picture = picture.cropping(to: part) ?? picture }
            }
        }
        guard (2...8).contains(orientation) else { return picture }
        let width = picture.width, height = picture.height
        let onItsSide = orientation >= 5
        let size = onItsSide ? (height, width) : (width, height)
        guard let context = CGContext(data: nil, width: size.0, height: size.1, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return picture }
        let w = CGFloat(width), h = CGFloat(height)
        // The eight ways a camera can be held, as TIFF numbers them. (y points up here.)
        switch orientation {
        case 2: context.concatenate(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0))
        case 3: context.concatenate(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h))
        case 4: context.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h))
        case 5: context.concatenate(CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w))
        case 6: context.concatenate(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w))
        case 7: context.concatenate(CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0))
        default: context.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0))
        }
        context.draw(picture, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage() ?? picture
    }
}

/// What the first part of a JPEG file says: how the photo is turned, its size, and the small copy of it, if
/// there is one and all of it is here. Written for files that can't be trusted: every position is checked.
struct JPEGStart {
    private(set) var orientation = 1
    private(set) var pixels: (width: Int, height: Int)?
    private(set) var thumbnail: Data?

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
        var at = 2
        // Blocks of information, each with its length, until the picture's own data begins.
        while at + 4 <= bytes.count, bytes[at] == 0xFF {
            let marker = bytes[at + 1]
            if marker == 0xFF { at += 1; continue }                       // filling
            if marker == 0xDA || marker == 0xD9 { break }                 // the picture itself, or the end
            if marker == 0x01 || (0xD0...0xD7).contains(marker) { at += 2; continue }
            let length = Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
            guard length >= 2 else { break }
            let start = at + 4, end = at + 2 + length
            if marker == 0xE1, thumbnail == nil, end <= bytes.count, end - start > 14,
               Array(bytes[start..<start + 6]) == [0x45, 0x78, 0x69, 0x66, 0, 0] { // "Exif"
                readEXIF(Array(bytes[(start + 6)..<end]))
            }
            if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker), start + 5 <= bytes.count {
                pixels = (Int(bytes[start + 3]) << 8 | Int(bytes[start + 4]), Int(bytes[start + 1]) << 8 | Int(bytes[start + 2]))
                break
            }
            at = end
        }
    }

    private mutating func readEXIF(_ tiff: [UInt8]) {
        let little: Bool
        switch (tiff[0], tiff[1]) {
        case (0x49, 0x49): little = true
        case (0x4D, 0x4D): little = false
        default: return
        }
        func short(_ at: Int) -> Int? {
            guard at >= 0, at + 2 <= tiff.count else { return nil }
            return little ? Int(tiff[at]) | Int(tiff[at + 1]) << 8 : Int(tiff[at]) << 8 | Int(tiff[at + 1])
        }
        func long(_ at: Int) -> Int? {
            guard at >= 0, at + 4 <= tiff.count, let first = short(at), let second = short(at + 2) else { return nil }
            return little ? first | second << 16 : first << 16 | second
        }
        /// One table of 12-byte entries: number → value. Also where the next table is.
        func table(at start: Int) -> (values: [Int: Int], next: Int?)? {
            guard let count = short(start), count > 0, count <= 512 else { return nil }
            var values: [Int: Int] = [:]
            for index in 0..<count {
                let entry = start + 2 + index * 12
                guard let tag = short(entry), let type = short(entry + 2) else { return nil }
                values[tag] = type == 3 ? short(entry + 8) : long(entry + 8)
            }
            return (values, long(start + 2 + count * 12))
        }
        guard short(2) == 42, let first = long(4), let main = table(at: first) else { return }
        if let turned = main.values[0x0112], (1...8).contains(turned) { orientation = turned }
        guard let next = main.next, next > 0, next != first, let small = table(at: next),
              let start = small.values[0x0201], let length = small.values[0x0202],
              length > 100, start > 0, start <= tiff.count, length <= tiff.count - start,
              tiff[start] == 0xFF, tiff[start + 1] == 0xD8 else { return }
        thumbnail = Data(tiff[start..<start + length])
    }
}

extension ADB {
    /// Reads only the first part of a file on the phone into a new file on the Mac. adb's file service can't
    /// stop in the middle of a file, so this is the one place where the phone's own `dd` is asked, with a
    /// fixed command. The path goes into it inside single quotes: it has passed the usual check and holds no
    /// quote itself, and between single quotes the phone's shell takes every other character as it is.
    func readStartBlocking(of path: String, bytes: Int64, into file: URL, serial: String,
                           onStart: ((RunningProgram) -> Void)? = nil) -> Bool {
        let block: Int64 = 16 * 1024
        guard Validation.isSafeSerial(serial), let quoted = Validation.quotedPhonePath(path),
              (block...4 * 1024 * 1024).contains(bytes) else { return false }
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        let result = ProcessRunner.runBlocking(executable, ["-s", serial, "exec-out", "dd if=\(quoted) bs=\(block) count=\(bytes / block) 2>/dev/null"],
                                               environment: environment, timeout: 15, standardOutput: handle, onStart: onStart)
        return result.succeeded
    }
}
