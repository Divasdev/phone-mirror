import SwiftUI
import Testing
@testable import PhoneMirror

/// Pictures of the capture tools' windows, to look at:
///   PHONEMIRROR_SNAPSHOTS=/some/folder PHONEMIRROR_SNAPSHOT_LOOK=dark swift test --filter pictureOfTheCapture
@MainActor
enum CapturePicture {
    static var folder: URL? { ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"].map { URL(fileURLWithPath: $0) } }
    static var look: NSAppearance? {
        switch ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOT_LOOK"] {
        case "light": return NSAppearance(named: .aqua)
        case "dark":  return NSAppearance(named: .darkAqua)
        default:      return nil
        }
    }

    /// A window behind all others, saved as a picture and closed again.
    static func save(_ view: some View, _ name: String, size: NSSize? = nil, title: String? = nil) async throws {
        guard let folder else { return }
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size ?? NSSize(width: 600, height: 400)),
                              styleMask: title == nil ? [.borderless] : [.titled, .closable], backing: .buffered, defer: false)
        window.title = title ?? ""
        window.isReleasedWhenClosed = false
        window.appearance = look
        window.contentView = host
        window.setContentSize(size ?? host.fittingSize)
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(500))
        host.layoutSubtreeIfNeeded()
        try savePicture(of: window, to: folder.appendingPathComponent(name + ".png"))
        window.close()
    }
}

/// Something that looks like a phone's screen.
@MainActor
func pretendScreen(width: CGFloat = 360, height: CGFloat = 800) -> Data {
    let view = VStack(alignment: .leading, spacing: 14) {
        HStack { Text("9:41").bold(); Spacer(); Image(systemName: "battery.75") }.font(.system(size: 14))
        Text("Weekend Trip").font(.system(size: 28, weight: .bold)).padding(.top, 10)
        Text("Train leaves at 8:15 from platform 4.\nBring the tickets and a warm jacket.").font(.system(size: 17))
        Text("Hotel: +44 20 7946 0958\nhello@example.com\nhttps://example.com/booking").font(.system(size: 17))
        RoundedRectangle(cornerRadius: 18).fill(LinearGradient(colors: [.orange, .pink, .purple], startPoint: .top, endPoint: .bottom)).frame(height: 220)
        Text("See you on Saturday!").font(.system(size: 20, weight: .medium))
        Spacer()
    }.padding(20).frame(width: width, height: height).background(.white).foregroundStyle(.black).environment(\.colorScheme, .light)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    return NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
}

@MainActor
@Test(.timeLimit(.minutes(2))) func pictureOfTheCaptureCards() async throws {
    guard CapturePicture.folder != nil else { return }
    let bench = try CaptureBench()
    defer { bench.remove() }
    let shot = bench.desktop.appendingPathComponent("Phone Screenshot 2026-12-23 at 14.03.12.png")
    try pretendScreen().write(to: shot)
    let video = bench.movies.appendingPathComponent("Phone Recording 2026-12-23 at 14.05.40.mp4")
    try await TestVideo.make(video, seconds: 7, shade: 120)
    let card = CaptureCard()
    card.showsPanel = false
    card.show(.file(shot, .screenshot))
    try await CapturePicture.save(CaptureCardView(card: card), "card-screenshot")
    card.show(.picture(pretendScreen()))
    try await CapturePicture.save(CaptureCardView(card: card), "card-clipboard")
    card.show(.file(video, .recording), note: "Saved as 2 videos: the phone was turned or its picture changed in between, so they don’t fit into one.")
    try await CapturePicture.save(CaptureCardView(card: card), "card-recording")

    let countdown = Countdown()
    countdown.showsPanel = false
    countdown.second = .seconds(60)
    Task { _ = await countdown.run(3, for: "Recording") }
    #expect(await eventually { countdown.isRunning })
    try await CapturePicture.save(CountdownView(countdown: countdown), "countdown")
    countdown.cancel()

    let store = CaptureStore(defaults: bench.defaults)
    let model = CapturesModel(store: store, pasteboard: { bench.pasteboard })
    model.refresh()
    #expect(await eventually { model.hasLooked })
    try await CapturePicture.save(CapturesView(model: model), "list-empty", size: NSSize(width: 620, height: 400), title: "Screenshots and Recordings")
    let gone = bench.desktop.appendingPathComponent("Phone Screenshot 2026-12-20 at 09.12.00.png")
    try phonePicture().write(to: gone)
    store.add(gone, kind: .screenshot, date: Date(timeIntervalSinceNow: -300_000))
    try FileManager.default.removeItem(at: gone)
    store.add(video, kind: .recording, date: Date(timeIntervalSinceNow: -4000))
    store.add(shot, kind: .screenshot)
    model.refresh()
    #expect(await eventually { model.rows.count == 3 && model.rows[0].image != nil && model.rows[1].image != nil })
    model.selection = [model.rows[0].id]
    try await CapturePicture.save(CapturesView(model: model), "list", size: NSSize(width: 620, height: 400), title: "Screenshots and Recordings")

    let clock = RecordingClock()
    clock.run()
    try await CapturePicture.save(RecordingTimeLabel(clock: clock).padding().background(.background), "time")
    clock.reset()
}

@MainActor
@Test(.timeLimit(.minutes(1))) func pictureOfTheCaptureSettings() async throws {
    guard CapturePicture.folder != nil else { return }
    let bench = try CaptureBench()
    defer { bench.remove() }
    let tools = bench.tools()
    let folder = bench.root.appendingPathComponent("My Phone Recordings and Other Long Folder Names")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    #expect(tools.folders.choose(folder, for: .recording))
    tools.recordingDelay = 3
    try await CapturePicture.save(VStack(spacing: 18) { CaptureToolsSettings(capture: tools) }.toggleStyle(.switch).padding(20).frame(width: 560).mirrorBackground(), "settings-capture")
}
