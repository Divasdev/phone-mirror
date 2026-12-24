import Combine
import SwiftUI

/// Capture: text on the screen, presentations, screenshots and recordings, and the phone as a camera.
@MainActor
final class CaptureTools: ToolArea {
    private let defaults: UserDefaults
    /// The rest of the app. Set as soon as it exists.
    private weak var state: AppState?
    /// The tests put in their own folders and clipboard.
    var world = CaptureWorld() {
        didSet {
            card.showsPanel = world.showsWindows
            countdown.showsPanel = world.showsWindows
            presentation.showsWindows = world.showsWindows
        }
    }

    let recording = PhoneRecording()
    /// The time on a recording of the phone's camera.
    let cameraClock = RecordingClock()
    let countdown = Countdown()
    let store: CaptureStore
    let card = CaptureCard()
    let list = CapturesWindowController()
    let copyText: CopyTextModel
    private let copyTextWindow: CopyTextWindowController
    let presentation: Presentation
    let camera: CameraChoices
    let webcam: Webcam
    private let webcamWindow: WebcamWindowController
    /// Without the right signature this app can't have a webcam, and then nothing of it is shown (WebcamExtension.swift).
    var offersWebcam = WebcamBuild.isPossible

    // MARK: Settings

    @Published var showsCard: Bool { didSet { defaults.set(showsCard, forKey: "showCaptureCard") } }
    @Published var screenshotDelay: Int { didSet { defaults.set(screenshotDelay, forKey: "screenshotCountdown") } }
    @Published var recordingDelay: Int { didSet { defaults.set(recordingDelay, forKey: "recordingCountdown") } }
    var folders: CaptureFolders { CaptureFolders(defaults: defaults, world: world) }

    private var changes: [AnyCancellable] = []

    init(defaults: UserDefaults) {
        self.defaults = defaults
        store = CaptureStore(defaults: defaults)
        copyText = CopyTextModel(defaults: defaults)
        copyTextWindow = CopyTextWindowController(model: copyText)
        presentation = Presentation(defaults: defaults)
        camera = CameraChoices(defaults: defaults)
        webcam = Webcam(choices: camera, installer: SystemExtensionInstaller(), output: WebcamFeed())
        webcamWindow = WebcamWindowController(webcam: webcam)
        showsCard = defaults.object(forKey: "showCaptureCard") as? Bool ?? true
        screenshotDelay = Self.delay(defaults, "screenshotCountdown")
        recordingDelay = Self.delay(defaults, "recordingCountdown")

        recording.onDone = { [weak self] in self?.recordingDone($0) }
        card.onCopy = { [weak self] in self?.copy($0) }
        card.onSave = { [weak self] in self?.save($0) }
        card.onCopyText = { [weak self] item in
            switch item {
            case .file(let url, _):  self?.copyTextWindow.show(.file(url))
            case .picture(let png):  self?.copyTextWindow.show(.picture(png))
            }
        }
        copyText.copy = { [weak self] in self?.copy($0) }
        copyText.savePicture = { [weak self] in self?.save($0) }
        // Only changes that come now and then are passed on: they draw the whole panel again. The clocks and the
        // list have views of their own.
        presentation.onPresenting = { [weak self] in self?.objectWillChange.send() }
        webcam.onActive = { [weak self] in self?.objectWillChange.send() }
        changes = [recording.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                   countdown.$left.map { $0 != nil }.removeDuplicates().dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }]
    }

    private static func delay(_ defaults: UserDefaults, _ key: String) -> Int {
        let saved = defaults.integer(forKey: key)
        return Countdown.choices.contains(saved) ? saved : 0
    }

    func connect(_ state: AppState) {
        self.state = state
        presentation.mirror = { [weak state] in state?.scrcpy.processID }
    }

    // MARK: Tools

    func tools(for state: AppState) -> [Tool] {
        let hasPhone = state.currentPhone?.isReady == true && state.toolsFound
        let missing = "Connect a phone first."
        let tools = [
            Tool(id: .copyText, title: "Copy Text", symbol: "text.viewfinder", tint: .indigo,
                 help: hasPhone ? "Reads the text on the phone’s screen, so you can copy it. It stays on this Mac." : missing,
                 isEnabled: hasPhone) { [weak self] in self?.readText(state) },
            Tool(id: .presentation, title: presentation.isPresenting ? "End Presentation" : "Present", symbol: "play.rectangle", tint: .purple,
                 help: hasPhone || presentation.isPresenting ? "The phone in a clean window or on a whole display, with drawing tools." : missing,
                 isOn: presentation.isPresenting, isEnabled: hasPhone || presentation.isPresenting) { [weak self] in self?.present(state) },
            Tool(id: .screenshotToClipboard, title: "Copy Screenshot", symbol: "camera.on.rectangle", tint: .green,
                 help: hasPhone ? "Puts a picture of the phone’s screen on the clipboard, without saving a file." : missing,
                 isEnabled: hasPhone && (!state.isBusy || countdown.isRunning)) { state.takeScreenshot(toClipboard: true) },
            Tool(id: .captures, title: "Captures", symbol: "photo.stack", tint: .teal,
                 help: "Your latest screenshots and recordings.") { [weak self] in self?.showList() },
        ]
        guard offersWebcam else { return tools }
        return tools + [Tool(id: .webcam, title: "Phone Webcam", symbol: "web.camera", tint: .teal,
                             help: "Your phone’s camera in Zoom, FaceTime and other apps.", isOn: webcam.isOn) { [weak self] in self?.showWebcam(state) }]
    }

    var isBusy: Bool { recording.isJoining || countdown.isRunning || presentation.isPresenting || webcam.isOn }
    var hidesToolbar: Bool { presentation.isPresenting }

    /// A mirror that starts again during a presentation (after a pause of the recording, say) is hidden again.
    func mirrorChanged(_ state: AppState) { if state.isMirroring { presentation.hideMirror() } }

    private var isQuitting = false

    func quit(_ state: AppState) {
        isQuitting = true
        presentation.forgetHeld()
        presentation.end()
        webcam.stop()
        countdown.cancel()
        recording.finishForQuit()
        cameraClock.reset()
        card.close()
        list.close()
        copyTextWindow.close()
        webcamWindow.close()
    }

    func showList() {
        presentation.leaveFullScreen()
        list.show(store: store, pasteboard: world.pasteboard)
    }

    /// "Copy Text": of the phone in use now. A new picture later on is of that same phone.
    func readText(_ state: AppState) {
        guard let adb = state.adb, let phone = state.currentPhone else { return state.show(.phoneNotFound()) }
        presentation.leaveFullScreen()
        copyTextWindow.show(.phone(adb, phone.serial))
    }

    /// Starts a presentation of the phone in use now, or ends the running one.
    func present(_ state: AppState) {
        if presentation.isPresenting { return presentation.end() }
        guard let adb = state.adb, let phone = state.currentPhone, phone.isReady else { return state.show(.phoneNotFound()) }
        let serial = phone.serial
        presentation.start(.init(name: phone.model?.replacingOccurrences(of: "_", with: " ") ?? "your phone",
                                 video: Presentation.video(usb: phone.connection == .usb, quality: state.quality),
                                 makeLink: { [weak state] options in
                                     let link = PhoneLink(adb: adb, serial: serial, options: options)
                                     link.onTypedPaste = { text in MainActor.assumeIsolated { state?.share.clipboard.expectEcho(text) } }
                                     return link
                                 },
                                 waitForPhone: { await Reconnect.waitForPhone(serial, adb: adb, waits: [1, 2, 3, 5, 8]) { _ in } != nil }))
    }

    /// "Phone Webcam": its window. The camera itself is only switched on there, with the phone in use at that moment.
    func showWebcam(_ state: AppState) {
        guard offersWebcam else { return }
        presentation.leaveFullScreen()
        webcamWindow.show { [weak self, weak state] in
            guard let self, let state else { return nil }
            guard let adb = state.adb, let phone = state.currentPhone, phone.isReady else {
                state.show(.phoneNotFound())
                return nil
            }
            guard state.cameraWindow == nil else {
                state.show(FriendlyError(title: "The phone’s camera is in use.", advice: "Close its window first. A phone lends its camera to one program at a time."))
                return nil
            }
            return webcamPhone(adb: adb, serial: phone.serial, name: phone.model, scrcpy: state.scrcpyURL)
        }
    }

    func webcamPhone(adb: ADB, serial: String, name: String?, scrcpy: URL?) -> Webcam.Phone {
        .init(name: name?.replacingOccurrences(of: "_", with: " ") ?? "Your phone",
              makeLink: { PhoneLink(adb: adb, serial: serial, options: $0) },
              waitForPhone: { await Reconnect.waitForPhone(serial, adb: adb, waits: [1, 2, 3, 5, 8]) { _ in } != nil },
              rate: { [camera] front in await camera.rate(front: front, serial: serial, scrcpy: scrcpy, adb: adb) })
    }

    // MARK: Files

    /// A new, free file name in the folder for this kind. nil when not even the usual folder exists.
    func newFile(_ kind: CaptureKind) -> CaptureFolders.Place? {
        guard var place = folders.place(for: kind) else { return nil }
        try? FileManager.default.createDirectory(at: place.url, withIntermediateDirectories: true)
        place = .init(url: AppState.freeCaptureFile(in: place.url, prefix: kind.prefix, ending: kind.ending), note: place.note)
        if let note = place.note { notes[place.url] = note }
        return place
    }
    /// What has to be said about a file once it is finished.
    private var notes: [URL: String] = [:]

    /// A screenshot, a video or a part of one is on the disk.
    func finished(_ file: URL, kind: CaptureKind, note: String? = nil) {
        store.add(file, kind: kind)
        list.refreshIfVisible()
        state?.lastCapture = file
        guard !isQuitting else { return }
        let words = [notes.removeValue(forKey: file), note].compactMap { $0 }.joined(separator: " ")
        // Something to say is said even when the card is switched off.
        if showsCard || !words.isEmpty { card.show(.file(file, kind), note: words.isEmpty ? nil : words) }
    }

    private func recordingDone(_ outcome: PhoneRecording.Outcome) {
        let early = endedEarly ? "The connection to the phone ended, and the recording with it." : nil
        endedEarly = false
        switch outcome {
        case .video(let file):
            finished(file, kind: .recording, note: early)
            check(file, kind: .recording)
        case .parts(let files, let turned):
            for file in files { store.add(file, kind: .recording) }
            finishedParts(files, turned: turned, note: early)
        }
    }
    /// The mirror broke off while it was recording.
    var endedEarly = false

    private func finishedParts(_ files: [URL], turned: Bool, note early: String?) {
        list.refreshIfVisible()
        let note = files.compactMap { notes.removeValue(forKey: $0) }.first
        state?.lastCapture = files.first
        guard let first = files.first, !isQuitting else { return }
        let words = turned ? "Saved as \(files.count) videos: the phone was turned or its picture changed in between, so they don’t fit into one."
            : "Saved as \(files.count) videos, because they couldn’t be put together to one. One of them may not play."
        card.show(.file(first, .recording), note: [early, note, words].compactMap { $0 }.joined(separator: " "))
    }

    /// A video that was cut off has no table of contents and doesn't play. Better to hear that now than later.
    func check(_ file: URL, kind: CaptureKind) {
        guard !isQuitting else { return }
        Task {
            guard await !VideoJoiner.isComplete(file), FileManager.default.fileExists(atPath: file.path) else { return }
            card.show(.file(file, kind), note: "This recording wasn’t finished properly and may not play.")
        }
    }

    // MARK: The clipboard

    private func copy(_ text: String) {
        let pasteboard = world.pasteboard()
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func copy(_ item: CaptureCard.Item) {
        switch item {
        case .file(let url, let kind): CaptureClipboard.write([url], kinds: [kind], to: world.pasteboard())
        case .picture(let png):        CaptureClipboard.write(png: png, to: world.pasteboard())
        }
    }

    /// A picture that was only on the clipboard becomes a file after all.
    @discardableResult
    func save(_ png: Data) -> URL? {
        guard let place = newFile(.screenshot) else {
            state?.show(FriendlyError(title: "Couldn’t find your Desktop folder.", advice: "Nothing was saved."))
            return nil
        }
        do {
            try png.write(to: place.url, options: .withoutOverwriting)
            finished(place.url, kind: .screenshot)
            return place.url
        } catch {
            state?.show(AppState.couldNotSave(errno: (error as NSError).code == NSFileWriteNoPermissionError ? EACCES : EIO,
                                              details: error.localizedDescription))
            return nil
        }
    }

    // MARK: A screenshot

    /// Returns nil when it worked.
    func takeScreenshot(adb: ADB, serial: String, toClipboard: Bool) async -> FriendlyError? {
        if toClipboard {
            switch await Self.still(adb: adb, serial: serial) {
            case .problem(let problem): return problem
            case .picture(let png):
                CaptureClipboard.write(png: png, to: world.pasteboard())
                if showsCard { card.show(.picture(png)) }
            }
        } else {
            guard let place = newFile(.screenshot) else {
                return FriendlyError(title: "Couldn’t find your Desktop folder.", advice: "Nothing was saved.")
            }
            if let problem = await AppState.saveScreenshot(adb: adb, serial: serial, to: place.url) {
                notes[place.url] = nil
                return problem
            }
            finished(place.url, kind: .screenshot)
        }
        world.playSound()
        return nil
    }

    // MARK: A still of the phone's screen, in memory

    enum Still {
        case picture(Data)
        case problem(FriendlyError)
    }

    /// The phone's screen as a PNG. adb needs a file to write into: it gets one that only this app can
    /// read and that has no name any more before the first byte arrives, so nothing can be left behind.
    static func still(adb: ADB, serial: String) async -> Still {
        guard let file = PrivateFile() else {
            return .problem(FriendlyError(title: "Couldn’t take a screenshot.", advice: "Your Mac’s disk may be full."))
        }
        let failure = await adb.screenshot(serial: serial, into: file.handle)
        let data = file.contents()
        if failure == nil, let picture = ADB.picture(in: data) { return .picture(picture) }
        return .problem(AppState.noPicture(failure: failure, start: data.prefix(300)))
    }
}

/// A file without a name: created in a private folder and unlinked at once. Its space is given back when it is closed.
final class PrivateFile {
    let handle: FileHandle

    init?() {
        var template = Array(FileManager.default.temporaryDirectory.appendingPathComponent("phone-mirror-XXXXXX").path.utf8CString)
        guard mkdtemp(&template) != nil else { return nil } // 0700
        let folder = String(cString: template), path = folder + "/still"
        let fd = open(path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        unlink(path)
        rmdir(folder)
        guard fd >= 0 else { return nil }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func contents() -> Data {
        try? handle.seek(toOffset: 0)
        return (try? handle.readToEnd()) ?? Data()
    }
}
