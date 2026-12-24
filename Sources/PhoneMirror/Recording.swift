import SwiftUI

/// What the app knows about a recording of the phone's screen while it runs: since when, whether it is
/// paused, and the parts it consists of.
///
/// scrcpy records, and a recording ends when its program ends. The mirror is that same program, so
/// everything that starts the mirror again (a pause, or a connection that was lost and found) begins a new part.
/// When the recording is over, the parts are put together to one video (VideoJoiner.swift). If that
/// isn't possible, all parts stay where they are, as videos of their own. A part in which the phone was turned
/// becomes several first (VideoSplitter.swift).
@MainActor
final class PhoneRecording: ObservableObject {
    /// When the part that is being written now began. nil: nothing is being written at this moment.
    @Published private(set) var startedAt: Date?
    @Published private(set) var isPaused = false
    /// The parts are being put together.
    @Published private(set) var isJoining = false
    let clock: RecordingClock

    /// How a recording ended: the finished video, or its parts if they couldn't be joined.
    enum Outcome: Equatable {
        case video(URL)
        /// - turned: because the pictures have different sizes. Otherwise something else went wrong.
        case parts([URL], turned: Bool)
    }
    /// Called when a recording is over and its video is ready.
    var onDone: (Outcome) -> Void = { _ in }

    private(set) var parts: [URL] = []
    /// The joining that runs now. It works in the background, so that quitting can wait for it for a moment.
    private var work: Work?
    private let now: () -> Date
    private let join: @Sendable ([URL], URL) async throws -> Void
    private let timeLimit: @Sendable ([URL]) -> TimeInterval

    private final class Work: @unchecked Sendable {
        let parts: [URL], whole: URL
        let done = DispatchSemaphore(value: 0)
        var task: Task<Void, Never>?
        private let lock = NSLock()
        private var stored: Outcome
        init(parts: [URL], whole: URL) {
            self.parts = parts
            self.whole = whole
            stored = parts.count == 1 ? .video(parts[0]) : .parts(parts, turned: false)
        }
        /// Waits for the end of the joining. If that takes too long it is called off, and the parts stay as they are.
        func wait(atMost seconds: TimeInterval) {
            if done.wait(timeout: .now() + seconds) == .timedOut {
                task?.cancel()
                guard done.wait(timeout: .now() + 1) == .success else { return }
            }
            done.signal() // somebody else may be waiting as well: the app that quits
        }
        var outcome: Outcome {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    init(now: @escaping () -> Date = Date.init,
         join: @escaping @Sendable ([URL], URL) async throws -> Void = { try await VideoJoiner.join($0, into: $1) },
         timeLimit: @escaping @Sendable ([URL]) -> TimeInterval = { PhoneRecording.timeLimit($0) }) {
        self.now = now
        self.join = join
        self.timeLimit = timeLimit
        clock = RecordingClock(now: now)
    }

    /// Far more than joining needs: it reads and writes everything a few times. But a disk that doesn't answer any
    /// more must not keep the app at "Saving your video…" for ever.
    nonisolated static func timeLimit(_ parts: [URL]) -> TimeInterval {
        let sizes = parts.map { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.size] as? Int ?? 0 }
        return 60 + Double(sizes.reduce(0, +)) / 5_000_000
    }

    var isIdle: Bool { startedAt == nil && !isPaused && !isJoining && parts.isEmpty }

    /// scrcpy's line when it has opened the video file and begins to write.
    nonisolated static func hasBegun(_ line: String) -> Bool { line.contains("Recording started to") }

    /// scrcpy said that it writes the video now.
    func began() {
        guard startedAt == nil else { return }
        startedAt = now()
        clock.run()
        Announcement.say("Recording started")
    }

    func pause() { isPaused = true }
    func resume() { isPaused = false }

    /// The program that wrote this part has ended. Empty files are removed: the mirror ended before the first picture.
    func partEnded(_ file: URL) {
        startedAt = nil
        clock.hold()
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int else { return }
        if size > 0 { parts.append(file) } else { try? FileManager.default.removeItem(at: file) }
    }

    /// The recording is over: its video is ready, or its parts are put together first.
    func finish() {
        guard let work = begin() else { return }
        Task { [timeLimit] in
            await withCheckedContinuation { ended in
                DispatchQueue.global(qos: .userInitiated).async {
                    work.wait(atMost: timeLimit(work.parts))
                    ended.resume()
                }
            }
            guard self.work === work else { return } // the app is quitting, and took care of it already
            self.work = nil
            isJoining = false
            onDone(work.outcome)
        }
    }

    /// The same while the app quits. Joining gets a moment; after that the parts stay as they are, and every
    /// one of them is a video that plays.
    func finishForQuit(atMost seconds: Double = 2) {
        guard let work = begin() ?? work else { return }
        self.work = nil
        isJoining = false
        work.wait(atMost: seconds)
        // Only there if something wasn't finished.
        let folder = work.whole.deletingLastPathComponent(), hidden = work.whole.deletingPathExtension().lastPathComponent
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(hidden) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        onDone(work.outcome)
    }

    private func begin() -> Work? {
        startedAt = nil
        isPaused = false
        clock.reset()
        let parts = self.parts
        self.parts = []
        guard let first = parts.first else { return nil }
        // A hidden name in the same folder, so that the finished video only has to change its name.
        let whole = first.deletingLastPathComponent().appendingPathComponent(".phone-recording-\(UUID().uuidString).mp4")
        let work = Work(parts: parts, whole: whole)
        work.task = Task.detached { [join] in
            work.outcome = await Self.putTogether(parts, by: whole, join)
            work.done.signal()
        }
        isJoining = true
        self.work = work
        return work
    }

    /// One video in place of the parts, under the first one's name.
    private nonisolated static func putTogether(_ recorded: [URL], by whole: URL, _ join: ([URL], URL) async throws -> Void) async -> Outcome {
        var parts: [URL] = []
        for part in recorded { parts += await VideoSplitter.separate(part, scratch: whole) }
        guard parts.count > 1 else { return .video(parts[0]) }
        do {
            try await join(parts, whole)
            try Task.checkCancellation()
            // The joined video holds every picture of the parts (that was just checked), so it takes their place.
            _ = try FileManager.default.replaceItemAt(parts[0], withItemAt: whole)
            for part in parts.dropFirst() { try? FileManager.default.removeItem(at: part) }
            return .video(parts[0])
        } catch {
            try? FileManager.default.removeItem(at: whole)
            return .parts(parts, turned: error as? VideoJoiner.Problem == .differentPictures)
        }
    }
}

/// The time on a running recording. It is an object of its own, so that only the small label that shows it is
/// drawn again every second, and not the whole panel. It ticks only while something is being recorded.
@MainActor
final class RecordingClock: ObservableObject {
    /// Whole seconds recorded so far, without the pauses. nil when there is no recording.
    @Published private(set) var seconds: Int?
    private var before: TimeInterval = 0
    private var since: Date?
    private var timer: Timer?
    private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) { self.now = now }

    var isRunning: Bool { since != nil }

    func run() {
        guard since == nil else { return }
        since = now()
        update()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common) // also while a menu is open
        self.timer = timer
    }

    func hold() {
        guard let since else { return }
        before += now().timeIntervalSince(since)
        self.since = nil
        timer?.invalidate()
        timer = nil
        update()
    }

    func reset() {
        hold()
        before = 0
        if seconds != nil { seconds = nil }
    }

    func update() {
        let total = max(0, Int(before + (since.map { now().timeIntervalSince($0) } ?? 0)))
        if seconds != total { seconds = total }
    }

    /// "0:07", "12:34", "1:02:03"
    nonisolated static func text(_ seconds: Int) -> String {
        let hours = seconds / 3600, minutes = seconds / 60 % 60, rest = seconds % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    /// "2 minutes, 5 seconds", for VoiceOver.
    nonisolated static func words(_ seconds: Int) -> String {
        let format = DateComponentsFormatter()
        format.unitsStyle = .full
        format.allowedUnits = [.hour, .minute, .second]
        return format.string(from: TimeInterval(seconds)) ?? text(seconds)
    }
}

/// Shows the time of a running recording and keeps itself up to date. Nothing while there is no recording.
struct RecordingTimeLabel: View {
    @ObservedObject var clock: RecordingClock
    var body: some View {
        if let seconds = clock.seconds {
            Text(RecordingClock.text(seconds)).monospacedDigit()
                .opacity(clock.isRunning ? 1 : 0.6)
                .accessibilityLabel(clock.isRunning ? "Recording" : "Recording paused")
                .accessibilityValue(RecordingClock.words(seconds))
        }
    }
}

// MARK: - The countdown

/// "3, 2, 1" before a recording or a screenshot: a small panel in the middle of the screen. It doesn't
/// take the keyboard away. A click on Cancel stops it, and so does pressing the button or the shortcut again.
@MainActor
final class Countdown: ObservableObject {
    static let choices = [0, 3, 5, 10]
    static func title(_ seconds: Int) -> String { seconds == 0 ? "Off" : "\(seconds) seconds" }

    @Published private(set) var left: Int?
    private(set) var purpose = ""
    private var answer: CheckedContinuation<Bool, Never>?
    private var ticking: Task<Void, Never>?
    private var panel: NSPanel?
    /// The tests count faster and show nothing.
    var second: Duration = .seconds(1)
    var showsPanel = true

    var isRunning: Bool { left != nil }

    /// Counts down and returns true, or false when it was cancelled.
    func run(_ seconds: Int, for purpose: String) async -> Bool {
        guard seconds > 0 else { return true }
        guard !isRunning else { return false }
        self.purpose = purpose
        left = seconds
        if showsPanel { showPanel() }
        return await withCheckedContinuation { continuation in
            answer = continuation
            ticking = Task {
                while let number = left, number > 0 {
                    if showsPanel { Announcement.say(number == seconds ? "\(purpose) in \(number)" : "\(number)") }
                    try? await Task.sleep(for: second)
                    if Task.isCancelled { return }
                    left = number - 1
                }
                end(true)
            }
        }
    }

    func cancel() {
        guard isRunning else { return }
        if showsPanel { Announcement.say("Cancelled") }
        end(false)
    }

    private func end(_ finished: Bool) {
        ticking?.cancel()
        ticking = nil
        left = nil
        panel?.close()
        panel = nil
        answer?.resume(returning: finished)
        answer = nil
    }

    private func showPanel() {
        let panel = FloatingPanel.make(CountdownView(countdown: self), title: "Countdown")
        let mouse = NSEvent.mouseLocation
        if let screen = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? .main)?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.midX - panel.frame.width / 2, y: screen.midY - panel.frame.height / 2))
        }
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

struct CountdownView: View {
    @ObservedObject var countdown: Countdown
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(spacing: 6) {
            Text("\(countdown.purpose) in").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            Text("\(max(1, countdown.left ?? 1))").font(.system(size: 76, weight: .semibold, design: .rounded)).monospacedDigit()
                .contentTransition(still ? .identity : .numericText(countsDown: true))
                .animation(still ? nil : .snappy(duration: 0.25), value: countdown.left)
                .accessibilityLabel("\(countdown.left ?? 0) seconds left")
            Button("Cancel") { countdown.cancel() }.keyboardShortcut(.cancelAction).buttonStyle(QuietButtonStyle())
        }
        .padding(.horizontal, 26).padding(.top, 16).padding(.bottom, 15)
        .frame(minWidth: 190).fixedSize()
        .floatingSurface()
    }
}
