import SwiftUI

/// "Something big is coming": tells people once that Phone Mirror 2.0 is on its way and asks them to
/// keep using the app until then. The owner asked for it on 2026-12-23; only 1.6.3 has it.
///  - Never on the very first launch, never before the thank-you note was shown, never together with it.
///  - Never while mirroring, and never when a newer version is already out (that has its own window).
/// The only thing saved is that it was shown.
@MainActor
enum BigUpdateNote {
    static let shownKey = "bigUpdateNoteShown"

    /// - busy: a mirror is running or starting, or another window of the app is open.
    /// - newerVersionIsOut: the daily look has found a newer version, so "on its way" is out of date.
    static func isDue(defaults: UserDefaults, isFirstLaunch: Bool, busy: Bool, newerVersionIsOut: Bool) -> Bool {
        !isFirstLaunch && !busy && !newerVersionIsOut
            && defaults.bool(forKey: ThankYouNote.shownKey) && !defaults.bool(forKey: shownKey)
    }
}

@MainActor
final class BigUpdateWindowController {
    static let shared = BigUpdateWindowController()
    private var window: NSWindow?

    var isVisible: Bool { window?.isVisible ?? false }

    /// - tellsAboutUpdates: "Notify me about updates" is on, so the app will say when 2.0 is out.
    func show(tellsAboutUpdates: Bool) {
        let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 340),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Coming Soon"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: BigUpdateView(
            tellsAboutUpdates: tellsAboutUpdates, close: { [weak self] in self?.window?.close() }))
        window.center()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}

struct BigUpdateView: View {
    var tellsAboutUpdates = true
    var close: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                PhonePortrait(height: 58)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Something big is coming").font(.title.bold())
                    Text("The grand 2.0 update is on its way.").font(.title3).foregroundStyle(.secondary)
                }
            }.padding(.bottom, 4)

            Text("It’s the biggest update I’ve ever made for this app, and I’m testing it right now.")
            Text(tellsAboutUpdates
                 ? "Please keep using Phone Mirror until then. The app will tell you as soon as 2.0 is ready."
                 : "Please keep using Phone Mirror until then. You’ll find 2.0 on phonemirror.in as soon as it’s ready.")
            Text("Thank you for being here so early.")
            Text("Divas")
                .font(.system(.title3, design: .serif).italic())
                .padding(.top, 2)

            HStack {
                Spacer()
                Button("Can’t Wait!", action: close)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 460)
        .mirrorBackground()
    }
}
