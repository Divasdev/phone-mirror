import CoreMediaIO
import SwiftUI
import Testing
@testable @preconcurrency import PhoneMirror

private let server = PhoneLink.Server(file: URL(fileURLWithPath: "/dev/null"), version: "5.0.1")

@MainActor
private final class PretendInstaller: WebcamInstaller {
    var onChange: (WebcamSetup) -> Void = { _ in }
    var asked: [String] = []
    var state = WebcamSetup.missing
    func look() { asked.append("look"); onChange(state) }
    func install() { asked.append("install"); onChange(.waitingForApproval) }
    func remove() { asked.append("remove"); onChange(.removing); onChange(.missing) }
}

private final class PretendOutput: WebcamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [CGSize] = [], isOpen = false, late = 0, last: CVPixelBuffer?
    var problem: WebcamProblem?
    var viewers: Int? = 1
    func open() async throws {
        if let problem { throw problem }
        lock.withLock { isOpen = true }
    }
    func send(_ picture: CVPixelBuffer) {
        lock.withLock {
            if !isOpen { late += 1 }
            sent.append(CGSize(width: CVPixelBufferGetWidth(picture), height: CVPixelBufferGetHeight(picture)))
            last = picture
        }
    }
    func close() { lock.withLock { isOpen = false } }
    var sizes: [CGSize] { lock.withLock { sent } }
    var open: Bool { lock.withLock { isOpen } }
    var afterClosing: Int { lock.withLock { late } }
    var picture: CVPixelBuffer? { lock.withLock { last } }
}

/// The phone's camera as a webcam, with a pretend phone and a pretend extension. Nothing is installed on the Mac.
@MainActor
private final class WebcamBench {
    let phone: FakePhone
    let files: CaptureBench
    let choices: CameraChoices
    let installer = PretendInstaller(), output = PretendOutput()
    let webcam: Webcam
    var links: [PhoneLink] = [], waits: [Bool] = [], rates: [Bool] = [], best = 30

    init() throws {
        phone = try FakePhone()
        files = try CaptureBench()
        try phone.set("link-video.bin", data: FakeVideo.stream(width: 1280, height: 720))
        choices = CameraChoices(defaults: files.defaults)
        webcam = Webcam(choices: choices, installer: installer, output: output)
    }

    func start() {
        webcam.start(.init(name: "Fake Phone", makeLink: { [unowned self] options in
            let link = PhoneLink(adb: phone.adb, serial: phone.serial, options: options, server: server)
            links.append(link)
            return link
        }, waitForPhone: { [unowned self] in waits.isEmpty ? false : waits.removeFirst() },
           rate: { [unowned self] front in rates.append(front); return min(best, choices.rate) }))
    }

    var options: String { (try? String(contentsOf: phone.root.appendingPathComponent("link-options.txt"), encoding: .utf8)) ?? "" }

    func breakOff() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        process.arguments = ["-f", phone.root.lastPathComponent]
        try? process.run()
        process.waitUntilExit()
    }

    func remove() {
        webcam.stop()
        files.remove()
        phone.remove()
    }
}

// MARK: Pictures

/// White in the top left quarter, black elsewhere.
private func marked(_ width: Int, _ height: Int) throws -> CVPixelBuffer {
    var made: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &made)
    let buffer = try #require(made)
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(buffer)
    for y in 0..<height { for x in 0..<width { for c in 0..<4 { bytes[y * row + x * 4 + c] = c == 3 || (x < width / 2 && y < height / 2) ? 255 : 0 } } }
    return buffer
}

/// The brightness at a place, given as parts of the width and height.
private func light(_ buffer: CVPixelBuffer, _ x: Double, _ y: Double) -> Int {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let bytes = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
    return Int(bytes[Int(y * Double(CVPixelBufferGetHeight(buffer))) * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) + Int(x * Double(CVPixelBufferGetWidth(buffer)))])
}

@Test func webcamPicturesAreTurnedAndFitted() throws {
    let converter = WebcamPicture(), size = CGSize(width: 1280, height: 720)
    // Where the white quarter ends up: left/right, top/bottom.
    let cases: [(WebcamPicture.Look, Bool, Bool)] = [
        (.init(), true, true), (.init(angle: 90), false, true), (.init(angle: 180), false, false), (.init(angle: 270), true, false),
        (.init(mirrored: true), false, true), (.init(angle: 90, mirrored: true), true, true), (.init(angle: 270, mirrored: true), false, false),
    ]
    for (look, isLeft, isTop) in cases {
        var look = look
        look.fills = false
        let result = try #require(converter.convert(marked(640, 360), look, to: size))
        #expect(CVPixelBufferGetWidth(result) == 1280 && CVPixelBufferGetHeight(result) == 720 && CVPixelBufferGetPixelFormatType(result) == WebcamFormat.pixels)
        let isUpright = look.angle % 180 != 0
        // Upright, the whole picture is 405 of 1280 wide, in the middle.
        let left = isUpright ? 0.42 : 0.25, right = isUpright ? 0.58 : 0.75
        for (x, onLeft) in [(left, true), (right, false)] {
            for (y, onTop) in [(0.25, true), (0.75, false)] {
                #expect((light(result, x, y) > 200) == (onLeft == isLeft && onTop == isTop), "\(look) \(x) \(y)")
            }
        }
        if isUpright { #expect(light(result, 0.1, 0.5) < 40 && light(result, 0.9, 0.5) < 40) }
    }
    // Filled, with the same converter as before (the switch works while the camera is on): no black beside an upright phone. The upper half is white on one side, up to the edge.
    let filled = try #require(converter.convert(marked(640, 360), .init(angle: 90), to: size))
    #expect(light(filled, 0.98, 0.1) > 200 && light(filled, 0.02, 0.1) < 40)
}

@Test func theCameraIsTurnedTheRightWay() {
    #expect(CameraPosition.upright.angle(front: false) == 90 && CameraPosition.upright.angle(front: true) == 270)
    #expect(CameraPosition.sideways.angle(front: true) == 0 && CameraPosition.otherSide.angle(front: false) == 180)
    let plain = CameraShot(facing: .back).arguments(alwaysOnTop: false)
    #expect(plain == ["--video-source=camera", "--camera-facing=back", "--max-size=1920", "--camera-ar=16:9", "--no-audio"]) // as before
    let file = URL(fileURLWithPath: "/tmp/x.mp4")
    let shot = CameraShot(facing: .front, recordTo: file, quality: .hd, rate: 60, position: .upright, mirrored: true).arguments(alwaysOnTop: false)
    #expect(shot.contains("--max-size=1280") && shot.contains("--camera-fps=60"))
    #expect(shot.contains("--display-orientation=flip90") && shot.contains("--record-orientation=270")) // the video isn't mirrored
    #expect(CameraShot(facing: .back, position: .otherSide).arguments(alwaysOnTop: false).contains("--display-orientation=180"))
}

private let cameraList = """
[server] INFO: List of cameras:
    --camera-id=0    (back, 4000x3000, fps={15, 24, 30, 60}, zoom-range=[1, 8])
        - 1920x1080
        - 1280x720
      High speed capture (--camera-high-speed):
        - 1280x720 (fps={120, 240})
    --camera-id=1    (front, 4608x3456, fps={15, 20, 24, 30})
        - 1920x1080
"""

@MainActor
@Test(.timeLimit(.minutes(1))) func sixtyPicturesOnlyWhereThePhoneCan() async throws {
    let cameras = PhoneCameras(cameraList)
    #expect(cameras.all.map(\.id) == ["0", "1"] && cameras.all.map(\.isFront) == [false, true])
    #expect(cameras.all[0].sizes == ["1920x1080", "1280x720"] && cameras.all[0].rates == [15, 24, 30, 60])
    #expect(cameras.allows(60, front: false) && !cameras.allows(60, front: true) && !cameras.allows(120, front: false))
    #expect(PhoneCameras("ERROR: nothing\n- 3x3\n--camera-id=").all.isEmpty)

    let bench = try WebcamBench()
    defer { bench.remove() }
    let scrcpy = bench.phone.root.appendingPathComponent("scrcpy")
    try "#!/bin/bash\necho x >> \"$(dirname \"$0\")/asked\"\ncat \"$(dirname \"$0\")/cameras.txt\"\n".write(to: scrcpy, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scrcpy.path)
    try bench.phone.set("cameras.txt", cameraList)
    func rate(_ front: Bool) async -> Int { await bench.choices.rate(front: front, serial: "FAKE123", scrcpy: scrcpy, adb: bench.phone.adb) }
    #expect(await rate(false) == 30 && !bench.phone.has("asked")) // 30 needs no question
    bench.choices.rate = 60
    #expect(await rate(false) == 60)
    #expect(await rate(true) == 30)
    #expect(try String(contentsOf: bench.phone.root.appendingPathComponent("asked"), encoding: .utf8) == "x\n") // asked once
    #expect(CameraChoices(defaults: bench.files.defaults).rate == 60)
}

// MARK: The state of things

@MainActor
@Test(.timeLimit(.minutes(2))) func theWebcamStartsChangesAndStops() async throws {
    let bench = try WebcamBench()
    defer { bench.remove() }
    let (webcam, output) = (bench.webcam, bench.output)
    var active: [Bool] = []
    webcam.onActive = { active.append(webcam.isOn) }
    bench.start()
    #expect(!webcam.isOn) // not before the extension is there
    webcam.checkSetup()
    #expect(webcam.setup == .missing)
    webcam.install()
    #expect(webcam.setup == .waitingForApproval)
    bench.installer.state = .ready
    webcam.checkSetup()

    bench.start()
    #expect(webcam.isOn && webcam.phase == .connecting)
    #expect(await eventually { webcam.phase == .live && output.sizes.count == 5 && webcam.viewers == 1 })
    #expect(Set(output.sizes.map(\.width)) == [1920]) // Full HD, whatever the phone sends
    #expect(bench.options.contains("video_source=camera") && bench.options.contains("camera_facing=front") && bench.options.contains("camera_fps=30")
            && bench.options.contains("max_size=1920") && bench.options.contains("control=false") && bench.options.contains("audio=false"))

    // Turning and mirroring happen here, without a new connection. The other camera needs one.
    bench.choices.mirrored = true
    bench.choices.position = .upright
    #expect(bench.links.count == 1)
    bench.choices.usesFront = false
    bench.choices.quality = .hd
    #expect(await eventually { webcam.phase == .live && output.sizes.last == CGSize(width: 1280, height: 720) })
    #expect(!bench.links[0].isOpen && bench.options.contains("camera_facing=back") && bench.options.contains("max_size=1280"))
    // 60 isn't possible: said once, and no going round in circles.
    let count = bench.links.count
    bench.choices.rate = 60
    #expect(await eventually { webcam.note != nil && webcam.phase == .live })
    #expect(bench.links.count == count + 1)
    bench.choices.fills = false
    #expect(bench.links.count == count + 1)

    // Off: at once, and nothing more goes out.
    webcam.stop()
    #expect(!webcam.isOn && !output.open && webcam.viewers == nil && bench.links.allSatisfy { !$0.isOpen })
    let sent = output.sizes.count
    try await Task.sleep(for: .milliseconds(300))
    #expect(output.sizes.count == sent && output.afterClosing == 0)
    #expect(active == [true, false])

    // Taken off this Mac: from every state, and the camera goes off with it.
    bench.start()
    webcam.remove()
    #expect(!webcam.isOn && webcam.setup == .missing && bench.installer.asked.last == "remove")
}

@MainActor
@Test(.timeLimit(.minutes(2))) func theWebcamSurvivesAnInterruption() async throws {
    let bench = try WebcamBench()
    defer { bench.remove() }
    let webcam = bench.webcam
    bench.installer.state = .ready
    webcam.checkSetup()
    bench.waits = [true]
    bench.start()
    #expect(await eventually { webcam.phase == .live && bench.output.sizes.count == 5 })
    bench.breakOff()
    #expect(await eventually { bench.links.count == 2 && webcam.phase == .live && bench.output.sizes.count == 10 })
    #expect(bench.output.open) // the video app keeps its camera the whole time
    bench.breakOff()
    #expect(await eventually { if case .lost = webcam.phase { true } else { false } })
    #expect(webcam.isOn)
    webcam.tryAgain()
    #expect(await eventually { webcam.phase == .live })
    webcam.stop()

    // A phone that can't: told right away, with the reason.
    try bench.phone.set("link-refuses", "")
    let before = bench.links.count
    bench.start()
    #expect(await eventually { if case .lost = webcam.phase { true } else { false } })
    #expect(bench.links.count == before + 1)
    webcam.stop()
    #expect(WebcamView.advice(.lost("ERROR: Camera mirroring is not supported before Android 12")).contains("Android 12"))

    // macOS doesn't open the camera: nothing is started on the phone.
    bench.output.problem = WebcamProblem(words: "No.")
    bench.start()
    #expect(await eventually { !webcam.isOn && webcam.note == "No." })
    #expect(bench.links.count == before + 1)
}

// MARK: The extension

@Test func onlyASignedBuildOffersTheWebcam() async throws {
    let bench = try FakePhone()
    defer { bench.remove() }
    typealias Signature = WebcamBuild.Signature
    let app = Signature(id: WebcamFormat.appID, team: "ABCDE12345", mayInstallExtensions: true)
    let camera = Signature(id: WebcamFormat.extensionID, team: "ABCDE12345", mayInstallExtensions: false)
    #expect(WebcamBuild.allows(app: app, camera: camera))
    for (app, camera) in [(Signature(id: app.id, team: nil, mayInstallExtensions: true), Signature(id: camera.id, team: nil, mayInstallExtensions: false)), // ad-hoc
                          (Signature(id: app.id, team: app.team, mayInstallExtensions: false), camera),
                          (app, Signature(id: camera.id, team: "ZZZZZ99999", mayInstallExtensions: false)),
                          (app, Signature(id: "com.example", team: camera.team, mayInstallExtensions: false))] {
        #expect(!WebcamBuild.allows(app: app, camera: camera))
    }
    #expect(!WebcamBuild.isPossible && !WebcamBuild.check(bench.root))
    await MainActor.run {
        let suite = "phonemirror-tests-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults, tools: (bench.adb, URL(fileURLWithPath: "/usr/bin/false")))
        #expect(!state.capture.tools(for: state).contains { $0.id == .webcam })
        state.capture.showWebcam(state) // does nothing
        state.capture.webcam.checkSetup() // asks macOS nothing in a build like this one
        #expect(state.capture.webcam.setup == .unavailable)
        state.capture.webcam.install()
        #expect(state.capture.webcam.setup == .unavailable)
        state.capture.offersWebcam = true
        #expect(state.capture.tools(for: state).contains { $0.id == .webcam })
    }
}

@Test func theExtensionsStateInWords() {
    typealias Found = (version: String, isEnabled: Bool, isWaiting: Bool, isLeaving: Bool)
    func setup(_ found: [Found]) -> (setup: WebcamSetup, needsUpdate: Bool) { SystemExtensionInstaller.setup(found, ours: "19") }
    #expect(setup([]) == (.missing, false))
    #expect(setup([("19", true, false, false)]) == (.ready, false))
    #expect(setup([("18", true, false, false)]) == (.ready, true))
    #expect(setup([("19", false, true, false)]) == (.waitingForApproval, false))
    #expect(setup([("19", false, false, true)]) == (.restartNeeded, false))
    #expect(setup([("18", false, false, true), ("19", true, false, false)]) == (.ready, false))
}

/// Compiles the real extension and looks at what comes out. It isn't installed or loaded.
@Test(.timeLimit(.minutes(4))) func theExtensionCompilesIntoTheRightBundle() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-camera-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = root.appendingPathComponent("Scripts/build_camera_extension.sh")
    let result = await ProcessRunner.run(script, ["--check", folder.path], environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"], timeout: 200)
    try #require(result.succeeded, "\(result.combinedOutput)")
    let bundle = folder.appendingPathComponent("\(WebcamFormat.extensionID).systemextension")
    let info = try #require(NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")) as? [String: Any])
    #expect(info["CFBundleIdentifier"] as? String == WebcamFormat.extensionID && WebcamFormat.extensionID.hasPrefix(WebcamFormat.appID + "."))
    #expect(info["CFBundlePackageType"] as? String == "SYSX" && (info["NSSystemExtensionUsageDescription"] as? String)?.isEmpty == false)
    let executable = try #require(info["CFBundleExecutable"] as? String)
    #expect(FileManager.default.isExecutableFile(atPath: bundle.appendingPathComponent("Contents/MacOS/\(executable)").path))
    let app = try #require(NSDictionary(contentsOf: root.appendingPathComponent("Resources/Info.plist")) as? [String: Any])
    #expect(info["CFBundleVersion"] as? String == app["CFBundleVersion"] as? String)
    // macOS only starts it when the name of its service begins with its app group.
    let service = try #require((info["CMIOExtension"] as? [String: Any])?["CMIOExtensionMachServiceName"] as? String)
    var code: SecStaticCode?, found: CFDictionary?
    SecStaticCodeCreateWithPath(bundle as CFURL, [], &code)
    SecCodeCopySigningInformation(try #require(code), SecCSFlags(rawValue: kSecCSSigningInformation), &found)
    let rights = try #require((found as? [String: Any])?[kSecCodeInfoEntitlementsDict as String] as? [String: Any])
    #expect(rights["com.apple.security.app-sandbox"] as? Bool == true && rights["com.apple.security.network.client"] == nil)
    #expect((rights["com.apple.security.application-groups"] as? [String])?.first.map { service.hasPrefix($0 + ".") } == true)
    #expect(app["NSCameraUsageDescription"] == nil) // the normal build asks for nothing

    // Without a real identity nothing is put into an app.
    let refused = await ProcessRunner.run(script, ["--into", folder.path], environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"], timeout: 20)
    #expect(!refused.succeeded && refused.combinedOutput.contains("Developer ID"))
}

@Test func theCameraIsDescribedTheWayAppsExpect() throws {
    let device = WebcamDevice()
    #expect(device.device.localizedName == "Phone Mirror Camera" && device.device.deviceID == WebcamFormat.device)
    #expect(device.device.streams.map(\.direction) == [.source, .sink])
    #expect(device.source.formats.count == 2 && device.source.formats.allSatisfy { $0.validFrameDurations?.count == 2 })
    let about = try device.deviceProperties(forProperties: device.availableProperties)
    #expect(about.model == "Phone Mirror Camera")
    #expect(about.propertiesDictionary[WebcamDevice.viewers]?.value as? String == "0")
    #expect(WebcamFormat.viewers.dropFirst(4).prefix(4).utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } == WebcamFormat.viewersCode)
    // A format that doesn't exist is ignored.
    device.source.set(format: 7)
    #expect(try device.source.streamProperties(forProperties: [.streamActiveFormatIndex]).activeFormatIndex == 0)
    device.source.set(format: 1)
    #expect(try device.source.streamProperties(forProperties: [.streamActiveFormatIndex]).activeFormatIndex == 1)
    #expect(WebcamSink.isPhoneMirror("in.phonemirror.app") && !WebcamSink.isPhoneMirror("us.zoom.xos") && !WebcamSink.isPhoneMirror(nil))
    #expect(WebcamFeed.find() == nil) // it isn't installed on the Mac that runs the tests
}

private extension WebcamSource {
    func set(format: Int) {
        let new = CMIOExtensionStreamProperties(dictionary: [:])
        new.activeFormatIndex = format
        try? setStreamProperties(new)
    }
}

@Test(.timeLimit(.minutes(1))) func withoutPicturesTheStillIsShown() async throws {
    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [(width: Int, light: Int)] = []
        func add(_ sample: CMSampleBuffer) {
            guard let image = CMSampleBufferGetImageBuffer(sample) else { return }
            let entry = (CVPixelBufferGetWidth(image), light(image, 0.05, 0.05))
            lock.withLock { all.append(entry) }
        }
        func take() -> [(width: Int, light: Int)] { lock.withLock { defer { all = [] }; return all } }
    }
    let seen = Seen(), relay = WebcamRelay { seen.add($0) }
    let bright = try #require(WebcamPicture().convert(marked(640, 360), .init(), to: CGSize(width: 1920, height: 1080)))
    func phoneSends() { relay.take(WebcamFormat.sample(bright)!) }

    phoneSends()
    try await Task.sleep(for: .milliseconds(100))
    #expect(seen.take().isEmpty) // nobody is watching
    relay.end()
    relay.start()
    try await Task.sleep(for: .milliseconds(400))
    let still = seen.take()
    #expect(still.count >= 3 && still.allSatisfy { $0.width == 1280 && $0.light < 60 })

    // The phone's pictures, in the size the video app asked for, and no still in between.
    relay.use(size: CGSize(width: 1920, height: 1080), rate: 30)
    for _ in 0..<8 {
        phoneSends()
        try await Task.sleep(for: .milliseconds(40))
    }
    let pictures = seen.take().drop { $0.light < 200 }
    #expect(pictures.count >= 4 && pictures.allSatisfy { $0.width == 1920 && $0.light > 200 })

    // Switched off in Phone Mirror: the old picture is gone at once.
    relay.end()
    try await Task.sleep(for: .milliseconds(300))
    #expect(seen.take().suffix(3).allSatisfy { $0.light < 60 })
    relay.stop()
    try await Task.sleep(for: .milliseconds(100))
    _ = seen.take()
    try await Task.sleep(for: .milliseconds(200))
    #expect(seen.take().isEmpty)
}

// MARK: To look at

@MainActor
@Test(.timeLimit(.minutes(4))) func pictureOfTheWebcam() async throws {
    guard let folder = CapturePicture.folder else { return }
    let bench = try WebcamBench()
    defer { bench.remove() }
    let webcam = bench.webcam
    func save(_ name: String) async throws {
        try await CapturePicture.save(WebcamView(webcam: webcam, choices: bench.choices, start: {}), "webcam-" + name, title: "Phone Webcam")
    }
    bench.installer.state = .unavailable
    webcam.checkSetup()
    try await save("unavailable")
    bench.installer.state = .missing
    webcam.checkSetup()
    try await save("add")
    webcam.install()
    try await save("allow")
    bench.installer.state = .failed("The rules on this Mac don’t allow new cameras. Ask whoever manages it.")
    webcam.checkSetup()
    try await save("failed")
    bench.installer.state = .ready
    webcam.checkSetup()
    try await save("off")
    bench.start()
    #expect(await eventually { webcam.phase == .live && webcam.viewers == 1 })
    try await save("on")
    bench.breakOff()
    #expect(await eventually { if case .lost = webcam.phase { true } else { false } })
    try await save("lost")
    let still = try #require(WebcamRelay.draw(WebcamFormat.sizes[0]))
    let image = NSImage(size: NSSize(width: 1280, height: 720))
    image.addRepresentation(NSCIImageRep(ciImage: CIImage(cvPixelBuffer: still)))
    try NSBitmapImageRep(data: #require(image.tiffRepresentation))?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("webcam-still.png"))
}
