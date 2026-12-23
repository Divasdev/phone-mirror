import AVFoundation
import SwiftUI

/// The window of "Phone Webcam": what the others see, on and off, and how the camera is used. Closing it
/// switches the camera off.
@MainActor
final class WebcamWindowController: NSObject, NSWindowDelegate {
    private var window: CaptureWindow?
    private let webcam: Webcam
    private var makePhone: () -> Webcam.Phone? = { nil }

    init(webcam: Webcam) { self.webcam = webcam }

    /// - makePhone: the phone in use at the moment "Start Camera" is clicked; nil (after telling the person) without one.
    func show(makePhone: @escaping () -> Webcam.Phone?) {
        self.makePhone = makePhone
        if window == nil {
            let window = CaptureWindow.make("Phone Webcam", size: WebcamView.size, resizable: false)
            window.styleMask.insert(.miniaturizable)
            window.contentViewController = NSHostingController(rootView: WebcamView(webcam: webcam, choices: webcam.choices, start: { [weak self] in self?.start() }))
            window.delegate = self
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        webcam.checkSetup()
    }

    private func start() { if let phone = makePhone() { webcam.start(phone) } }

    /// Back from System Settings: was it allowed?
    func windowDidBecomeKey(_ notification: Notification) { if webcam.setup != .ready { webcam.checkSetup() } }

    func windowWillClose(_ notification: Notification) {
        webcam.stop()
        window = nil
    }

    func close() { window?.close() }
}

/// Shows the pictures that go out, exactly as they are.
final class WebcamPreview: NSView {
    private let screen = AVSampleBufferDisplayLayer()
    private let pipeline: WebcamPipeline

    init(_ pipeline: WebcamPipeline) {
        self.pipeline = pipeline
        super.init(frame: .zero)
        wantsLayer = true
        screen.videoGravity = .resizeAspect
        layer?.addSublayer(screen)
        let renderer = screen.sampleBufferRenderer
        pipeline.preview { sample in
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
            renderer.enqueue(sample)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("What others see")
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screen.frame = bounds
        CATransaction.commit()
    }

    struct Holder: NSViewRepresentable {
        let pipeline: WebcamPipeline
        func makeNSView(context: Context) -> WebcamPreview { WebcamPreview(pipeline) }
        func updateNSView(_ view: WebcamPreview, context: Context) {}
        static func dismantleNSView(_ view: WebcamPreview, coordinator: ()) {
            view.pipeline.preview { _ in }
            view.screen.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        }
    }
}

struct WebcamView: View {
    static let size = NSSize(width: 560, height: 640)
    @ObservedObject var webcam: Webcam
    @ObservedObject var choices: CameraChoices
    let start: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            picture
            if webcam.setup == .ready { controls } else { WebcamSetupCard(webcam: webcam) }
        }
        .padding(18)
        .frame(width: Self.size.width)
        .frame(minHeight: Self.size.height, alignment: .top)
        .mirrorBackground()
    }

    // MARK: The picture

    private var picture: some View {
        ZStack {
            Color(white: 0.09)
            if webcam.isOn { WebcamPreview.Holder(pipeline: webcam.pipeline).opacity(webcam.phase == .live ? 1 : 0.25) }
            middle.foregroundStyle(.white).padding(24)
        }
        .overlay(alignment: .bottomLeading) { if webcam.phase == .live { lamp.padding(10) } }
        .frame(height: (Self.size.width - 36) * 9 / 16)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 1))
    }

    @ViewBuilder private var middle: some View {
        switch webcam.phase {
        case .live: EmptyView()
        case .off:
            VStack(spacing: 8) {
                Image(systemName: "web.camera").font(.system(size: 34, weight: .light)).opacity(0.7).accessibilityHidden(true)
                Text("The camera is off").font(.system(size: 14, weight: .medium))
            }
        case .connecting: waiting("Opening the phone’s camera…")
        case .reconnecting: waiting("Connection lost. Looking for your phone…")
        case .lost(let problem):
            VStack(spacing: 10) {
                Text("The phone’s camera stopped").font(.system(size: 15, weight: .semibold))
                Text(Self.advice(problem)).font(.system(size: 12.5)).opacity(0.8).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { webcam.tryAgain() }.buttonStyle(.borderedProminent)
            }
        }
    }

    static func advice(_ problem: PhoneLink.Problem) -> String {
        if problem.details.contains("Camera mirroring is not supported") { return "This phone can’t share its camera. That needs Android 12 or newer." }
        return "Unlock the phone, close other apps that use its camera, and check the cable or Wi-Fi."
    }

    private func waiting(_ words: String) -> some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small).colorScheme(.dark)
            Text(words).font(.system(size: 13))
        }.accessibilityElement(children: .combine)
    }

    /// Always there while the camera is on, like the light next to a real one.
    private var lamp: some View {
        HStack(spacing: 6) {
            Circle().fill(.green).frame(width: 8, height: 8)
            Text(users).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
        }
        .padding(.horizontal, 10).padding(.vertical, 6).background(.black.opacity(0.72), in: Capsule())
        .accessibilityElement(children: .combine)
    }

    private var users: String {
        switch webcam.viewers {
        case nil: return "\(webcam.phoneName)’s camera is on"
        case 0?:  return "Camera on, no app is using it"
        case 1?:  return "Camera on, 1 app is using it"
        case let count?: return "Camera on, \(count) apps are using it"
        }
    }

    // MARK: On, off and how

    private var controls: some View {
        VStack(spacing: 12) {
            Button(webcam.isOn ? "Stop Camera" : "Start Camera") { webcam.isOn ? webcam.stop() : start() }
                .buttonStyle(MirrorButtonStyle(stopping: webcam.isOn)).keyboardShortcut(.defaultAction)
            if let note = webcam.note {
                Label(note, systemImage: "info.circle").font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 11) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        choice("Camera", $choices.usesFront, [(true, "Front"), (false, "Back")])
                        choice("Picture", $choices.quality, CameraQuality.allCases.map { ($0, $0.title) })
                    }
                    GridRow {
                        choice("Phone is", $choices.position, CameraPosition.allCases.map { ($0, $0.title) })
                        choice("Motion", $choices.rate, [(30, "30 pictures a second"), (60, "60 pictures a second")])
                    }
                }
                Divider()
                HStack(spacing: 22) {
                    Toggle("Fill the whole picture", isOn: $choices.fills).help("Off: nothing is cut off, with black beside an upright phone")
                    Toggle("Swap left and right", isOn: $choices.mirrored).help("Others see it mirrored too, also any text")
                    Spacer(minLength: 0)
                }.toggleStyle(.checkbox)
            }
            .font(.system(size: 12.5)).padding(13).mirrorGroup()
            VStack(alignment: .leading, spacing: 5) {
                Text("In Zoom, FaceTime or another app, choose “\(WebcamFormat.name)” as the camera. Keep this window open or minimise it; closing it switches the camera off.")
                Text("Your phone shows its green camera dot all the while. No sound is sent: choose a microphone in the video app.")
            }.font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Button("Remove “\(WebcamFormat.name)” from This Mac") { webcam.remove() }.buttonStyle(.link).font(.system(size: 11.5)).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func choice<Value: Hashable>(_ title: String, _ value: Binding<Value>, _ all: [(Value, String)]) -> some View {
        Text(title).foregroundStyle(.secondary).accessibilityHidden(true)
        Picker(title, selection: value) { ForEach(all, id: \.0) { Text($0.1).tag($0.0) } }.labelsHidden().controlSize(.small).frame(width: 168, alignment: .leading)
    }
}

/// Adding the camera to this Mac, step by step.
struct WebcamSetupCard: View {
    static let unavailable = "macOS only lets apps that are signed through Apple’s developer programme add a camera, and this version of Phone Mirror isn’t. You can still open and record the phone’s camera in its own window."
    @ObservedObject var webcam: Webcam

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if webcam.setup == .checking || webcam.setup == .removing {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(webcam.setup == .checking ? "Asking macOS…" : "Removing the camera…")
                }.accessibilityElement(children: .combine)
            } else {
                Text(title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text(words).font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let button { Button(button.title, action: button.action).buttonStyle(MirrorButtonStyle()).padding(.top, 4) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).mirrorGroup()
    }

    private var title: String {
        switch webcam.setup {
        case .unavailable:        return "Not available in this version"
        case .wrongPlace:         return "Move Phone Mirror first"
        case .waitingForApproval: return "Allow the camera in System Settings"
        case .restartNeeded:      return "Restart your Mac"
        case .failed:             return "The camera couldn’t be added"
        default:                  return "Add “\(WebcamFormat.name)” to this Mac"
        }
    }

    private var words: String {
        switch webcam.setup {
        case .unavailable:        return Self.unavailable
        case .wrongPlace:         return "macOS only lets apps in the Applications folder add a camera. Quit Phone Mirror, move it there, and open it again."
        case .waitingForApproval:
            if #available(macOS 15, *) { return "Open General → Login Items & Extensions, click the ⓘ next to Camera Extensions, and switch on Phone Mirror. macOS asks for the password of someone who manages this Mac." }
            return "Open Privacy & Security, scroll down to Security, and click Allow next to Phone Mirror. macOS asks for the password of someone who manages this Mac."
        case .restartNeeded:      return "macOS finishes this change when it starts again."
        case .failed(let words):  return words
        default:                  return "Then your phone’s camera appears in Zoom, FaceTime and other apps, next to the Mac’s own. macOS asks you to allow it once. It only passes pictures on while you have the camera switched on here, and you can remove it at any time."
        }
    }

    private var button: (title: String, action: () -> Void)? {
        switch webcam.setup {
        case .missing:            return ("Add Camera…", { webcam.install() })
        case .failed:             return ("Try Again", { webcam.install() })
        case .waitingForApproval: return ("Open System Settings", { NSWorkspace.shared.open(Self.settings) })
        default:                  return nil
        }
    }

    private static var settings: URL {
        if #available(macOS 15, *) { return URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")! }
        return URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")!
    }
}
