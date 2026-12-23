import AVFoundation
import SwiftUI

/// "Phone Webcam": the phone's camera as a camera of this Mac, for Zoom, FaceTime and every other app.
///
/// macOS only lets a *camera extension* add a camera: a small separate program inside the app, which has to be
/// signed with a Developer ID and allowed once by the person (WebcamExtension.swift, CameraExtension/). A build
/// without that signature can't have one, and then this feature isn't offered at all.
///
/// The way of a picture: phone → PhoneLink → PhonePictures (decoded) → turned and fitted here → the extension →
/// the app that is watching. Without sound: a microphone is chosen in the video app.

/// Where the camera extension stands on this Mac.
enum WebcamSetup: Equatable {
    case checking
    /// This copy of the app isn't signed in the way macOS asks for. Nothing the person does can change that.
    case unavailable
    /// macOS only accepts extensions of apps in the Applications folder.
    case wrongPlace
    case missing
    case waitingForApproval
    case restartNeeded
    case ready
    case removing
    case failed(String)
}

@MainActor
protocol WebcamInstaller: AnyObject {
    var onChange: (WebcamSetup) -> Void { get set }
    /// Asks macOS how things stand. Changes nothing.
    func look()
    func install()
    func remove()
}

/// The door into the extension.
protocol WebcamOutput: AnyObject, Sendable {
    func open() async throws
    /// From any thread. Does nothing while the door is closed.
    func send(_ picture: CVPixelBuffer)
    func close()
    /// How many apps are watching; nil when it isn't known.
    var viewers: Int? { get }
}

/// Everything that happens to a picture on its way, away from the main thread.
final class WebcamPipeline: @unchecked Sendable {
    private let lock = NSLock()
    private let output: WebcamOutput
    private let picture = WebcamPicture()
    private let working = DispatchQueue(label: "phonemirror.webcam", qos: .userInteractive)
    private var look = WebcamPicture.Look(), size = CGSize(width: 1920, height: 1080), number = 0
    private var show: (CMSampleBuffer) -> Void = { _ in }

    init(output: WebcamOutput) { self.output = output }

    func use(_ look: WebcamPicture.Look, size: CGSize) { lock.withLock { (self.look, self.size) = (look, size) } }
    /// Where the preview is.
    func preview(_ show: @escaping (CMSampleBuffer) -> Void) { lock.withLock { self.show = show } }

    /// Takes the pictures of a new link. Pictures of an earlier one, still on their way, are thrown away.
    func attach(to link: PhoneLink) {
        let mine = lock.withLock { () -> Int in
            number += 1
            return number
        }
        let decoder = PhonePictures { [weak self] image, _ in self?.take(image, from: mine) }
        link.onFrame = { decoder.decode($0) }
    }

    /// From now on nothing goes out any more, not even what is being worked on.
    func cut() {
        lock.withLock { number += 1 }
        working.sync {}
    }

    private func take(_ image: CVPixelBuffer, from number: Int) {
        nonisolated(unsafe) let image = image
        working.async { [self] in
            let (current, look, size, show) = lock.withLock { (self.number, self.look, self.size, self.show) }
            guard current == number, let ready = picture.convert(image, look, to: size) else { return }
            output.send(ready)
            if let sample = WebcamFormat.sample(ready) {
                if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
                    let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
                    CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                         Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
                }
                show(sample)
            }
        }
    }
}

@MainActor
final class Webcam: ObservableObject {
    struct Phone {
        let name: String
        let makeLink: (PhoneLink.Options) -> PhoneLink
        let waitForPhone: () async -> Bool
        /// 30 or 60: what the phone's camera can do of what was chosen.
        let rate: (_ front: Bool) async -> Int
    }

    @Published private(set) var setup = WebcamSetup.checking
    @Published private(set) var phase = SteadyLink.State.off { didSet { if (oldValue == .off) != (phase == .off) { onActive() } } }
    @Published private(set) var viewers: Int?
    @Published private(set) var phoneName = ""
    /// Why it didn't start, or what was done differently.
    @Published private(set) var note: String?
    let choices: CameraChoices
    let pipeline: WebcamPipeline
    /// The camera was switched on or off.
    var onActive: () -> Void = {}

    private let installer: WebcamInstaller
    private let output: WebcamOutput
    private var phone: Phone?
    private var line: SteadyLink?
    private var video: PhoneLink.Video?
    private var starting: Task<Void, Never>?
    private var watching: Task<Void, Never>?

    /// The phone's camera is on, or about to be.
    var isOn: Bool { phase != .off }

    init(choices: CameraChoices, installer: WebcamInstaller, output: WebcamOutput) {
        self.choices = choices
        self.installer = installer
        self.output = output
        pipeline = WebcamPipeline(output: output)
        installer.onChange = { [weak self] in self?.setupChanged($0) }
        choices.onChange = { [weak self] in self?.choicesChanged() }
    }

    // MARK: The extension

    func checkSetup() { installer.look() }
    func install() { installer.install() }
    func remove() {
        stop()
        installer.remove()
    }

    private func setupChanged(_ new: WebcamSetup) {
        setup = new
        if new != .ready, isOn { stop() }
    }

    // MARK: On and off

    func start(_ phone: Phone) {
        guard phase == .off, setup == .ready else { return }
        self.phone = phone
        phoneName = phone.name
        note = nil
        phase = .connecting
        starting = Task {
            do { try await output.open() } catch {
                guard !Task.isCancelled else { return }
                stop()
                note = (error as? WebcamProblem)?.words ?? "macOS didn’t open “\(WebcamFormat.name)”. Restart the Mac and try again."
                return
            }
            guard !Task.isCancelled else { return output.close() }
            await connect()
        }
    }

    /// At once, from every state: the phone's camera goes off and no picture leaves any more.
    func stop() {
        starting?.cancel()
        starting = nil
        watching?.cancel()
        watching = nil
        line?.onState = { _ in }
        line?.stop()
        line = nil
        pipeline.cut()
        output.close()
        phone = nil
        video = nil
        viewers = nil
        phase = .off
    }

    func tryAgain() { line?.tryAgain() }

    private func connect() async {
        guard let phone else { return }
        let wanted = choices.rate
        let rate = await phone.rate(choices.usesFront)
        guard !Task.isCancelled, isOn else { return }
        note = rate < wanted ? "This camera doesn’t do 60 pictures a second. It runs with 30." : nil
        let video = Self.video(choices, rate: rate)
        self.video = video
        line?.onState = { _ in }
        line?.stop()
        pipeline.use(look, size: choices.quality.size)
        let pipeline = pipeline
        let line = SteadyLink(makeLink: {
            let link = phone.makeLink(PhoneLink.Options(video: video))
            pipeline.attach(to: link)
            return link
        }, waitForPhone: phone.waitForPhone)
        line.onState = { [weak self] in self?.changed($0) }
        self.line = line
        line.start()
    }

    static func video(_ choices: CameraChoices, rate: Int) -> PhoneLink.Video {
        .init(source: .camera(front: choices.usesFront), maxSize: Int(choices.quality.size.width),
              bitRate: (choices.quality == .hd ? 5_000_000 : 10_000_000) * (rate == 60 ? 3 : 2) / 2, maxFPS: rate, cameraRatio: "16:9")
    }

    private var look: WebcamPicture.Look {
        .init(angle: choices.position.angle(front: choices.usesFront), mirrored: choices.mirrored, fills: choices.fills)
    }

    /// Turning, mirroring and filling happen on this Mac, at once. The rest needs the phone's camera to start again.
    private func choicesChanged() {
        guard isOn, let video else { return }
        let new = Self.video(choices, rate: video.maxFPS)
        guard new != video || (choices.rate == 60) != (video.maxFPS == 60) && note == nil else {
            if choices.rate == video.maxFPS { note = nil }
            return pipeline.use(look, size: choices.quality.size)
        }
        pipeline.cut()
        starting?.cancel()
        starting = Task { await connect() }
    }

    private func changed(_ state: SteadyLink.State) {
        guard isOn, state != .off else { return }
        phase = state
        watching?.cancel()
        watching = nil
        switch state {
        case .live:
            Announcement.say("The phone’s camera is on")
            watching = Task { [weak self] in // only while the camera is on
                while !Task.isCancelled {
                    guard let self else { return }
                    let now = self.output.viewers
                    if now != self.viewers { self.viewers = now }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        case .lost:
            pipeline.cut()
            Announcement.say("The phone’s camera stopped")
        default: break
        }
    }
}

struct WebcamProblem: Error { let words: String }
