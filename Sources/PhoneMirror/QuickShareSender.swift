import CryptoKit
import Foundation
import Network
import UniformTypeIdentifiers

/// What this Mac sends with Quick Share.
enum OutgoingShare: Equatable {
    case files([URL])
    case text(String)

    /// A text that is nothing but a web address is sent as a link, so the phone offers to open it.
    static func isLink(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "https" || scheme == "http") && url.host?.isEmpty == false
    }
}

/// How sending ended.
enum SendResult: Equatable {
    case sent
    case opened             // a link, on the phone that is connected to the app
    case onClipboard        // a text, on that phone's clipboard
    case declined
    case noSpace
    case notSupported       // the phone doesn't take this kind of thing
    case unanswered         // nobody tapped Accept in time
    case cancelledByPhone
    case stopped            // stopped on this Mac
    case failed(String)
}

/// The QR code of "Send to Phone". Android's own Quick Share reads it: the phone makes itself
/// visible for this one Mac, and the signature made with this key proves to the phone that the Mac
/// talking to it is the one whose screen it scanned. A new key is made each time the window opens.
struct ShareQRCode {
    private let key: P256.Signing.PrivateKey
    private let keyBytes: Data
    /// What a phone that scanned this code adds to its announcement.
    let token: Data
    private let nameKey: SymmetricKey

    init() {
        // The code holds the public key in its short form. Its first byte says which of two possible
        // points is meant; phones are used to seeing 2 there, so keys are made until it is.
        var key = P256.Signing.PrivateKey()
        while key.publicKey.compressedRepresentation.first != 2 { key = P256.Signing.PrivateKey() }
        self.key = key
        keyBytes = Data([0, 0]) + key.publicKey.compressedRepresentation
        let secret = SymmetricKey(data: keyBytes)
        func derive(_ purpose: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, salt: Data(), info: Data(purpose.utf8), outputByteCount: 16)
        }
        token = derive("advertisingContext").withUnsafeBytes { Data($0) }
        nameKey = derive("encryptionKey")
    }

    /// The address in the QR code. The part after "#" never leaves the phone.
    var text: String { "https://quickshare.google/qrcode#key=" + keyBytes.urlSafeBase64 }

    /// The name of the device that scanned this code, or nil if this announcement isn't from one.
    /// A phone that is visible to everyone adds the token; a hidden one adds its name, encrypted.
    func recognises(_ info: EndpointInfo) -> String? {
        guard let data = info.qrData else { return nil }
        if data == token { return info.name }
        guard data.count > 28, let box = try? AES.GCM.SealedBox(combined: data),
              let name = try? AES.GCM.open(box, using: nameKey, authenticating: token) else { return nil }
        return String(data: name, encoding: .utf8)
    }

    /// The proof for the phone: a signature over bytes only the two ends of this connection know.
    func signature(for auth: Data) -> Data? {
        try? key.signature(for: auth).rawRepresentation
    }

    /// The phone's half, used by the tests' pretend phone.
    func isValid(_ signature: Data, for auth: Data) -> Bool {
        guard let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
        return key.publicKey.isValidSignature(signature, for: auth)
    }

    func hiddenName(_ name: String) throws -> Data? {
        try AES.GCM.seal(Data(name.utf8), using: nameKey, authenticating: token).combined
    }
}

/// Sends one share to one device: the Quick Share conversation from the sending side. Like the
/// receiving side, it treats everything the other device says as untrusted, and it only talks to
/// addresses on the local network. Everything runs on `queue`; the events are called there too.
final class QuickShareOutbound: @unchecked Sendable {

    struct Events {
        /// The secure connection stands; the phone is asking its owner. The code is on both screens.
        var waiting: (String) -> Void
        var progress: (Int64, Int64) -> Void
        var finished: (SendResult) -> Void
    }

    enum Limits {
        static let piece = 512 * 1024
        static let setupSeconds = 30.0
        static let answerSeconds = 130.0
        static let quietSeconds = 45.0
        static let goodbyeSeconds = 15.0
    }

    /// One file, with the size it had when it was offered. It is opened when its turn comes: a program may only
    /// have 256 files open at once. By then it has to be the same file still, not another one with its name.
    struct Item {
        let offer: SharingFrame.FileOffer
        let url: URL
        let device: dev_t, number: ino_t
    }

    struct Unreadable: Error { let name: String }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let macName: String
    private let qr: ShareQRCode?
    private let isAllowedPeer: (NWEndpoint) -> Bool
    private let events: Events

    private enum Stage { case connecting, serverInit, connectionResponse, pairing, waiting, sending, goodbye, closed }
    private var stage = Stage.connecting
    private var stageStarted = Date()

    private var handshake: QuickShareHandshake?
    private var clientInit = Data()
    private var clientFinish = Data()
    private var channel: SecureChannel?

    private var items: [Item]
    private var reading: FileHandle?
    private let text: (offer: SharingFrame.TextOffer, data: Data)?
    private let totalBytes: Int64
    private var current = 0
    private var offset: Int64 = 0
    private var sentBytes: Int64 = 0

    private var messages: [Int64: Data] = [:]
    private var sentPairedResult = false
    private var keepAlivesSent = 0
    private var keepAlivesAnswered = 0
    private var askedAtEnd = false
    private var watchdog: DispatchSourceTimer?
    private var lastMoved = Date()
    private var lastKeepAlive = Date()

    /// Tries every file first, so that one that can't be read is reported before anything is sent.
    init(_ share: OutgoingShare, to endpoint: NWEndpoint, queue: DispatchQueue, macName: String,
         qr: ShareQRCode? = nil, isAllowedPeer: @escaping (NWEndpoint) -> Bool, events: Events) throws {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        connection = NWConnection(to: endpoint, using: parameters)
        self.queue = queue
        self.macName = macName
        self.qr = qr
        self.isAllowedPeer = isAllowedPeer
        self.events = events
        switch share {
        case .files(let urls):
            items = try urls.map(Self.check)
            text = nil
            totalBytes = items.reduce(0) { $0 + $1.offer.size }
        case .text(let string):
            items = []
            let isLink = OutgoingShare.isLink(string)
            let data = Data((isLink ? string.trimmingCharacters(in: .whitespacesAndNewlines) : string).utf8)
            let title = QuickShareInbound.cleanLabel(isLink ? URL(string: string)?.host ?? "Link" : string, fallback: "Text")
            text = (.init(title: String(title.prefix(40)), kind: isLink ? .link : .text,
                          payloadID: .random(in: .min ... .max), size: Int64(data.count)), data)
            totalBytes = Int64(data.count)
        }
    }

    private static func check(_ url: URL) throws -> Item {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw Unreadable(name: url.lastPathComponent) }
        defer { try? handle.close() }
        var facts = stat()
        guard fstat(handle.fileDescriptor, &facts) == 0, facts.st_mode & S_IFMT == S_IFREG else {
            throw Unreadable(name: url.lastPathComponent)
        }
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
            ?? (url.pathExtension.lowercased() == "apk" ? "application/vnd.android.package-archive" : "application/octet-stream")
        return Item(offer: .init(name: QuickShareInbound.cleanFileName(url.lastPathComponent),
                                 payloadID: .random(in: .min ... .max), size: Int64(facts.st_size), mimeType: mime),
                    url: url, device: facts.st_dev, number: facts.st_ino)
    }

    private static func open(_ item: Item) -> FileHandle? {
        guard let handle = try? FileHandle(forReadingFrom: item.url) else { return nil }
        var facts = stat()
        guard fstat(handle.fileDescriptor, &facts) == 0, facts.st_dev == item.device, facts.st_ino == item.number else {
            try? handle.close()
            return nil
        }
        return handle
    }

    // MARK: Start and stop (call these on `queue`)

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, self.stage != .closed else { return }
            switch state {
            case .ready:
                guard self.isAllowedPeer(self.connection.currentPath?.remoteEndpoint ?? self.connection.endpoint) else {
                    return self.end(.failed("that device isn’t on this Mac’s local network"))
                }
                self.sayHello()
            case .failed, .cancelled:
                self.connectionLost(cleanly: false)
            case .waiting(let error):
                // "Waiting" also means "macOS doesn't let this app onto the local network".
                if case .posix(let code) = error, code == .EPERM || code == .EHOSTUNREACH {
                    self.end(.failed("the phone couldn’t be reached. If this keeps happening, check that Phone Mirror is allowed in System Settings → Privacy & Security → Local Network"))
                }
            default:
                break
            }
        }
        startWatchdog()
        connection.start(queue: queue)
    }

    func stop() { end(.stopped) }

    // MARK: The conversation

    private func sayHello() {
        let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        let id = String((0..<4).map { _ in alphabet.randomElement()! })
        sendRaw(OfflineFrame.connectionRequest(endpointID: id, info: EndpointInfo(name: macName, kind: .computer).encoded).encoded)

        let handshake = QuickShareHandshake()
        self.handshake = handshake
        clientFinish = Ukey2.clientFinish(publicKey: handshake.publicKeyMessage)
        clientInit = Ukey2.clientInit(random: .random(32), commitment: Data(SHA512.hash(data: clientFinish)))
        sendRaw(clientInit)
        move(to: .serverInit)
        receiveFrame()
    }

    private func receiveFrame() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, isComplete, error in
            guard let self, self.stage != .closed else { return }
            guard let data, data.count == 4, error == nil else {
                return self.connectionLost(cleanly: isComplete && error == nil)
            }
            let length = data.reduce(0) { $0 << 8 | Int($1) }
            guard length > 0, length <= QuickShareInbound.Limits.frame else { return self.end(self.strange) }
            self.connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] body, _, _, error in
                guard let self, self.stage != .closed else { return }
                guard let body, body.count == length, error == nil else { return self.connectionLost(cleanly: false) }
                self.handle(body)
                if self.stage != .closed { self.receiveFrame() }
            }
        }
    }

    private var strange: SendResult { .failed("the phone sent something this app doesn’t understand") }

    private func handle(_ frame: Data) {
        do {
            switch stage {
            case .connecting, .closed:
                break

            case .serverInit:
                let answer = try Ukey2.open(frame, expecting: .serverInit)
                guard answer.int(1) == 1 else { throw Ukey2.Refused(alert: .badVersion) }
                guard answer.bytes(2)?.count == 32 else { throw Ukey2.Refused(alert: .badRandom) }
                guard answer.number(3) == Ukey2.p256SHA512 else { throw Ukey2.Refused(alert: .badHandshakeCipher) }
                guard let peerKey = answer.bytes(4), let handshake else { throw Ukey2.Refused(alert: .badMessageData) }
                channel = try handshake.finish(peerKeyMessage: peerKey, clientInit: clientInit, serverInit: frame, asServer: false)
                self.handshake = nil
                sendRaw(clientFinish)
                sendRaw(OfflineFrame.connectionResponse(accepted: true).encoded)
                move(to: .connectionResponse)

            case .connectionResponse:
                guard case .connectionResponse(let accepted) = try OfflineFrame(frame) else { return }
                guard accepted else { return end(.declined) }
                move(to: .pairing) // from here on everything is encrypted
                if let qr, let auth = channel?.auth, let signature = qr.signature(for: auth) {
                    try send(.pairedKeyEncryptionSigned(signature))
                } else {
                    try send(.pairedKeyEncryption)
                }

            case .pairing, .waiting, .sending, .goodbye:
                guard var channel else { return end(strange) }
                let plain = try channel.open(frame)
                self.channel = channel
                try handleSecure(OfflineFrame(plain))
            }
        } catch let refused as Ukey2.Refused {
            sendRaw(Ukey2.alert(refused.alert))
            end(.failed("the secure connection couldn’t be set up"))
        } catch is SecureChannel.Failed {
            end(.failed("a message failed its security check"))
        } catch {
            end(strange)
        }
    }

    private func handleSecure(_ frame: OfflineFrame) throws {
        switch frame {
        case .payload(let piece):
            // The receiving side only ever sends short messages.
            guard piece.kind == .bytes else { return end(strange) }
            var buffer = messages[piece.id] ?? Data()
            guard piece.offset == Int64(buffer.count),
                  messages.values.reduce(piece.body.count, { $0 + $1.count }) <= QuickShareInbound.Limits.frame,
                  messages.count < 16 || messages[piece.id] != nil else { return end(strange) }
            buffer.append(piece.body)
            messages[piece.id] = piece.isLast ? nil : buffer
            if piece.isLast { try handleSharing(SharingFrame(buffer)) }
        case .payloadStopped(let id):
            if items.contains(where: { $0.offer.payloadID == id }) || text?.offer.payloadID == id { end(.cancelledByPhone) }
        case .keepAlive(let ack):
            if ack {
                keepAlivesAnswered += 1
                // Messages arrive in order, so an answer to a keep-alive that was sent after the last
                // piece of the last file proves that everything before it arrived too.
                if stage == .goodbye, askedAtEnd, keepAlivesAnswered >= keepAlivesSent { end(.sent) }
            } else {
                try sendFrame(.keepAlive(ack: true))
            }
        case .disconnection:
            connectionLost(cleanly: true)
        case .connectionRequest, .connectionResponse, .other:
            break
        }
    }

    private func handleSharing(_ frame: SharingFrame) throws {
        switch frame {
        case .pairedKeyEncryption, .pairedKeyEncryptionSigned:
            guard stage == .pairing, !sentPairedResult else { return }
            sentPairedResult = true
            try send(.pairedKeyResult)
        case .pairedKeyResult:
            guard stage == .pairing else { return }
            move(to: .waiting)
            try send(.introduction(.init(files: items.map(\.offer), texts: text.map { [$0.offer] } ?? [])))
            events.waiting(channel?.code ?? "")
        case .response(let answer):
            guard stage == .waiting else { return }
            switch answer {
            case .accept:
                move(to: .sending)
                lastMoved = Date()
                if let text {
                    try sendBytes(text.data, id: text.offer.payloadID)
                    sentBytes = totalBytes
                    events.progress(sentBytes, totalBytes)
                    move(to: .goodbye)
                } else {
                    sendNextPiece()
                }
            case .reject:         end(.declined)
            case .notEnoughSpace: end(.noSpace)
            case .unsupported:    end(.notSupported)
            case .timedOut:       end(.unanswered)
            }
        case .cancel:
            end(.cancelledByPhone)
        case .introduction, .other:
            break
        }
    }

    // MARK: The files

    /// Sends one piece, and the next one once this one is on its way, so a big file is never held
    /// in memory.
    private func sendNextPiece() {
        guard stage == .sending else { return }
        // Everything is handed over. The phone says goodbye once it has it all.
        guard current < items.count else { return move(to: .goodbye) }
        let item = items[current]
        let size = item.offer.size
        var body = Data()
        if offset < size {
            let wanted = Int(min(Int64(Limits.piece), size - offset))
            if offset == 0 { reading = Self.open(item) }
            guard let read = try? reading?.read(upToCount: wanted), !read.isEmpty else {
                return end(.failed("“\(item.offer.name)” changed or couldn’t be read while it was being sent"))
            }
            body = read
        }
        let isLast = body.isEmpty // an empty piece marks the end of a file
        let piece = OfflineFrame.PayloadPiece(id: item.offer.payloadID, kind: .file, totalSize: size,
                                              offset: offset, isLast: isLast, body: body)
        do {
            try sendFrame(.payload(piece)) { [weak self] in
                guard let self, self.stage == .sending else { return }
                self.lastMoved = Date()
                self.sentBytes += Int64(body.count)
                if !isLast { self.events.progress(self.sentBytes, self.totalBytes) }
                self.sendNextPiece()
            }
        } catch {
            return end(.failed("the connection to the phone was lost"))
        }
        offset += Int64(body.count)
        if isLast {
            try? reading?.close()
            reading = nil
            current += 1
            offset = 0
        }
    }

    // MARK: Sending

    private func send(_ frame: SharingFrame) throws {
        try sendBytes(frame.encoded, id: .random(in: .min ... .max))
    }

    private func sendBytes(_ data: Data, id: Int64) throws {
        let size = Int64(data.count)
        try sendFrame(.payload(.init(id: id, kind: .bytes, totalSize: size, offset: 0, isLast: false, body: data)))
        try sendFrame(.payload(.init(id: id, kind: .bytes, totalSize: size, offset: size, isLast: true, body: Data())))
    }

    private func sendKeepAlive() throws {
        lastKeepAlive = Date()
        keepAlivesSent += 1
        try sendFrame(.keepAlive(ack: false))
    }

    private func sendFrame(_ frame: OfflineFrame, then: (() -> Void)? = nil) throws {
        guard var channel else { throw SecureChannel.Failed() }
        let sealed = try channel.seal(frame.encoded)
        self.channel = channel
        sendRaw(sealed, then: then)
    }

    private func sendRaw(_ frame: Data, then: (() -> Void)? = nil) {
        guard stage != .closed else { return }
        var data = Data([UInt8(truncatingIfNeeded: frame.count >> 24), UInt8(truncatingIfNeeded: frame.count >> 16),
                         UInt8(truncatingIfNeeded: frame.count >> 8), UInt8(truncatingIfNeeded: frame.count)])
        data.append(frame)
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard error != nil else { then?(); return }
            // At the end the phone may already have closed its side; what it said before that counts,
            // and the reading side finds out.
            if let self, self.stage != .goodbye { self.connectionLost(cleanly: false) }
        })
    }

    // MARK: Ending

    private func move(to next: Stage) {
        stage = next
        stageStarted = Date()
    }

    private func connectionLost(cleanly: Bool) {
        switch stage {
        case .closed:            break
        case .goodbye where cleanly: end(.sent) // the phone closes the connection when it has everything
        case .waiting where cleanly: end(.cancelledByPhone)
        case .goodbye:           end(.failed("the phone closed the connection without confirming. Check the phone: everything may have arrived"))
        case .connecting:        end(.failed("the phone couldn’t be reached"))
        default:                 end(.failed("the connection to the phone was lost"))
        }
    }

    private func end(_ result: SendResult) {
        guard stage != .closed else { return }
        if [.pairing, .waiting, .sending, .goodbye].contains(stage) {
            if result == .stopped { try? send(.cancel) }
            if case .failed = result { try? send(.cancel) }
            try? sendFrame(.disconnection)
        }
        stage = .closed
        watchdog?.cancel()
        watchdog = nil
        try? reading?.close()
        reading = nil
        items = []

        // Let what was just sent go out, then close. The timer is a backstop.
        let connection = connection
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
        queue.asyncAfter(deadline: .now() + 2) { connection.cancel() }
        events.finished(result)
    }

    private func startWatchdog() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in self?.look() }
        timer.resume()
        watchdog = timer
    }

    private func look(now: Date = Date()) {
        let waited = now.timeIntervalSince(stageStarted)
        switch stage {
        case .connecting, .serverInit, .connectionResponse, .pairing:
            if waited > Limits.setupSeconds { return end(.failed("the phone didn’t respond")) }
        case .waiting:
            if waited > Limits.answerSeconds { return end(.unanswered) }
        case .sending:
            if now.timeIntervalSince(lastMoved) > Limits.quietSeconds { return end(.failed("the phone stopped receiving")) }
        case .goodbye:
            // A phone that waits for this Mac to close first: ask whether it is still reading. (Not
            // sooner: a message that meets a closing connection can wipe out the phone's goodbye.)
            if waited > 3, !askedAtEnd {
                askedAtEnd = true
                try? sendKeepAlive()
            }
            // Not every phone answers that. Everything has been handed over by now.
            if waited > Limits.goodbyeSeconds { return end(.sent) }
        case .closed:
            return
        }
        if [.pairing, .waiting, .sending].contains(stage), now.timeIntervalSince(lastKeepAlive) >= 10 { try? sendKeepAlive() }
    }
}
