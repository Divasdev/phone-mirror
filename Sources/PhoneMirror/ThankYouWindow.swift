import SwiftUI

/// "A note from Divas": a thank-you to the people who use Phone Mirror, shown once per Mac.
///  - People who already used the app see it the first time a new version starts.
///  - Someone new never sees it on the very first launch (Getting Started opens then); they see it
///    right after their first mirror that ran for a while, when the app has just worked for them.
/// The menu's "A Note from Divas…" shows it again any time. The only thing saved is that it was shown.
@MainActor
enum ThankYouNote {
    static let shownKey = "thankYouShown"
    nonisolated static let contact = URL(string: "mailto:contactphonemirror@gmail.com?subject=Phone%20Mirror")!
    nonisolated static let website = URL(string: "https://www.phonemirror.in")!

    enum Moment {
        case launch          // the app has just started
        case itJustWorked    // a mirror that ran for a while has ended normally
    }

    /// Is this the moment to say thank you? Only once, and never at the very first launch.
    static func isDue(_ moment: Moment, defaults: UserDefaults, isFirstLaunch: Bool) -> Bool {
        guard !defaults.bool(forKey: shownKey) else { return false }
        switch moment {
        case .launch:       return !isFirstLaunch
        case .itJustWorked: return true
        }
    }

    static func markShown(defaults: UserDefaults, now: Date = Date()) {
        defaults.set(true, forKey: shownKey)
        // Thanking somebody and asking them for support doesn't belong on the same day.
        defaults.set(UsageCount.day(now), forKey: SupportAsk.askedKey)
    }
}

extension AppState {
    /// Shows the note if this is the moment and nothing else is going on. Otherwise it waits for the next one.
    func thankIfDue(_ moment: ThankYouNote.Moment, isFirstLaunch: Bool) {
        guard ThankYouNote.isDue(moment, defaults: defaults, isFirstLaunch: isFirstLaunch), mayInterrupt else { return }
        ThankYouNote.markShown(defaults: defaults)
        showThankYou()
    }
}

@MainActor
final class ThankYouWindowController: NSObject, NSWindowDelegate {
    static let shared = ThankYouWindowController()
    private var window: NSWindow?

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        if window == nil {
            let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 400),
                                     styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "A Note from Divas"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: ThankYouView(close: { [weak self] in
                self?.window?.close()
            }))
            window.center()
            window.delegate = self
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct ThankYouView: View {
    var close: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "heart.fill").font(.title).foregroundStyle(.pink).accessibilityHidden(true)
                Text("Thank you").font(.title.bold())
            }.padding(.bottom, 4)

            Text("Thank you for using Phone Mirror. It truly means a lot to me.")
                .font(.title3)
            Text("I’m Divas, and I make this app on my own. I built it because I wanted my Android phone on my Mac, and knowing that it’s useful to you too is the best part of making it.")
            Text("If something doesn’t work, or there’s something you wish it could do, write to me. I read every message.")
            Text("Divas")
                .font(.system(.title3, design: .serif).italic())
                .padding(.top, 2)

            Divider().padding(.top, 6)
            HStack {
                Button("Write to Me") { NSWorkspace.shared.open(ThankYouNote.contact) }
                ShareButton().fixedSize()
                Spacer(minLength: 12)
                // Not with Return: the note opens by itself, and somebody may be typing in another app.
                Button("Close", action: close)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.cancelAction)
            }
            .padding(.top, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 460)
        .mirrorBackground()
    }
}

/// "Tell a Friend…": the Mac's own share menu (Messages, Mail, AirDrop, …) with the website's link.
/// The app itself sends nothing; the person picks where it goes.
private struct ShareButton: NSViewRepresentable {
    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "Tell a Friend…", target: context.coordinator,
                              action: #selector(Coordinator.share(_:)))
        button.bezelStyle = .push
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject {
        @objc func share(_ sender: NSButton) {
            let items: [Any] = ["Phone Mirror puts your Android phone on your Mac:", ThankYouNote.website]
            NSSharingServicePicker(items: items).show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }
}
