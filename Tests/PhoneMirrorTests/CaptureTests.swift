import AppKit
import AVFoundation
import Testing
@testable import PhoneMirror

/// Real little videos, like the ones scrcpy writes (H.264 and AAC in an mp4).
enum TestVideo {
    /// - soundFrom, soundSeconds: a phone's sound seldom begins and ends together with the pictures.
    static func make(_ file: URL, width: Int = 320, height: Int = 640, seconds: Double = 1, shade: Int = 0, sound: Bool = false,
                     soundFrom: Double = 0, soundSeconds: Double? = nil) async throws {
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false, AVVideoAverageBitRateKey: 400_000]])
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        writer.add(video)
        var audio: AVAssetWriterInput?
        if sound {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
            writer.add(input)
            audio = input
        }
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        // The sound first: a writer that waits for sound takes no more pictures, and this would wait for ever.
        if let audio {
            var description = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2, mFramesPerPacket: 1,
                mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
            var format: CMAudioFormatDescription?
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                           magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
            let count = Int((soundSeconds ?? seconds) * 48_000), size = count * 2
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil,
                                               offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            let tone = (0..<count).map { Int16(8000 * sin(Double($0 + shade * 100) * 2 * .pi * 440 / 48_000)) }
            _ = tone.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: size) }
            var sample: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!,
                sampleCount: count, presentationTimeStamp: CMTime(seconds: soundFrom, preferredTimescale: 48_000), packetDescriptions: nil, sampleBufferOut: &sample)
            while !audio.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            #expect(audio.append(try #require(sample)))
            audio.markAsFinished()
        }
        let frames = Int(seconds * 30)
        for index in 0..<frames {
            while !video.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &made)
            let buffer = try #require(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            let bytes = CVPixelBufferGetDataSize(buffer), base = try #require(CVPixelBufferGetBaseAddress(buffer))
            memset(base, Int32((shade + index * 5) % 256), bytes)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30)))
        }
        video.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    static func seconds(_ file: URL) async throws -> Double { try await AVURLAsset(url: file).load(.duration).seconds }

    /// What scrcpy 5.0.1 writes when the phone is turned while it records (recorder.c, packet_merger.c): one track with the
    /// first size, and every later size only in front of the first picture that has it.
    static func turned(_ parts: [URL], into file: URL, sound: URL? = nil) async throws {
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let assets = parts.map { AVURLAsset(url: $0) } // a track doesn't keep its file
        let tracks = try await assets.asyncMap { try #require(try await $0.loadTracks(withMediaType: .video).first) }
        let formats = try await tracks.asyncMap { try #require(try await $0.load(.formatDescriptions).first) }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: formats[0])
        writer.add(video)
        var audio: (AVAssetWriterInput, [CMSampleBuffer])?
        let soundAsset = sound.map { AVURLAsset(url: $0) }
        if let soundAsset, let track = try await soundAsset.loadTracks(withMediaType: .audio).first {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: try await track.load(.formatDescriptions).first)
            writer.add(input)
            audio = (input, try samples(track, of: soundAsset))
        }
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for sample in audio?.1 ?? [] {
            while audio?.0.isReadyForMoreMediaData == false { try await Task.sleep(for: .milliseconds(2)) }
            #expect(audio?.0.append(sample) == true)
        }
        audio?.0.markAsFinished()
        var offset = CMTime.zero
        for (asset, (track, format)) in zip(assets, zip(tracks, formats)) {
            for (index, sample) in try samples(track, of: asset).enumerated() {
                let block = try #require(CMSampleBufferGetDataBuffer(sample))
                var bytes = Data(count: CMBlockBufferGetDataLength(block))
                _ = bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
                if index == 0 {
                    var front = Data()
                    for set in 0..<2 {
                        var start: UnsafePointer<UInt8>?, size = 0
                        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: set, parameterSetPointerOut: &start, parameterSetSizeOut: &size,
                                                                           parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                        front += withUnsafeBytes(of: UInt32(size).bigEndian) { Data($0) } + Data(bytes: try #require(start), count: size)
                    }
                    bytes = front + bytes
                }
                var copy: CMBlockBuffer?, made: CMSampleBuffer?, timing = CMSampleTimingInfo(), size = bytes.count
                CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                   dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &copy)
                _ = bytes.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: copy!, offsetIntoDestination: 0, dataLength: size) }
                CMSampleBufferGetSampleTimingInfo(sample, at: 0, timingInfoOut: &timing)
                timing.presentationTimeStamp = timing.presentationTimeStamp + offset
                timing.decodeTimeStamp = .invalid
                CMSampleBufferCreateReady(allocator: nil, dataBuffer: copy, formatDescription: formats[0], sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                          sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &made)
                if index > 0, let list = CMSampleBufferGetSampleAttachmentsArray(try #require(made), createIfNecessary: true) as? [NSMutableDictionary] {
                    list.first?[kCMSampleAttachmentKey_NotSync] = true
                }
                while !video.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                #expect(video.append(try #require(made)))
            }
            offset = offset + (try await track.load(.timeRange)).duration
        }
        video.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    private static func samples(_ track: AVAssetTrack, of asset: AVAsset) throws -> [CMSampleBuffer] {
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        #expect(reader.startReading())
        var all: [CMSampleBuffer] = []
        while let sample = output.copyNextSampleBuffer() { if CMSampleBufferGetNumSamples(sample) > 0 { all.append(sample) } }
        return all
    }

    /// Plays the file through: the sizes of its pictures, and how many there are. Throws when a player would get stuck.
    static func watch(_ file: URL) async throws -> (sizes: Set<String>, count: Int) {
        let asset = AVURLAsset(url: file), track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        #expect(reader.startReading())
        var sizes: Set<String> = [], count = 0
        while let sample = output.copyNextSampleBuffer() {
            guard let picture = CMSampleBufferGetImageBuffer(sample) else { continue }
            sizes.insert("\(CVPixelBufferGetWidth(picture))x\(CVPixelBufferGetHeight(picture))")
            count += 1
        }
        if reader.status != .completed { throw reader.error ?? VideoJoiner.Problem.unreadable }
        return (sizes, count)
    }
}

extension Array {
    func asyncMap<Result>(_ change: (Element) async throws -> Result) async rethrows -> [Result] {
        var all: [Result] = []
        for element in self { all.append(try await change(element)) }
        return all
    }
}

/// A private folder that plays the Desktop and Movies, a clipboard of its own, no sounds and no windows.
@MainActor
struct CaptureBench {
    let root: URL
    let defaults: UserDefaults
    let pasteboard = NSPasteboard(name: .init("phonemirror-test-\(UUID().uuidString)"))
    private let suite = "capture-tests-\(UUID().uuidString)"

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-captures-\(UUID().uuidString)")
        for name in ["Desktop", "Movies"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: "showToolbar")
        defaults.set(2, forKey: "settingsVersion")
        defaults.set("best", forKey: "preset")
    }

    var desktop: URL { root.appendingPathComponent("Desktop") }
    var movies: URL { root.appendingPathComponent("Movies") }

    var world: CaptureWorld {
        let desktop = desktop, movies = movies, pasteboard = pasteboard
        return CaptureWorld(desktop: { desktop }, movies: { movies }, pasteboard: { pasteboard }, playSound: {}, showsWindows: false)
    }

    func tools() -> CaptureTools {
        let tools = CaptureTools(defaults: defaults)
        tools.world = world
        return tools
    }

    func files(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
        pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: root)
    }
}

func eventually(_ seconds: Double = 20, _ condition: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}

/// A picture as a phone would send it.
func phonePicture(width: Int = 108, height: Int = 240, color: NSColor = .systemTeal) throws -> Data {
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    color.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    NSGraphicsContext.restoreGraphicsState()
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

// MARK: - Joining the parts of a recording

@Test(.timeLimit(.minutes(2))) func partsBecomeOneVideo() async throws {
    let folder = try FakePhone()
    defer { folder.remove() }
    func file(_ name: String) -> URL { folder.root.appendingPathComponent(name) }
    try await TestVideo.make(file("a.mp4"), seconds: 1, shade: 0, sound: true)
    try await TestVideo.make(file("b.mp4"), seconds: 1.5, shade: 90, sound: true)
    try await TestVideo.make(file("silent.mp4"), seconds: 0.8, shade: 40)
    try await TestVideo.make(file("wide.mp4"), width: 640, height: 320, seconds: 0.5)
    let before = try Data(contentsOf: file("a.mp4"))

    try await VideoJoiner.join([file("a.mp4"), file("b.mp4")], into: file("ab.mp4"))
    #expect(abs(try await TestVideo.seconds(file("ab.mp4")) - 2.5) < 0.1)
    #expect(await VideoJoiner.isComplete(file("ab.mp4")))
    #expect(try Data(contentsOf: file("a.mp4")) == before) // the parts aren't touched

    try await VideoJoiner.join([file("silent.mp4"), file("a.mp4"), file("silent.mp4")], into: file("mixed.mp4"))
    #expect(abs(try await TestVideo.seconds(file("mixed.mp4")) - 2.6) < 0.1)

    // A phone that was turned gives another picture size: no guessing, the parts stay as they are.
    await #expect(throws: VideoJoiner.Problem.differentPictures) {
        try await VideoJoiner.join([file("a.mp4"), file("wide.mp4")], into: file("no.mp4"))
    }
    try before.prefix(before.count / 2).write(to: file("broken.mp4"))
    await #expect(throws: VideoJoiner.Problem.unreadable) {
        try await VideoJoiner.join([file("a.mp4"), file("broken.mp4")], into: file("no.mp4"))
    }
    #expect(!FileManager.default.fileExists(atPath: file("no.mp4").path))
    #expect(await !VideoJoiner.isComplete(file("broken.mp4")))
    // Never over something that is there already.
    await #expect(throws: VideoJoiner.Problem.self) {
        try await VideoJoiner.join([file("a.mp4"), file("b.mp4")], into: file("silent.mp4"))
    }
    #expect(FileManager.default.fileExists(atPath: file("silent.mp4").path))
}

/// The phone's sound begins a moment after the first picture (or before it), and a screen that stands still sends no
/// pictures while the sound goes on. Such parts are the normal case, and they must fit together too.
@Test(.timeLimit(.minutes(2))) func partsWhoseSoundDoesntMatchTheirPicturesFitToo() async throws {
    let folder = try FakePhone()
    defer { folder.remove() }
    func file(_ name: String) -> URL { folder.root.appendingPathComponent(name) }
    try await TestVideo.make(file("late.mp4"), seconds: 1.5, sound: true, soundFrom: 0.4, soundSeconds: 1)
    try await TestVideo.make(file("still.mp4"), seconds: 0.5, shade: 60, sound: true, soundSeconds: 2)
    try await TestVideo.make(file("silent.mp4"), seconds: 0.5, shade: 120)
    for (index, names) in [["late", "still", "late"], ["still", "still"], ["still", "silent", "late"], ["late", "late", "late"]].enumerated() {
        let whole = file("whole\(index).mp4")
        try await VideoJoiner.join(names.map { file($0 + ".mp4") }, into: whole)
        let track = try #require(try await AVURLAsset(url: whole).loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.segments).allSatisfy { !$0.isEmpty }, "\(names)") // the last picture stands, nothing turns black
        let wanted = names.reduce(0) { $0 + ($1 == "still" ? 2 : $1 == "late" ? 1.5 : 0.5) }
        #expect(abs(try await TestVideo.seconds(whole) - wanted) < 0.2, "\(names)")
        #expect(try await TestVideo.watch(whole).count == names.reduce(0) { $0 + ($1 == "late" ? 45 : 15) })
    }
}

/// The phone is turned while it records: scrcpy goes on in the same file, and a player would show a picture that stands still.
@MainActor
@Test(.timeLimit(.minutes(2))) func aTurnedPhoneBecomesVideosThatPlay() async throws {
    let bench = try CaptureBench()
    defer { bench.remove() }
    func file(_ name: String) -> URL { bench.movies.appendingPathComponent(name) }
    func raw(_ name: String) -> URL { bench.desktop.appendingPathComponent(name) }
    try await TestVideo.make(raw("tall.mp4"), seconds: 1, sound: true)
    try await TestVideo.make(raw("wide.mp4"), width: 640, height: 320, seconds: 1, shade: 50)
    try await TestVideo.make(raw("sound.mp4"), seconds: 3, sound: true)
    try await TestVideo.turned([raw("tall.mp4"), raw("wide.mp4"), raw("tall.mp4")], into: file("a.mp4"), sound: raw("sound.mp4"))
    try FileManager.default.copyItem(at: raw("tall.mp4"), to: file("a (2).mp4")) // a name that is taken
    let taken = try Data(contentsOf: file("a (2).mp4"))

    let tools = bench.tools()
    tools.recording.partEnded(file("a.mp4"))
    tools.recording.finish()
    #expect(await eventually { !tools.recording.isJoining })
    #expect(bench.files(bench.movies) == ["a (2).mp4", "a (3).mp4", "a (4).mp4", "a.mp4"]) // and nothing hidden
    #expect(try Data(contentsOf: file("a (2).mp4")) == taken)
    for (name, size) in [("a.mp4", "320x640"), ("a (3).mp4", "640x320"), ("a (4).mp4", "320x640")] {
        let seen = try await TestVideo.watch(file(name))
        #expect(seen.sizes == [size] && seen.count == 30, "\(name)")
        #expect(abs(try await TestVideo.seconds(file(name)) - 1) < 0.1, "\(name)")
        let sound = try #require(try await AVURLAsset(url: file(name)).loadTracks(withMediaType: .audio).first)
        #expect(abs(try await sound.load(.timeRange).duration.seconds - 1) < 0.1, "\(name)")
    }
    #expect(tools.store.items.count == 3 && tools.card.note?.contains("3 videos: the phone was turned") == true)

    // A phone that wasn't turned: the very same file. One that was, and a damaged one, when the app quits: nothing is lost.
    let same = try Data(contentsOf: raw("tall.mp4"))
    #expect(await VideoSplitter.separate(raw("tall.mp4"), scratch: raw(".x.mp4")) == [raw("tall.mp4")])
    #expect(try Data(contentsOf: raw("tall.mp4")) == same)
    try same.prefix(same.count / 2).write(to: raw("half.mp4"))
    #expect(await VideoSplitter.separate(raw("half.mp4"), scratch: raw(".x.mp4")) == [raw("half.mp4")])
    try await TestVideo.turned([raw("tall.mp4"), raw("wide.mp4")], into: file("b.mp4"))
    tools.recording.partEnded(file("b.mp4"))
    tools.recording.finishForQuit(atMost: 0)
    #expect(FileManager.default.fileExists(atPath: file("b.mp4").path) && bench.files(bench.movies).allSatisfy { !$0.hasPrefix(".") })

    // Parts that can't be joined for another reason: the card doesn't blame a phone that was never turned.
    tools.recording.partEnded(raw("tall.mp4"))
    tools.recording.partEnded(raw("half.mp4"))
    tools.recording.finish()
    #expect(await eventually { tools.card.note?.contains("2 videos") == true })
    #expect(tools.card.note?.contains("turned") == false && tools.card.note?.contains("may not play") == true)
}

@MainActor
@Test(.timeLimit(.minutes(2))) func aPausedRecordingIsOneFileInTheEnd() async throws {
    let bench = try CaptureBench()
    defer { bench.remove() }
    let one = bench.movies.appendingPathComponent("Phone Recording 1.mp4"), two = bench.movies.appendingPathComponent("Phone Recording 2.mp4")
    try await TestVideo.make(one, seconds: 1)
    try await TestVideo.make(two, seconds: 1, shade: 100)
    let empty = bench.movies.appendingPathComponent("Phone Recording 3.mp4")
    try Data().write(to: empty)

    var time = Date(timeIntervalSince1970: 1_000_000), outcome: PhoneRecording.Outcome?
    let recording = PhoneRecording(now: { time })
    recording.onDone = { outcome = $0 }
    #expect(recording.isIdle)
    recording.began()
    #expect(recording.startedAt == time && recording.clock.seconds == 0)
    time += 65
    recording.pause()
    recording.partEnded(one)
    #expect(recording.isPaused && recording.startedAt == nil && recording.clock.seconds == 65 && !recording.clock.isRunning)
    time += 600 // a pause doesn't count
    recording.resume()
    recording.began()
    time += 5
    recording.clock.update()
    #expect(recording.clock.seconds == 70)
    recording.partEnded(two)
    recording.partEnded(empty) // a part without a single picture
    recording.finish()
    #expect(recording.isJoining && recording.clock.seconds == nil)
    #expect(await eventually { outcome != nil })
    #expect(outcome == .video(one) && recording.isIdle)
    #expect(bench.files(bench.movies) == ["Phone Recording 1.mp4"])
    #expect(abs(try await TestVideo.seconds(one) - 2) < 0.1)
}

@MainActor
@Test(.timeLimit(.minutes(2))) func partsThatDontFitStayAsTheyAre() async throws {
    let bench = try CaptureBench()
    defer { bench.remove() }
    let tall = bench.movies.appendingPathComponent("tall.mp4"), wide = bench.movies.appendingPathComponent("wide.mp4")
    try await TestVideo.make(tall, seconds: 0.5)
    try await TestVideo.make(wide, width: 640, height: 320, seconds: 0.5)
    let tools = bench.tools()
    tools.recording.partEnded(tall)
    tools.recording.partEnded(wide)
    tools.recording.finish()
    #expect(tools.isBusy) // an update has to wait
    #expect(await eventually { !tools.recording.isJoining })
    #expect(bench.files(bench.movies) == ["tall.mp4", "wide.mp4"])
    #expect(tools.store.items.count == 2)
    #expect(tools.card.note?.contains("2 videos") == true)

    // Quitting waits for the joining, and gives the main thread back in time.
    let more = bench.movies.appendingPathComponent("more.mp4")
    try await TestVideo.make(more, seconds: 0.5, shade: 9)
    tools.recording.partEnded(tall)
    tools.recording.partEnded(more)
    tools.recording.finishForQuit(atMost: 20)
    #expect(tools.recording.isIdle && bench.files(bench.movies) == ["tall.mp4", "wide.mp4"])
    #expect(abs(try await TestVideo.seconds(tall) - 1) < 0.1)

    // No time at all: the parts are kept, and nothing half-finished is left.
    try await TestVideo.make(more, seconds: 0.5, shade: 9)
    tools.recording.partEnded(tall)
    tools.recording.partEnded(more)
    tools.recording.finishForQuit(atMost: 0)
    #expect(bench.files(bench.movies).allSatisfy { !$0.hasPrefix(".") })
    #expect(await VideoJoiner.isComplete(tall))
}

@Test func recordingTimes() {
    #expect(RecordingClock.text(7) == "0:07")
    #expect(RecordingClock.text(754) == "12:34")
    #expect(RecordingClock.text(3723) == "1:02:03")
    #expect(PhoneRecording.hasBegun("INFO: Recording started to mp4 file: /x/y.mp4"))
    #expect(!PhoneRecording.hasBegun("INFO: Recording complete to mp4 file: /x/y.mp4"))
}

// MARK: - The mirror's recording, with a pretend scrcpy

/// Behaves like scrcpy as far as recording goes: says that it records, and writes the file when it is told to stop.
private func pretendScrcpy(in phone: FakePhone) throws -> URL {
    let script = phone.root.appendingPathComponent("scrcpy")
    try #"""
    #!/usr/bin/python3
    import os, shutil, signal, sys
    here = os.path.dirname(os.path.abspath(__file__))
    args = sys.argv[1:]
    with open(os.path.join(here, "scrcpy-calls.txt"), "a") as log:
        log.write("\n".join(args) + "\n--\n")
    if "--list-encoders" in args:
        sys.exit(0)
    target = next((a[len("--record="):] for a in args if a.startswith("--record=")), None)
    def stop(*_):
        if target:
            number = len([n for n in os.listdir(here) if n.startswith("used-")])
            open(os.path.join(here, "used-%d" % number), "w").close()
            shutil.copy(os.path.join(here, "part%d.mp4" % number), target)
        os._exit(0)
    signal.signal(signal.SIGINT, stop)
    signal.signal(signal.SIGUSR1, lambda *_: (shutil.copy(os.path.join(here, "part0.mp4"), target), os._exit(2)))
    def full(*_):
        with open(target, "wb") as cut:
            cut.write(b"\0" * 5000)
        print("ERROR: Recording failed to " + target, flush=True)
        os._exit(1)
    signal.signal(signal.SIGUSR2, full)
    if target:
        open(target, "x").close()
        print("INFO: Recording started to mp4 file: " + target)
    print("ready", flush=True)
    while True:
        signal.pause()
    """#.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return script
}

@MainActor
@Test(.timeLimit(.minutes(3))) func recordingSurvivesPausesAndSettings() async throws {
    let bench = try CaptureBench(), phone = try FakePhone()
    defer { bench.remove(); phone.remove() }
    try await TestVideo.make(phone.root.appendingPathComponent("part0.mp4"), seconds: 1)
    try await TestVideo.make(phone.root.appendingPathComponent("part1.mp4"), seconds: 1, shade: 100)
    let state = AppState(defaults: bench.defaults, tools: (phone.adb, try pretendScrcpy(in: phone)))
    state.presentError = { _ in } // no alert on anybody's screen
    state.capture.world = bench.world
    defer { state.scrcpy.stopAndWait() }

    state.startRecording()
    #expect(await eventually { state.recordingStartedAt != nil })
    #expect(state.isMirroring && state.recordingActive && state.canPauseRecording)
    let process = state.scrcpy.processID

    // Nothing that is switched now may restart the mirror: that would end the video.
    state.phoneScreen.server = PhoneLink.Server(file: URL(fileURLWithPath: "/dev/null"), version: "5.0.1")
    state.pocketMode = true
    state.alwaysOnTop = true
    state.preset = .smooth
    state.applyStreamChanges()
    state.startRecording()
    try await Task.sleep(for: .milliseconds(300))
    #expect(state.scrcpy.processID == process && state.isMirroring && !state.canChangeStream && !state.isFreeToUpdate)
    state.pocketMode = false
    state.alwaysOnTop = false

    state.pauseRecording()
    #expect(await eventually { state.isMirroring && (state.scrcpy.processID ?? process) != process && !state.isBusy })
    #expect(state.capture.recording.isPaused && state.recordingFile == nil && state.recordingWanted && !state.canChangeStream)
    state.resumeRecording()
    #expect(await eventually { state.recordingStartedAt != nil })
    state.stopRecording()
    #expect(await eventually { !state.recordingActive && state.isMirroring })
    let files = bench.files(bench.movies)
    #expect(files.count == 1 && files[0].hasPrefix("Phone Recording 20"))
    #expect(abs(try await TestVideo.seconds(bench.movies.appendingPathComponent(files[0])) - 2) < 0.1)
    #expect(state.lastCapture?.lastPathComponent == files[0])
    #expect(state.capture.store.items.map(\.kind) == [.recording])
    #expect(state.capture.card.title == "Recording Saved" && state.capture.card.note == nil)

    // Stopping during a pause doesn't start the mirror once more.
    try FileManager.default.removeItem(at: phone.root.appendingPathComponent("used-1"))
    state.startRecording()
    #expect(await eventually { state.recordingStartedAt != nil })
    state.pauseRecording()
    #expect(await eventually { state.isMirroring && state.recordingFile == nil && !state.isBusy })
    let paused = state.scrcpy.processID
    state.stopRecording()
    #expect(await eventually { !state.recordingActive })
    #expect(state.scrcpy.processID == paused && bench.files(bench.movies).count == 2)
}

/// scrcpy ends with 1 when the disk is full and with 2 when the phone is gone (scrcpy.c, main.c).
@MainActor
@Test(.timeLimit(.minutes(2))) func aFullDiskIsNotCalledALostConnection() async throws {
    let bench = try CaptureBench(), phone = try FakePhone()
    defer { bench.remove(); phone.remove() }
    let state = AppState(defaults: bench.defaults, tools: (phone.adb, try pretendScrcpy(in: phone)))
    state.presentError = { _ in } // no alert on anybody's screen
    state.capture.world = bench.world
    defer { state.scrcpy.stopAndWait() }
    state.startRecording()
    #expect(await eventually { state.recordingStartedAt != nil })
    kill(try #require(state.scrcpy.processID), SIGUSR2)
    #expect(await eventually { !state.recordingActive && !state.isMirroring && state.capture.card.note != nil })
    #expect(state.lastError?.title == "The recording stopped, and the mirror with it.")
    #expect(state.capture.card.note == "This recording wasn’t finished properly and may not play.")
}

@MainActor
@Test(.timeLimit(.minutes(2))) func aLostPhoneLeavesAVideoThatPlays() async throws {
    let bench = try CaptureBench(), phone = try FakePhone()
    defer { bench.remove(); phone.remove() }
    try await TestVideo.make(phone.root.appendingPathComponent("part0.mp4"), seconds: 1)
    let state = AppState(defaults: bench.defaults, tools: (phone.adb, try pretendScrcpy(in: phone)))
    state.presentError = { _ in } // no alert on anybody's screen
    state.autoReconnect = false
    state.capture.world = bench.world
    defer { state.scrcpy.stopAndWait() }
    state.startRecording()
    #expect(await eventually { state.recordingStartedAt != nil })
    kill(try #require(state.scrcpy.processID), SIGUSR1)
    #expect(await eventually { !state.recordingActive && !state.isMirroring && state.capture.card.note != nil })
    #expect(state.lastError?.title == "The connection to your phone was lost.")
    #expect(state.capture.card.note == "The connection to the phone ended, and the recording with it.")
    #expect(try await TestVideo.watch(try #require(state.lastCapture)).count == 30)
}

@MainActor
@Test(.timeLimit(.minutes(2))) func quittingFinishesTheRecording() async throws {
    let bench = try CaptureBench(), phone = try FakePhone()
    defer { bench.remove(); phone.remove() }
    try await TestVideo.make(phone.root.appendingPathComponent("part0.mp4"), seconds: 1)
    let state = AppState(defaults: bench.defaults, tools: (phone.adb, try pretendScrcpy(in: phone)))
    state.presentError = { _ in } // no alert on anybody's screen
    state.capture.world = bench.world
    state.startRecording()
    #expect(await eventually { state.recordingStartedAt != nil })
    // What `cleanupForQuit` does with the mirror (the rest of it belongs to the real app).
    state.scrcpy.stopAndWait(grace: 8)
    let video = try #require(state.recordingFile)
    state.recordingFile = nil
    state.capture.recording.partEnded(video)
    state.capture.quit(state)
    let file = try #require(bench.files(bench.movies).first)
    #expect(await VideoJoiner.isComplete(bench.movies.appendingPathComponent(file)))
    #expect(state.capture.store.items.count == 1 && !state.capture.card.isVisible)
}

// MARK: - The countdown

@MainActor
@Test(.timeLimit(.minutes(1))) func theCountdownCountsAndCanBeCalledOff() async {
    let countdown = Countdown()
    countdown.showsPanel = false
    countdown.second = .milliseconds(30)
    #expect(await countdown.run(0, for: "Screenshot"))
    #expect(await countdown.run(3, for: "Screenshot") && !countdown.isRunning)

    countdown.second = .seconds(30)
    async let answer = countdown.run(5, for: "Recording")
    #expect(await eventually { countdown.isRunning })
    #expect(await !countdown.run(3, for: "Screenshot")) // one at a time
    countdown.cancel()
    #expect(await !answer && !countdown.isRunning)
    countdown.cancel()
}

// MARK: - Screenshots

@MainActor
@Test(.timeLimit(.minutes(1))) func screenshotsAreSavedOrCopied() async throws {
    let bench = try CaptureBench(), phone = try FakePhone()
    defer { bench.remove(); phone.remove() }
    let picture = try phonePicture()
    try phone.set("screen.bin", data: picture)
    let state = AppState(defaults: bench.defaults, tools: (phone.adb, try pretendScrcpy(in: phone)))
    state.presentError = { _ in } // no alert on anybody's screen
    let tools = state.capture
    tools.world = bench.world

    state.takeScreenshot()
    #expect(await eventually { !tools.store.items.isEmpty && !state.isBusy })
    let name = try #require(bench.files(bench.desktop).first)
    #expect(name.hasPrefix("Phone Screenshot 20") && name.hasSuffix(".png"))
    #expect(try Data(contentsOf: bench.desktop.appendingPathComponent(name)) == picture)
    #expect(state.lastCapture?.lastPathComponent == name && tools.card.title == "Screenshot Saved")
    #expect(bench.pasteboard.data(forType: .png) == nil)
    tools.card.copy()
    #expect(bench.pasteboard.data(forType: .png) == picture && tools.card.isCopied)

    // Straight to the clipboard: no file, until "Save" is clicked.
    bench.pasteboard.clearContents()
    #expect(state.tool(.screenshotToClipboard)?.isEnabled == true)
    state.use(.screenshotToClipboard)
    #expect(await eventually { bench.pasteboard.data(forType: .png) != nil && !state.isBusy })
    #expect(bench.pasteboard.data(forType: .png) == picture)
    #expect(NSImage(data: try #require(bench.pasteboard.data(forType: .tiff)))?.representations.first?.pixelsHigh == 240)
    #expect(bench.files(bench.desktop).count == 1 && tools.store.items.count == 1 && tools.card.title == "Screenshot Copied")
    tools.card.save()
    #expect(bench.files(bench.desktop).count == 2 && tools.card.title == "Screenshot Saved")

    // With the card switched off, nothing shows up.
    tools.card.close()
    tools.showsCard = false
    #expect(await tools.takeScreenshot(adb: phone.adb, serial: phone.serial, toClipboard: false) == nil)
    #expect(!tools.card.isVisible && bench.files(bench.desktop).count == 3)

    // The phone sends words instead of a picture.
    try phone.set("screen.bin", "Failed to take screenshot. Status: -38")
    let problem = await tools.takeScreenshot(adb: phone.adb, serial: phone.serial, toClipboard: true)
    #expect(problem?.title == "Couldn’t take a screenshot." && problem?.details.contains("Status: -38") == true)
    #expect(await tools.takeScreenshot(adb: phone.adb, serial: phone.serial, toClipboard: false) != nil)
    #expect(bench.files(bench.desktop).count == 3)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func theCardGoesAwayByItselfButNotUnderThePointer() async throws {
    let card = CaptureCard()
    card.showsPanel = false
    card.stays = .milliseconds(120)
    card.show(.picture(try phonePicture()))
    #expect(card.isVisible && card.title == "Screenshot Copied" && card.isCopied)
    card.hold(true)
    try await Task.sleep(for: .milliseconds(500))
    #expect(card.isVisible)
    card.hold(false)
    #expect(await eventually { !card.isVisible && card.image == nil })
}

// MARK: - Folders

@MainActor
@Test func chosenFoldersAreCheckedEveryTime() throws {
    let bench = try CaptureBench()
    defer { bench.remove() }
    let tools = bench.tools()
    #expect(tools.folders.place(for: .screenshot) == .init(url: bench.desktop))
    #expect(tools.folders.place(for: .recording)?.url == bench.movies && tools.folders.place(for: .camera)?.url == bench.movies)

    let clips = bench.root.appendingPathComponent("Clips")
    try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
    #expect(tools.folders.choose(clips, for: .screenshot))
    func isIn(_ folder: URL) -> Bool {
        tools.folders.place(for: .screenshot)?.url.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path
    }
    #expect(isIn(clips) && tools.folders.hasChoice(.screenshot) && !tools.folders.hasChoice(.recording))

    // Moved and renamed: still found.
    let moved = bench.root.appendingPathComponent("Renamed")
    try FileManager.default.moveItem(at: clips, to: moved)
    #expect(isIn(moved))

    // Read-only, then gone: the usual folder, and a word about it.
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: moved.path)
    #expect(isIn(bench.desktop) && tools.folders.place(for: .screenshot)?.note?.contains("“Renamed”") == true)
    #expect(!tools.folders.choose(moved, for: .recording))
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: moved.path)
    #expect(isIn(moved))
    try FileManager.default.removeItem(at: moved)
    let place = try #require(tools.newFile(.screenshot))
    #expect(place.url.deletingLastPathComponent().path == bench.desktop.path && place.note != nil)
    try phonePicture().write(to: place.url)
    tools.showsCard = false
    tools.finished(place.url, kind: .screenshot)
    #expect(tools.card.note?.contains("can’t be used right now") == true) // said although the card is switched off
    #expect(tools.folders.choose(nil, for: .screenshot) && tools.folders.place(for: .screenshot)?.note == nil)
}

// MARK: - The list

@MainActor
@Test(.timeLimit(.minutes(1))) func theListRemembersButNeverTouchesFiles() async throws {
    let bench = try CaptureBench()
    defer { bench.remove() }
    let store = CaptureStore(defaults: bench.defaults)
    var files: [URL] = []
    for index in 0..<3 {
        let file = bench.desktop.appendingPathComponent("Shot \(index).png")
        try phonePicture().write(to: file)
        store.add(file, kind: .screenshot, date: Date(timeIntervalSince1970: Double(index)))
        files.append(file)
    }
    let video = bench.movies.appendingPathComponent("Clip.mp4")
    try await TestVideo.make(video, seconds: 1)
    store.add(video, kind: .recording)
    #expect(store.items.map(\.kind) == [.recording, .screenshot, .screenshot, .screenshot])

    // The next start of the app.
    let again = CaptureStore(defaults: bench.defaults)
    let model = CapturesModel(store: again, pasteboard: { bench.pasteboard })
    try FileManager.default.moveItem(at: files[2], to: bench.desktop.appendingPathComponent("Renamed.png"))
    try FileManager.default.removeItem(at: files[1])
    model.refresh()
    #expect(await eventually { model.rows.count == 4 && model.rows[0].image != nil && model.rows[1].image != nil && model.rows[3].image != nil })
    #expect(model.rows.map(\.name) == ["Clip.mp4", "Renamed.png", "Shot 1.png", "Shot 0.png"])
    #expect(model.rows[0].detail.hasPrefix("0:01 · ") && model.rows[2].file == nil && model.rows[2].detail.hasPrefix("Not found"))
    model.selection = [model.rows[1].id]
    model.copy()
    #expect(bench.pasteboard.data(forType: .png) != nil)
    model.selection = [model.rows[0].id, model.rows[3].id]
    model.copy()
    #expect(bench.pasteboard.readObjects(forClasses: [NSURL.self])?.count == 2)
    model.remove()
    #expect(again.items.count == 2 && FileManager.default.fileExists(atPath: files[0].path) && FileManager.default.fileExists(atPath: video.path))
    model.clear()
    #expect(again.items.isEmpty && bench.defaults.data(forKey: "captures") == nil && bench.files(bench.desktop) == ["Renamed.png", "Shot 0.png"])

    // Never more than fifty, and nothing saved when it is switched off.
    for _ in 0..<60 { again.add(files[0], kind: .screenshot) }
    #expect(again.items.count == CaptureStore.limit && bench.defaults.data(forKey: "captures") != nil)
    again.isRemembered = false
    #expect(bench.defaults.data(forKey: "captures") == nil && again.items.count == CaptureStore.limit)
    again.add(files[0], kind: .screenshot)
    #expect(bench.defaults.data(forKey: "captures") == nil && CaptureStore(defaults: bench.defaults).isRemembered == false)

    // Damaged settings don't matter.
    bench.defaults.set(Data("nonsense".utf8), forKey: "captures")
    bench.defaults.set(true, forKey: "rememberCaptures")
    let broken = CaptureStore(defaults: bench.defaults)
    broken.load()
    #expect(broken.items.isEmpty)
}

@Test func aStillLeavesNothingBehind() throws {
    let file = try #require(PrivateFile())
    var info = stat()
    #expect(fstat(file.handle.fileDescriptor, &info) == 0 && info.st_nlink == 0 && info.st_mode & 0o777 == 0o600)
    try file.handle.write(contentsOf: Data("hello".utf8))
    #expect(file.contents() == Data("hello".utf8))
}
