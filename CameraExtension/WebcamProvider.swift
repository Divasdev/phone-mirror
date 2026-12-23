import CoreGraphics
import CoreMediaIO
import CoreText
import Foundation
import IOKit.audio
#if canImport(PhoneMirror)
@testable import PhoneMirror // the tests; the extension itself is compiled without the app
#endif

/// Decides what the apps that use the camera get to see: the phone's pictures while they arrive, and otherwise
/// a still that says so. Never an old picture: that would look as if the camera were still on.
final class WebcamRelay: @unchecked Sendable {
    /// Without a new picture for this long, the still is shown.
    static let patience: TimeInterval = 1

    private let queue = DispatchQueue(label: "in.phonemirror.app.camera.relay", qos: .userInteractive)
    private let send: (CMSampleBuffer) -> Void
    private let picture = WebcamPicture()
    private var timer: DispatchSourceTimer?
    private var size = WebcamFormat.sizes[0]
    private var rate = 30
    private var lastPicture = Date.distantPast, lastSent = CMTime.invalid
    private var stills: [Int: CVPixelBuffer] = [:]

    init(send: @escaping (CMSampleBuffer) -> Void) { self.send = send }

    /// What the watching app asked for.
    func use(size: CGSize, rate: Int) {
        queue.async {
            self.size = size
            self.rate = max(1, rate)
        }
    }

    /// The first app is watching.
    func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            timer.schedule(deadline: .now(), repeating: 1.0 / 30, leeway: .milliseconds(3))
            timer.setEventHandler { [weak self] in self?.fillIn() }
            timer.resume()
            self.timer = timer
        }
    }

    /// Nobody is watching any more.
    func stop() {
        queue.async {
            self.timer?.cancel()
            self.timer = nil
        }
    }

    /// A picture from Phone Mirror.
    func take(_ sample: CMSampleBuffer) {
        guard let image = CMSampleBufferGetImageBuffer(sample) else { return }
        queue.async {
            self.lastPicture = Date()
            guard self.timer != nil else { return }
            // An app that asked for 30 pictures a second doesn't get 60.
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            if self.lastSent.isValid, CMTimeSubtract(now, self.lastSent).seconds < 0.75 / Double(self.rate) { return }
            guard let fitted = self.picture.convert(image, .init(), to: self.size) else { return }
            self.pass(fitted, now)
        }
    }

    /// Phone Mirror has stopped the camera: the still comes at once.
    func end() { queue.async { self.lastPicture = .distantPast } }

    private func pass(_ image: CVPixelBuffer, _ now: CMTime) {
        guard let sample = WebcamFormat.sample(image, at: now, rate: rate) else { return }
        lastSent = now
        send(sample)
    }

    private func fillIn() {
        guard Date().timeIntervalSince(lastPicture) > Self.patience, let still = still(size) else { return }
        pass(still, CMClockGetTime(CMClockGetHostTimeClock()))
    }

    private func still(_ size: CGSize) -> CVPixelBuffer? {
        if let ready = stills[Int(size.width)] { return ready }
        guard let drawn = Self.draw(size), let fitted = picture.convert(drawn, .init(), to: size) else { return nil }
        stills[Int(size.width)] = fitted
        return fitted
    }

    /// The still: a dark picture with the camera's name and what to do.
    static func draw(_ size: CGSize) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let unit = size.height / 720
        context.setFillColor(CGColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        let phone = CGRect(x: size.width / 2 - 46 * unit, y: size.height / 2 - 10 * unit, width: 92 * unit, height: 176 * unit)
        context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.55))
        context.setLineWidth(6 * unit)
        context.addPath(CGPath(roundedRect: phone, cornerWidth: 18 * unit, cornerHeight: 18 * unit, transform: nil))
        context.strokePath()
        write(WebcamFormat.name, size: 34 * unit, bold: true, alpha: 0.95, y: size.height / 2 - 84 * unit, width: size.width, context)
        write("Open Phone Mirror and start the camera.", size: 22 * unit, bold: false, alpha: 0.6, y: size.height / 2 - 126 * unit, width: size.width, context)
        return buffer
    }

    private static func write(_ text: String, size: CGFloat, bold: Bool, alpha: CGFloat, y: CGFloat, width: CGFloat, _ context: CGContext) {
        guard let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil) else { return }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha),
        ]))
        context.textPosition = CGPoint(x: (width - CTLineGetTypographicBounds(line, nil, nil, nil)) / 2, y: y)
        CTLineDraw(line, context)
    }
}

/// The camera as macOS sees it: one provider with one device, which has a stream that apps watch and a second,
/// hidden one that takes the pictures from Phone Mirror.
final class WebcamProvider: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    let device = WebcamDevice()

    override init() {
        super.init()
        provider = CMIOExtensionProvider(source: self, clientQueue: nil)
        do { try provider.addDevice(device.device) } catch { fatalError("The camera couldn’t be added: \(error.localizedDescription)") }
    }

    func connect(to client: CMIOExtensionClient) throws {}
    func disconnect(from client: CMIOExtensionClient) {}
    var availableProperties: Set<CMIOExtensionProperty> { [.providerManufacturer] }
    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let result = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) { result.manufacturer = "Phone Mirror" }
        return result
    }
    func setProviderProperties(_ providerProperties: CMIOExtensionProviderProperties) throws {}
}

final class WebcamDevice: NSObject, CMIOExtensionDeviceSource {
    private(set) var device: CMIOExtensionDevice!
    private(set) var source: WebcamSource!
    private(set) var sink: WebcamSink!
    static let viewers = CMIOExtensionProperty(rawValue: WebcamFormat.viewers)

    override init() {
        super.init()
        device = CMIOExtensionDevice(localizedName: WebcamFormat.name, deviceID: WebcamFormat.device, legacyDeviceID: nil, source: self)
        source = WebcamSource()
        sink = WebcamSink(relay: source.relay)
        do {
            try device.addStream(source.stream)
            try device.addStream(sink.stream)
        } catch { fatalError("The camera’s streams couldn’t be added: \(error.localizedDescription)") }
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.deviceTransportType, .deviceModel, Self.viewers] }
    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let result = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) { result.transportType = kIOAudioDeviceTransportTypeVirtual }
        if properties.contains(.deviceModel) { result.model = WebcamFormat.name }
        if properties.contains(Self.viewers) {
            result.setPropertyState(CMIOExtensionPropertyState(value: "\(source.stream.streamingClients.count)" as NSString), forProperty: Self.viewers)
        }
        return result
    }
    func setDeviceProperties(_ deviceProperties: CMIOExtensionDeviceProperties) throws {}
}

/// The stream that Zoom, FaceTime and the others watch.
final class WebcamSource: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    private(set) var relay: WebcamRelay!
    let formats = WebcamSource.offered()
    private let lock = NSLock()
    private var index = 0, duration = CMTime(value: 1, timescale: 30), watching = 0

    override init() {
        super.init()
        stream = CMIOExtensionStream(localizedName: WebcamFormat.name, streamID: WebcamFormat.source, direction: .source, clockType: .hostTime, source: self)
        relay = WebcamRelay { [weak self] sample in
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            self?.stream.send(sample, discontinuity: [], hostTimeInNanoseconds: UInt64(max(0, time.seconds) * 1_000_000_000))
        }
    }

    static func offered() -> [CMIOExtensionStreamFormat] {
        let durations = WebcamFormat.rates.map { CMTime(value: 1, timescale: CMTimeScale($0)) }
        return WebcamFormat.sizes.compactMap(WebcamFormat.description).map {
            CMIOExtensionStreamFormat(formatDescription: $0, maxFrameDuration: durations.first!, minFrameDuration: durations.last!, validFrameDurations: durations)
        }
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.streamActiveFormatIndex, .streamFrameDuration] }
    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let result = CMIOExtensionStreamProperties(dictionary: [:])
        let (index, duration) = lock.withLock { (self.index, self.duration) }
        if properties.contains(.streamActiveFormatIndex) { result.activeFormatIndex = index }
        if properties.contains(.streamFrameDuration) { result.frameDuration = duration }
        return result
    }
    func setStreamProperties(_ properties: CMIOExtensionStreamProperties) throws {
        let (index, duration) = lock.withLock { () -> (Int, CMTime) in
            if let new = properties.activeFormatIndex, formats.indices.contains(new) { index = new }
            if let new = properties.frameDuration, new.isValid, new.seconds > 0 { duration = new }
            return (index, duration)
        }
        relay.use(size: WebcamFormat.sizes[index], rate: Int((1 / duration.seconds).rounded()))
    }

    /// Whether an app may use a camera is decided by macOS and the person (Privacy & Security → Camera).
    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool { true }
    func startStream() throws {
        lock.withLock { watching += 1 }
        relay.start()
    }
    func stopStream() throws {
        if lock.withLock({ () -> Bool in watching = max(0, watching - 1); return watching == 0 }) { relay.stop() }
    }
}

/// The way in for Phone Mirror's pictures.
final class WebcamSink: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    private let relay: WebcamRelay
    let formats = WebcamSource.offered()
    private let lock = NSLock()
    private var client: CMIOExtensionClient?
    private var isRunning = false

    init(relay: WebcamRelay) {
        self.relay = relay
        super.init()
        stream = CMIOExtensionStream(localizedName: "Phone Mirror", streamID: WebcamFormat.sink, direction: .sink, clockType: .hostTime, source: self)
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        [.streamActiveFormatIndex, .streamFrameDuration, .streamSinkBufferQueueSize, .streamSinkBuffersRequiredForStartup]
    }
    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let result = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { result.activeFormatIndex = 0 }
        if properties.contains(.streamFrameDuration) { result.frameDuration = CMTime(value: 1, timescale: 30) }
        // A short queue: a late picture is worth less than the next one.
        if properties.contains(.streamSinkBufferQueueSize) { result.sinkBufferQueueSize = 2 }
        if properties.contains(.streamSinkBuffersRequiredForStartup) { result.sinkBuffersRequiredForStartup = 1 }
        return result
    }
    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {}

    /// Nobody but Phone Mirror puts pictures into this camera.
    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        guard Self.isPhoneMirror(client.signingID) else { return false }
        lock.withLock { self.client = client }
        return true
    }
    static func isPhoneMirror(_ signingID: String?) -> Bool { signingID == WebcamFormat.appID }

    func startStream() throws {
        let client = lock.withLock { () -> CMIOExtensionClient? in
            isRunning = true
            return self.client
        }
        if let client { next(from: client) }
    }
    func stopStream() throws {
        lock.withLock {
            isRunning = false
            client = nil
        }
        relay.end()
    }

    private func next(from client: CMIOExtensionClient) {
        stream.consumeSampleBuffer(from: client) { [weak self] sample, number, _, _, error in
            guard let self, lock.withLock({ self.isRunning }) else { return }
            if let sample {
                relay.take(sample)
                let now = CMClockGetTime(CMClockGetHostTimeClock())
                stream.notifyScheduledOutputChanged(CMIOExtensionScheduledOutput(sequenceNumber: number, hostTimeInNanoseconds: UInt64(now.seconds * 1_000_000_000)))
                next(from: client)
            } else {
                // Nothing there, or an error: not in a tight circle.
                DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + (error == nil ? 0.005 : 0.05)) { self.next(from: client) }
            }
        }
    }
}
