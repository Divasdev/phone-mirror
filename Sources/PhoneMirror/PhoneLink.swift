import CoreMedia
import Foundation
import VideoToolbox

/// The app's own line to the phone: its picture, touches and keys, and its clipboard.
///
/// The mirror window belongs to scrcpy, another program, so the app can't draw into it, resize it or read
/// it. For what needs that (Mini Mirror, Presentation, the clipboard) the app talks to the phone-side part
/// of scrcpy itself, the same way scrcpy does: it copies that part to the phone, starts it with `adb shell`,
/// and connects to it through `adb forward`. The phone-side part removes its own file as soon as it runs.
///
/// Call `close` when it isn't needed any more: letting go of the object isn't enough.
/// A link never replaces the mirror and never stops it. A link with a picture is one more video the phone
/// has to encode, so open one only while it is on the screen, and close it afterwards.
///
/// Threads: `open`, `close`, `send` and the clipboard functions may be called from anywhere. `onFrame` is
/// called on the link's own video thread; `onSize` and `onEnd` on the main thread. Set them before `open`.
final class PhoneLink: @unchecked Sendable {

    struct Video: Equatable {
        enum Source: Equatable {
            case screen
            case camera(front: Bool)
        }
        var source = Source.screen
        /// The longer side of the picture, in pixels.
        var maxSize = 1024
        var bitRate = 4_000_000
        var maxFPS = 60
        /// For the camera: width to height, e.g. "16:9".
        var cameraRatio: String?
        /// Turns the picture: 0, 90, 180 or 270 degrees.
        var angle = 0
    }

    struct Options: Equatable {
        var video: Video?
        /// Touches, keys and the clipboard. Not available together with the camera as the source.
        var control = false
        /// Tell this link whenever something is copied on the phone (`onClipboard`).
        var watchClipboard = false
        /// Wake a sleeping phone. Off: a link in the background must not light the screen.
        var wake = false
        /// Keeps the phone from dozing off while the link is open (as if someone touched it now and then; no
        /// setting of the phone is changed). Needs `control`.
        var keepActive = false
    }

    enum Problem: Error, Equatable {
        case refused            // a name or option that doesn't look right; nothing was started
        case noServer           // the phone-side part of scrcpy is missing on this Mac
        case couldNotCopy(String)
        case couldNotStart(String)
        case noPicture(String)
        case lost(String)       // it worked, and then the connection ended

        var details: String {
            switch self {
            case .refused:  return "Refused: a phone name or option that doesn’t look right."
            case .noServer: return "The phone-side part of scrcpy is missing."
            case .couldNotCopy(let text), .couldNotStart(let text), .noPicture(let text), .lost(let text): return text
            }
        }
    }

    /// One picture, still compressed (H.264). It can go straight into an AVSampleBufferDisplayLayer, which
    /// decodes it on the graphics chip; use `PhonePictures` when the pixels themselves are needed.
    struct Frame: @unchecked Sendable {
        let sample: CMSampleBuffer
        let size: CGSize
        /// A complete picture that needs no earlier one.
        let isKey: Bool
    }

    let serial: String
    let options: Options

    /// Every picture, in order, on the link's video thread.
    var onFrame: ((Frame) -> Void)?
    /// The picture's size, at the start and after every turn of the phone.
    var onSize: ((CGSize) -> Void)?
    /// Something was copied on the phone (only with `watchClipboard`), on the main thread.
    var onClipboard: ((String) -> Void)?
    /// The person types something that goes in through the phone's clipboard. Called just before, on the main thread.
    var onTypedPaste: ((String) -> Void)?
    /// The link has ended by itself: cable out, Wi-Fi gone, phone restarted. Not called after `close`.
    var onEnd: ((Problem) -> Void)?

    private let adb: ADB
    private let server: Server?
    private let scid = String(format: "%08x", UInt32.random(in: 0..<0x8000_0000))
    private let lock = NSLock()
    private let sending = DispatchQueue(label: "phonemirror.link-send", qos: .userInitiated)
    private var process: Process?
    private var log = OutputBuffer(limit: 16 * 1024)
    private var video: Int32 = -1, control: Int32 = -1
    private var closed = false, ended = false
    private var currentSize = CGSize.zero
    private var sequence: UInt64 = 0
    private var waitingForAck: [UInt64: CheckedContinuation<Bool, Never>] = [:]
    private var waitingForText: [UInt64: CheckedContinuation<String?, Never>] = [:]
    private var readersStarted = false

    /// The phone-side part of scrcpy, and the version it insists on hearing.
    struct Server: Equatable {
        let file: URL
        let version: String
    }

    init(adb: ADB, serial: String, options: Options, server: Server? = Server.found) {
        self.adb = adb
        self.serial = serial
        self.options = options
        self.server = server
    }

    deinit { close() }

    /// The size of the picture that is arriving now (zero before the first one).
    var size: CGSize { lock.withLock { currentSize } }
    var isOpen: Bool { lock.withLock { !closed && !ended && process != nil } }

    // MARK: Opening

    /// Connects. Returns when the phone has answered; pictures start arriving right after.
    func open(timeout: TimeInterval = 12) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try self.openNow(timeout: timeout)
                    continuation.resume()
                } catch {
                    self.close()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func openNow(timeout: TimeInterval) throws {
        guard Validation.isSafeSerial(serial), options.video != nil || options.control,
              let arguments = Self.serverOptions(options, scid: scid) else { throw Problem.refused }
        guard let server else { throw Problem.noServer }
        let deadline = Date().addingTimeInterval(timeout)
        let remote = "/data/local/tmp/phone-mirror-\(scid).jar"

        let push = adb.runBlocking(["-s", serial, "push", server.file.path, remote], timeout: timeout)
        guard push.succeeded else { throw Problem.couldNotCopy(push.combinedOutput) }

        let forward = adb.runBlocking(["-s", serial, "forward", "tcp:0", "localabstract:scrcpy_\(scid)"], timeout: 5)
        guard forward.succeeded, let port = UInt16(forward.stdout.trimmingCharacters(in: .whitespacesAndNewlines)), port > 0 else {
            throw Problem.couldNotStart(forward.combinedOutput)
        }
        // The door is only open while connecting: scrcpy's phone side takes our connections and no others.
        defer { _ = adb.runBlocking(["-s", serial, "forward", "--remove", "tcp:\(port)"], timeout: 5) }

        try start(["-s", serial, "shell", "CLASSPATH=\(remote)", "app_process", "/", "com.genymobile.scrcpy.Server",
                   server.version] + arguments)
        // The first connection gets one byte as soon as the phone side is there; adb closes it before that.
        let first = try connect(port: port, until: deadline, expectingByte: true)
        if options.video != nil {
            adopt(video: first)
            if options.control { adopt(control: try connect(port: port, until: deadline, expectingByte: false)) }
        } else {
            adopt(control: first)
        }
        let mayRead = lock.withLock { () -> Bool in
            if !closed { readersStarted = true }
            return !closed
        }
        guard mayRead else { throw Problem.lost("Closed while connecting.") }
        if options.video != nil { startReading(name: "video") { try self.readVideo() } }
        if options.control { startReading(name: "control") { try self.readControl() } }
        LinkRegistry.shared.add(self)
    }

    /// The options for the phone-side part, or nil when one of them isn't acceptable. The phone's shell
    /// reads this line, so every value is a number, a fixed word, or checked here.
    static func serverOptions(_ options: Options, scid: String) -> [String]? {
        guard scid.count == 8, scid.allSatisfy(\.isHexDigit) else { return nil }
        var result = ["scid=\(scid)", "log_level=info", "tunnel_forward=true", "audio=false", "send_device_meta=false"]
        if let video = options.video {
            guard (128...4096).contains(video.maxSize), (100_000...50_000_000).contains(video.bitRate),
                  (1...120).contains(video.maxFPS), [0, 90, 180, 270].contains(video.angle) else { return nil }
            result += ["max_size=\(video.maxSize)", "video_bit_rate=\(video.bitRate)"]
            if video.angle != 0 { result.append("angle=\(video.angle)") }
            switch video.source {
            case .screen:
                result.append("max_fps=\(video.maxFPS)")
            case .camera(let front):
                guard !options.control else { return nil }
                result += ["video_source=camera", "camera_facing=\(front ? "front" : "back")", "camera_fps=\(video.maxFPS)"]
                if let ratio = video.cameraRatio {
                    let parts = ratio.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
                    guard parts.count == 2, let w = parts[0], let h = parts[1], (1...100).contains(w), (1...100).contains(h) else { return nil }
                    result.append("camera_ar=\(w):\(h)")
                }
            }
        } else {
            result.append("video=false")
        }
        if !options.control { result.append("control=false") }
        if !options.watchClipboard { result.append("clipboard_autosync=false") }
        if !options.wake { result.append("power_on=false") }
        if options.keepActive, options.control { result.append("keep_active=true") }
        return result
    }

    private func start(_ arguments: [String]) throws {
        let process = Process(), pipe = Pipe()
        process.executableURL = adb.executable
        process.arguments = arguments
        process.environment = adb.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        let log = self.log
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { log.append(chunk) }
        }
        do { try process.run() } catch { throw Problem.couldNotStart(error.localizedDescription) }
        let mayRun = lock.withLock { () -> Bool in
            if !closed { self.process = process }
            return !closed
        }
        if !mayRun { process.terminate() }
    }

    private func connect(port: UInt16, until deadline: Date, expectingByte: Bool) throws -> Int32 {
        while Date() < deadline {
            guard lock.withLock({ !closed && process?.isRunning == true }) else { break }
            if let fd = Self.localSocket(port: port) {
                guard expectingByte else { return fd }
                var byte: UInt8 = 0
                Self.setTimeout(fd, seconds: 2)
                if read(fd, &byte, 1) == 1 {
                    Self.setTimeout(fd, seconds: 0)
                    return fd
                }
                Darwin.close(fd)
            }
            usleep(60_000)
        }
        throw Problem.couldNotStart(log.text.isEmpty ? "The phone didn’t answer." : log.text)
    }

    private static func localSocket(port: UInt16) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian // 127.0.0.1: this Mac only
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
        guard connected else {
            Darwin.close(fd)
            return nil
        }
        var on: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size)) // touches go out at once
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    private static func setTimeout(_ fd: Int32, seconds: Int) {
        var time = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
    }

    private func adopt(video fd: Int32) { lock.withLock { if closed { Darwin.close(fd) } else { video = fd } } }
    private func adopt(control fd: Int32) { lock.withLock { if closed { Darwin.close(fd) } else { control = fd } } }

    // MARK: Closing

    /// Ends the link. The phone-side part stops by itself when its connections close.
    func close() {
        guard let process = shutDown() else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { if process.isRunning { process.terminate() } }
    }

    /// The same when the app quits: waits (briefly) until it is really gone.
    func closeAndWait() {
        guard let process = shutDown() else { return }
        let deadline = Date().addingTimeInterval(1)
        while process.isRunning, Date() < deadline { usleep(30_000) }
        if process.isRunning { process.terminate() }
    }

    private func shutDown() -> Process? {
        let (process, acks, texts) = lock.withLock { () -> (Process?, [CheckedContinuation<Bool, Never>], [CheckedContinuation<String?, Never>]) in
            closed = true
            for fd in [video, control] where fd >= 0 {
                // Wakes the readers, which then close the sockets themselves. Without readers it is done here.
                if readersStarted { shutdown(fd, SHUT_RDWR) } else { Darwin.close(fd) }
            }
            if !readersStarted { (video, control) = (-1, -1) }
            let result = (self.process, Array(waitingForAck.values), Array(waitingForText.values))
            self.process = nil
            waitingForAck = [:]
            waitingForText = [:]
            return result
        }
        acks.forEach { $0.resume(returning: false) }
        texts.forEach { $0.resume(returning: nil) }
        LinkRegistry.shared.remove(self)
        return process
    }

    // MARK: Reading

    private func startReading(name: String, _ body: @escaping () throws -> Void) {
        let thread = Thread { [weak self] in
            var problem = Problem.lost("The connection ended.")
            do { try body() } catch let error as Problem { problem = error } catch {}
            self?.finished(problem)
        }
        thread.name = "phonemirror.link-\(name)"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// One of the readers has stopped: so has the link.
    private func finished(_ problem: Problem) {
        let byItself = lock.withLock { () -> Bool in
            let first = !closed && !ended
            ended = true
            return first
        }
        guard byItself else { return }
        var problem = problem
        if case .lost(let text) = problem, !log.text.isEmpty { problem = .lost(text + "\n" + log.text) }
        close()
        DispatchQueue.main.async { self.onEnd?(problem) }
    }

    private static func readFully(_ fd: Int32, _ count: Int) throws -> Data {
        var data = Data(count: count)
        var got = 0
        while got < count {
            let n = data.withUnsafeMutableBytes { read(fd, $0.baseAddress! + got, count - got) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw Problem.lost("The connection ended.") }
            got += n
        }
        return data
    }

    private func readVideo() throws {
        let fd = lock.withLock { video }
        defer {
            lock.withLock { video = -1 }
            Darwin.close(fd)
        }
        var reader = PhoneVideoReader()
        let codec = try Self.readFully(fd, 4).bigEndianNumber(at: 0, bytes: 4)
        guard codec == PhoneVideoReader.h264 else {
            throw Problem.noPicture(log.text.isEmpty ? "The phone didn’t send a picture." : log.text)
        }
        while true {
            switch try PhoneVideoReader.header(Self.readFully(fd, 12)) {
            case .size(let size):
                lock.withLock { currentSize = size }
                DispatchQueue.main.async { [weak self] in self?.onSize?(size) }
            case .packet(let length, let time, let isConfig, let isKey):
                let packet = try Self.readFully(fd, length)
                if isConfig { try reader.configure(packet) }
                else if let sample = reader.sample(packet, microseconds: time, isKey: isKey) {
                    onFrame?(Frame(sample: sample, size: size, isKey: isKey))
                }
            }
        }
    }

    /// The phone's own limit: 256 KB for the whole message, which is shorter around the text than the Mac's.
    private static let longestFromPhone = (1 << 18) - 5

    private func readControl() throws {
        let fd = lock.withLock { control }
        // Closed on the sending queue, so that no message is ever written to a socket that isn't ours any more.
        defer {
            lock.withLock { control = -1 }
            sending.async { Darwin.close(fd) }
        }
        while true {
            switch try Self.readFully(fd, 1)[0] {
            case 0: // the phone's clipboard
                let length = Int(try Self.readFully(fd, 4).bigEndianNumber(at: 0, bytes: 4))
                guard length <= Self.longestFromPhone else { throw Problem.lost("The phone sent something unexpected.") }
                clipboardArrived(String(decoding: try Self.readFully(fd, length), as: UTF8.self))
            case 1: // "the clipboard is set"
                let number = try Self.readFully(fd, 8).bigEndianNumber(at: 0, bytes: 8)
                lock.withLock { waitingForAck.removeValue(forKey: number) }?.resume(returning: true)
            case 2: // for keyboards and controllers this app doesn't make
                _ = try Self.readFully(fd, 2)
                _ = try Self.readFully(fd, Int(try Self.readFully(fd, 2).bigEndianNumber(at: 0, bytes: 2)))
            default:
                throw Problem.lost("The phone sent something unexpected.")
            }
        }
    }

    private func clipboardArrived(_ text: String) {
        let waiting = lock.withLock { () -> [CheckedContinuation<String?, Never>] in
            defer { waitingForText = [:] }
            return Array(waitingForText.values)
        }
        if waiting.isEmpty { DispatchQueue.main.async { [weak self] in self?.onClipboard?(text) } }
        waiting.forEach { $0.resume(returning: text) }
    }

    // MARK: Sending

    /// Sends one touch, key or other command. Does nothing when the link isn't open.
    func send(_ command: PhoneCommand) {
        let data = command.data
        sending.async { [weak self] in
            guard let self else { return }
            let fd = self.lock.withLock { self.control }
            guard fd >= 0 else { return }
            data.withUnsafeBytes { bytes in
                var sent = 0
                while sent < bytes.count {
                    let n = write(fd, bytes.baseAddress! + sent, bytes.count - sent)
                    if n < 0, errno == EINTR { continue }
                    guard n > 0 else { return } // the reader notices that the connection is gone
                    sent += n
                }
            }
        }
    }

    /// What is on the phone's clipboard. With `copying`, the phone's app is told to copy its selection first.
    /// nil when the phone didn't answer in time: an empty clipboard, or something that isn't text.
    /// Not together with `watchClipboard`: then every change arrives in `onClipboard` anyway.
    func phoneClipboard(copying: Bool = false, timeout: TimeInterval = 3) async -> String? {
        guard isOpen, options.control, !options.watchClipboard else { return nil }
        let number = nextNumber()
        return await withCheckedContinuation { continuation in
            lock.withLock { waitingForText[number] = continuation }
            send(.getClipboard(copying ? .copy : .none))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.lock.withLock { self?.waitingForText.removeValue(forKey: number) }?.resume(returning: nil)
            }
        }
    }

    /// Lights or darkens the phone's own screen. True when the phone says that it did.
    func setScreenPower(_ on: Bool, timeout: TimeInterval = 4) async -> Bool {
        let words = "display turned \(on ? "on" : "off")"
        func said() -> Int { log.text.components(separatedBy: words).count }
        let before = said()
        send(.screenPower(on))
        let deadline = Date().addingTimeInterval(timeout)
        while isOpen, Date() < deadline {
            if said() > before { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func nextNumber() -> UInt64 {
        lock.withLock {
            sequence += 1
            return sequence
        }
    }

    /// Puts a text on the phone's clipboard, and with `pasting` also pastes it where the phone's cursor is.
    /// True when the phone confirmed it.
    func setPhoneClipboard(_ text: String, pasting: Bool = false, timeout: TimeInterval = 4) async -> Bool {
        guard isOpen, options.control, text.utf8.count <= PhoneCommand.longestText else { return false }
        let number = nextNumber()
        return await withCheckedContinuation { continuation in
            lock.withLock { waitingForAck[number] = continuation }
            send(.setClipboard(text, sequence: number, paste: pasting))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.lock.withLock { self?.waitingForAck.removeValue(forKey: number) }?.resume(returning: false)
            }
        }
    }
}

extension PhoneLink.Server {
    /// The one that belongs to the scrcpy this app uses: inside the app, or Homebrew's.
    static let found: PhoneLink.Server? = {
        guard let scrcpy = ToolLocator.findScrcpy() else { return nil }
        let builtIn = ToolLocator.builtInEnvironment["SCRCPY_SERVER_PATH"]
        let file = URL(fileURLWithPath: builtIn ?? "/opt/homebrew/share/scrcpy/scrcpy-server").resolvingSymlinksInPath()
        guard builtIn != nil || file.path.hasPrefix("/opt/homebrew/"), FileManager.default.fileExists(atPath: file.path) else { return nil }
        let answer = ProcessRunner.runBlocking(scrcpy, ["--version"], environment: ProcessRunner.safeEnvironment(adbPath: nil), timeout: 5)
        return version(answer.stdout).map { PhoneLink.Server(file: file, version: $0) }
    }()

    /// "scrcpy 5.0.1 <https://…>" → "5.0.1"
    static func version(_ output: String) -> String? {
        let words = output.split(whereSeparator: \.isWhitespace)
        guard words.count > 1, words[0] == "scrcpy" else { return nil }
        let version = String(words[1])
        return version.count <= 20 && version.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") } ? version : nil
    }
}

/// The links that are open, so that none is left behind when the app quits.
final class LinkRegistry: @unchecked Sendable {
    static let shared = LinkRegistry()
    private let lock = NSLock()
    private var links: [ObjectIdentifier: () -> PhoneLink?] = [:]

    fileprivate func add(_ link: PhoneLink) { lock.withLock { links[ObjectIdentifier(link)] = { [weak link] in link } } }
    fileprivate func remove(_ link: PhoneLink) { lock.withLock { links[ObjectIdentifier(link)] = nil } }

    func closeAllAndWait() {
        lock.withLock { links.values.compactMap { $0() } }.forEach { $0.closeAndWait() }
    }
}

// MARK: - What is sent to the phone

/// One message to the phone-side part of scrcpy (its ControlMessageReader reads exactly this).
enum PhoneCommand: Equatable {
    enum Touch: UInt8 { case down = 0, up = 1, move = 2 }
    enum Copy: UInt8 { case none = 0, copy = 1, cut = 2 }

    /// An Android key (android.view.KeyEvent), pressed or let go.
    case key(Int, down: Bool, repeats: Int = 0, meta: Int = 0)
    /// Typed text. Only what the phone's key map can type; use the clipboard for everything else.
    case type(String)
    /// A finger, at a place in the picture as it arrives (its size has to come along: the phone may have turned).
    case touch(Touch, at: CGPoint, in: CGSize, finger: UInt64 = 0)
    case scroll(CGVector, at: CGPoint, in: CGSize)
    /// Back; on a dark screen it lights the screen instead.
    case back(down: Bool)
    case openNotifications, openQuickSettings, closePanels, rotate
    /// Asks for a complete new picture.
    case resetVideo
    case getClipboard(Copy)
    case setClipboard(String, sequence: UInt64, paste: Bool)
    case torch(Bool)
    /// Lights or darkens the phone's own screen. The picture goes on either way.
    case screenPower(Bool)

    /// scrcpy's limit is 256 KB for the whole message.
    static let longestText = (1 << 18) - 14
    /// How much the phone types at once.
    static let longestTyping = 300

    var data: Data {
        var out = Data()
        switch self {
        case .key(let code, let down, let repeats, let meta):
            out.append(0)
            out.append(down ? 0 : 1)
            out.append(number: UInt32(truncatingIfNeeded: code))
            out.append(number: UInt32(truncatingIfNeeded: repeats))
            out.append(number: UInt32(truncatingIfNeeded: meta))
        case .type(let text):
            out.append(1)
            out.append(text: text, limit: Self.longestTyping)
        case .touch(let action, let point, let size, let finger):
            out.append(2)
            out.append(action.rawValue)
            out.append(number: finger)
            out.append(point: point, in: size)
            out.append(number: UInt16(action == .up ? 0 : 0xFFFF)) // pressure
            out.append(number: UInt32(0)) // no mouse buttons: this is a finger
            out.append(number: UInt32(0))
        case .scroll(let amount, let point, let size):
            out.append(3)
            out.append(point: point, in: size)
            for value in [amount.dx, amount.dy] {
                let part = max(-1, min(1, value / 16))
                out.append(number: UInt16(bitPattern: Int16(max(-32768, min(32767, (part * 32768).rounded())))))
            }
            out.append(number: UInt32(0))
        case .back(let down):
            out.append(contentsOf: [4, down ? 0 : 1])
        case .openNotifications: out.append(5)
        case .openQuickSettings: out.append(6)
        case .closePanels:       out.append(7)
        case .getClipboard(let copy):
            out.append(contentsOf: [8, copy.rawValue])
        case .setClipboard(let text, let sequence, let paste):
            out.append(9)
            out.append(number: sequence)
            out.append(paste ? 1 : 0)
            out.append(text: text, limit: Self.longestText)
        case .screenPower(let on): out.append(contentsOf: [10, on ? 1 : 0])
        case .rotate:     out.append(11)
        case .resetVideo: out.append(17)
        case .torch(let on): out.append(contentsOf: [18, on ? 1 : 0])
        }
        return out
    }
}

extension Data {
    fileprivate mutating func append<Number: FixedWidthInteger>(number: Number) {
        Swift.withUnsafeBytes(of: number.bigEndian) { append(contentsOf: $0) }
    }

    fileprivate mutating func append(point: CGPoint, in size: CGSize) {
        func whole(_ value: CGFloat, _ most: CGFloat) -> CGFloat { value.isFinite ? Swift.max(0, Swift.min(most, value.rounded())) : 0 }
        let width = whole(size.width, 65535), height = whole(size.height, 65535)
        append(number: UInt32(whole(point.x, Swift.max(0, width - 1))))
        append(number: UInt32(whole(point.y, Swift.max(0, height - 1))))
        append(number: UInt16(width))
        append(number: UInt16(height))
    }

    /// The length, then the text, cut between two characters when it is too long.
    fileprivate mutating func append(text: String, limit: Int) {
        var bytes = Data(text.utf8)
        if bytes.count > limit {
            var end = limit
            while end > 0, bytes[bytes.startIndex + end] & 0xC0 == 0x80 { end -= 1 }
            bytes = bytes.prefix(end)
        }
        append(number: UInt32(bytes.count))
        append(bytes)
    }

    func bigEndianNumber(at offset: Int, bytes: Int) -> UInt64 {
        self[(startIndex + offset)..<(startIndex + offset + bytes)].reduce(0) { $0 << 8 | UInt64($1) }
    }
}

// MARK: - The picture

/// Takes the video apart: scrcpy's 12-byte headers, and H.264 as Android writes it ("Annex B": pieces that
/// start with 0 0 1) turned into what macOS wants (every piece starts with its length).
struct PhoneVideoReader {
    static let h264: UInt64 = 0x6832_3634 // "h264"
    static let biggestPacket = 16 * 1024 * 1024

    enum Header: Equatable {
        case size(CGSize)
        case packet(length: Int, microseconds: Int64, isConfig: Bool, isKey: Bool)
    }

    static func header(_ data: Data) throws -> Header {
        guard data.count == 12 else { throw PhoneLink.Problem.lost("The phone sent something unexpected.") }
        let start = data.bigEndianNumber(at: 0, bytes: 8)
        let last = data.bigEndianNumber(at: 8, bytes: 4)
        if start >> 63 & 1 == 1 {
            let width = start & 0xFFFF_FFFF
            guard (1...16384).contains(width), (1...16384).contains(last) else { throw PhoneLink.Problem.lost("The phone sent an impossible picture size.") }
            return .size(CGSize(width: Double(width), height: Double(last)))
        }
        guard last > 0, last <= UInt64(biggestPacket) else { throw PhoneLink.Problem.lost("The phone sent something unexpected.") }
        return .packet(length: Int(last), microseconds: Int64(start & (1 << 61 - 1)),
                       isConfig: start >> 62 & 1 == 1, isKey: start >> 61 & 1 == 1)
    }

    private(set) var format: CMVideoFormatDescription?

    /// The pieces between the start marks (0 0 1 or 0 0 0 1).
    static func pieces(_ data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var starts: [(mark: Int, content: Int)] = []
        var i = 0
        while i + 2 < bytes.count {
            if bytes[i + 2] > 1 { i += 3 }
            else if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                starts.append((i > 0 && bytes[i - 1] == 0 ? i - 1 : i, i + 3))
                i += 3
            } else { i += 1 }
        }
        return starts.indices.compactMap { index in
            let end = index + 1 < starts.count ? starts[index + 1].mark : bytes.count
            return starts[index].content < end ? Data(bytes[starts[index].content..<end]) : nil
        }
    }

    /// The first packet, and again after the phone has turned: how the pictures are encoded.
    mutating func configure(_ packet: Data) throws {
        let pieces = Self.pieces(packet)
        guard let sps = pieces.first(where: { $0[$0.startIndex] & 0x1F == 7 }),
              let pps = pieces.first(where: { $0[$0.startIndex] & 0x1F == 8 }) else {
            throw PhoneLink.Problem.noPicture("The phone’s video isn’t what was asked for.")
        }
        var made: CMVideoFormatDescription?
        let status = sps.withUnsafeBytes { s in
            pps.withUnsafeBytes { p in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: 2,
                    parameterSetPointers: [s.bindMemory(to: UInt8.self).baseAddress!, p.bindMemory(to: UInt8.self).baseAddress!],
                    parameterSetSizes: [s.count, p.count], nalUnitHeaderLength: 4, formatDescriptionOut: &made)
            }
        }
        guard status == noErr, let made else { throw PhoneLink.Problem.noPicture("This Mac can’t read the phone’s video (\(status)).") }
        format = made
    }

    /// One picture, ready for macOS. nil when it can't be used (nothing in it, or no format yet).
    func sample(_ packet: Data, microseconds: Int64, isKey: Bool) -> CMSampleBuffer? {
        guard let format else { return nil }
        var content = Data(capacity: packet.count + 16)
        for piece in Self.pieces(packet) where ![7, 8].contains(piece[piece.startIndex] & 0x1F) {
            content.append(number: UInt32(piece.count))
            content.append(piece)
        }
        guard !content.isEmpty else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: content.count, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: content.count,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              content.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                                                      dataLength: content.count) }) == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: microseconds, timescale: 1_000_000),
                                        decodeTimeStamp: .invalid)
        var length = content.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
                                        sampleSizeArray: &length, sampleBufferOut: &sample) == noErr, let sample else { return nil }
        if let notes = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary], let note = notes.first {
            note[kCMSampleAttachmentKey_DisplayImmediately] = true // no waiting for a clock: newest first
            note[kCMSampleAttachmentKey_NotSync] = !isKey
        }
        return sample
    }
}

/// Turns the phone's compressed pictures into pixels, on the graphics chip. For features that need the
/// picture itself (reading text, a camera for other apps, a still image); showing it doesn't need this.
final class PhonePictures: @unchecked Sendable {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private let onPicture: (CVPixelBuffer, CMTime) -> Void

    /// - onPicture: called for every picture, in order, on a thread of VideoToolbox's.
    init(onPicture: @escaping (CVPixelBuffer, CMTime) -> Void) { self.onPicture = onPicture }

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    /// Call it with every frame of a link, always from the same thread (`onFrame` is fine).
    func decode(_ frame: PhoneLink.Frame) {
        guard let new = CMSampleBufferGetFormatDescription(frame.sample) else { return }
        if session == nil || format.map({ !CMFormatDescriptionEqual($0, otherFormatDescription: new) }) ?? true {
            guard frame.isKey else { return } // can't start in the middle
            if let session { VTDecompressionSessionInvalidate(session) }
            session = nil
            let pixels = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                          kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
            guard VTDecompressionSessionCreate(allocator: nil, formatDescription: new, decoderSpecification: nil,
                                               imageBufferAttributes: pixels, outputCallback: nil,
                                               decompressionSessionOut: &session) == noErr else { return }
            format = new
        }
        guard let session else { return }
        let onPicture = self.onPicture
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: frame.sample, flags: [._1xRealTimePlayback], infoFlagsOut: nil) { status, _, image, time, _ in
            if status == noErr, let image { onPicture(image, time) }
        }
    }
}
