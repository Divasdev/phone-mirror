import SwiftUI

/// What the app knows about a recording of the phone's screen while it runs: since when, whether it is
/// paused, and the parts it consists of.
///
/// scrcpy records, and a recording ends when its program ends. The mirror is that same program, so
/// everything that starts the mirror again (a pause, or a connection that was lost and found) begins a new part.
/// When the recording is over, the parts are put together to one video (VideoJoiner.swift). If that
/// isn't possible, all parts stay where they are, as videos of their own.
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
        case parts([URL])
    }
    /// Called when a recording is over and its video is ready.
    var onDone: (Outcome) -> Void = { _ in }

    private(set) var parts: [URL] = []
    /// The joining that runs now. It works in the background, so that quitting can wait for it for a moment.
    private var work: Work?
    private let now: () -> Date

    private final class Work: @unchecked Sendable {
        let whole: URL
        let done = DispatchSemaphore(value: 0)
        var task: Task<Void, Never>?
        private let lock = NSLock()
        private var stored: Outcome
        init(parts: [URL], whole: URL) {
            self.whole = whole
            stored = .parts(parts)
        }
        var outcome: Outcome {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
        clock = RecordingClock(now: now)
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
        Task {
            await work.task?.value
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
        if work.done.wait(timeout: .now() + seconds) == .timedOut {
            work.task?.cancel()
            _ = work.done.wait(timeout: .now() + 1)
        }
        try? FileManager.default.removeItem(at: work.whole) // only there if it wasn't finished
        onDone(work.outcome)
    }

    private func begin() -> Work? {
        startedAt = nil
        isPaused = false
        clock.reset()
        let parts = self.parts
        self.parts = []
        guard let first = parts.first else { return nil }
        guard parts.count > 1 else {
            onDone(.video(first))
            return nil
        }
        // A hidden name in the same folder, so that the finished video only has to change its name.
        let whole = first.deletingLastPathComponent().appendingPathComponent(".phone-recording-\(UUID().uuidString).mp4")
        let work = Work(parts: parts, whole: whole)
        work.task = Task.detached {
            work.outcome = await Self.putTogether(parts, by: whole)
            work.done.signal()
        }
        isJoining = true
        self.work = work
        return work
    }

    /// One video in place of the parts, under the first one's name.
    nonisolated static func putTogether(_ parts: [URL], by whole: URL) async -> Outcome {
        do {
            try await VideoJoiner.join(parts, into: whole)
            try Task.checkCancellation()
            // The joined video holds every picture of the parts (that was just checked), so it takes their place.
            _ = try FileManager.default.replaceItemAt(parts[0], withItemAt: whole)
            for part in parts.dropFirst() { try? FileManager.default.removeItem(at: part) }
            return .video(parts[0])
        } catch {
            try? FileManager.default.removeItem(at: whole)
            return .parts(parts)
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
