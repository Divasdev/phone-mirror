import SwiftUI

/// "Support Phone Mirror" (the owner's decision of 2026-12-23): a button right below Mirror Phone,
/// and a small card that comes up once a day, in front of the other apps, when something has just
/// worked: a mirror that ran for a while, an app window, a transfer. Nothing in the app is locked.
///
/// The app never touches a payment. It opens one fixed page at Razorpay in the browser, with the
/// chosen amount filled in. So it can't know whether somebody paid either: the next time the card is
/// due it asks that first, and a click on "Yes" or "I've already supported" ends the cards for good.
@MainActor
final class SupportAsk: ObservableObject {
    /// What the card shows.
    enum Step: Equatable {
        case ask     // the amounts
        case check   // the page was opened the last time: did it work?
        case thanks
    }

    nonisolated static let page = URL(string: "https://pages.razorpay.com/phonemirror")!
    /// In rupees. The page itself takes any amount from 29 to 5000.
    nonisolated static let amounts = [49, 99, 199]
    nonisolated static let suggested = 99

    // UserDefaults keys
    static let askedKey = "supportAskedDay"    // the last day the card came up ("2026-12-23")
    static let openedKey = "supportPageOpened" // the page was opened; how it went isn't known yet
    static let supporterKey = "supporter"      // the person said that they have supported

    @Published private(set) var isSupporter: Bool
    @Published private(set) var step: Step
    @Published var amount = SupportAsk.suggested
    /// Makes the heart on the card beat once more.
    @Published fileprivate(set) var beat = 0

    private let defaults: UserDefaults
    private let now: () -> Date
    private let open: (URL) -> Void

    init(defaults: UserDefaults, step: Step = .ask, now: @escaping () -> Date = Date.init,
         open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.defaults = defaults
        self.step = step
        self.now = now
        self.open = open
        isSupporter = defaults.bool(forKey: Self.supporterKey)
    }

    /// Nobody is asked before the app has worked for them. The thank-you note marks that moment.
    var isOffered: Bool { defaults.bool(forKey: ThankYouNote.shownKey) }

    /// May the card come up by itself? Once a day at most, and never for somebody who has supported.
    var isDue: Bool {
        isOffered && !isSupporter && defaults.string(forKey: Self.askedKey) != UsageCount.day(now())
    }

    /// The card is about to be shown: that was it for today.
    func begin() {
        defaults.set(UsageCount.day(now()), forKey: Self.askedKey)
        amount = Self.suggested
        step = defaults.bool(forKey: Self.openedKey) ? .check : .ask
    }

    /// The payment page with the amount filled in. Only the amounts above are ever put in the address.
    nonisolated static func address(for amount: Int) -> URL {
        let amount = amounts.contains(amount) ? amount : suggested
        return page.appending(queryItems: [URLQueryItem(name: "amount", value: String(amount))])
    }

    func openPage(amount: Int = SupportAsk.suggested) {
        open(Self.address(for: amount))
        if !isSupporter { defaults.set(true, forKey: Self.openedKey) }
    }

    /// "Yes, It Did" or "I've already supported".
    func hasSupported() {
        isSupporter = true
        defaults.set(true, forKey: Self.supporterKey)
        defaults.removeObject(forKey: Self.openedKey)
        step = .thanks
        beat += 1
    }

    /// "Not Yet": back to the amounts.
    func notYet() {
        defaults.removeObject(forKey: Self.openedKey)
        step = .ask
    }
}

extension AppState {
    /// Something has just worked for the person. A second later, when the window that closed is out of
    /// the way, the card comes up if it is due and nothing else is going on.
    func somethingWorked() {
        guard support.isDue else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            guard support.isDue, isCalm else { return }
            showSupportCard(support)
        }
    }

    /// No mirror, no transfer, no problem to solve, and none of the app's other windows that want an answer.
    var isCalm: Bool {
        isFreeToUpdate && reconnecting == nil && lastError == nil
            && !ThankYouWindowController.shared.isVisible && !UpdateWindowController.shared.isVisible
            && !SetupWindowController.shared.isVisible && !PairingWindowController.shared.isVisible
    }
}

// MARK: - The window

/// Shows the card in front of all other apps, also over a full-screen one. It does NOT take the
/// keyboard away: whoever is typing keeps typing, and no key press can click a button on it.
@MainActor
final class SupportCard {
    static let shared = SupportCard()
    private var panel: NSPanel?

    var isVisible: Bool { panel?.isVisible ?? false }

    func show(_ support: SupportAsk) {
        guard !isVisible else { return }
        support.begin()
        let panel = Self.makePanel(support) { [weak self] in self?.close() }
        self.panel = panel
        let mouse = NSEvent.mouseLocation
        if let screen = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? .main)?.visibleFrame {
            panel.setFrameOrigin(Self.origin(for: panel.frame.size, in: screen))
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            panel.animator().alphaValue = 1
        }
        support.beat += 1
    }

    func close() {
        panel?.close()
        panel = nil
    }

    static func makePanel(_ support: SupportAsk, close: @escaping () -> Void) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 400),
                            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = "Support Phone Mirror"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: SupportCardView(support: support, close: close, resized: { [weak panel] in
            // Once SwiftUI has laid out the new words: same top edge, new height.
            DispatchQueue.main.async { if let panel { fit(panel) } }
        }))
        host.safeAreaRegions = [] // the card reaches up behind the (invisible) title bar
        panel.contentView = host
        fit(panel)
        return panel
    }

    private static func fit(_ panel: NSPanel) {
        guard let host = panel.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize, old = panel.frame
        panel.setFrame(NSRect(x: old.midX - size.width / 2, y: old.maxY - size.height, width: size.width, height: size.height),
                       display: true)
    }

    /// The middle of the screen, a little higher than halfway, where macOS puts its own questions.
    nonisolated static func origin(for size: NSSize, in screen: NSRect) -> NSPoint {
        let free = NSSize(width: max(0, screen.width - size.width), height: max(0, screen.height - size.height))
        return NSPoint(x: (screen.minX + free.width / 2).rounded(), y: (screen.minY + free.height * 0.58).rounded())
    }
}

// MARK: - What it looks like

private extension Color {
    /// Dark enough for white words on it.
    static let support = Color(red: 0.82, green: 0.12, blue: 0.40)
}

struct SupportCardView: View {
    @ObservedObject var support: SupportAsk
    var close: () -> Void = {}
    var resized: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(spacing: 14) {
            badge
            switch support.step {
            case .ask:    ask
            case .check:  check
            case .thanks: thanks
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 26).padding(.top, 34).padding(.bottom, 20)
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
        .mirrorBackground()
        .onChange(of: support.step) { _, _ in resized() }
    }

    private var badge: some View {
        PhonePortrait(height: 68)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "heart.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .symbolEffect(.bounce, value: support.beat).symbolEffectsRemoved(still)
                    .frame(width: 32, height: 32)
                    .background(Color.support.gradient, in: Circle())
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    .offset(x: 16, y: 6)
            }
            .accessibilityHidden(true)
    }

    private func words(_ title: String, _ text: String) -> some View {
        VStack(spacing: 7) {
            Text(title).font(.system(size: 19, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text(text).font(.system(size: 13)).lineSpacing(2).foregroundStyle(.primary.opacity(0.78))
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var ask: some View {
        words("Support Phone Mirror",
              "Hi, I’m Divas. I make this app on my own. If it just helped you, a little support helps me keep making it better.")
        HStack(spacing: 8) {
            ForEach(SupportAsk.amounts, id: \.self) { amount in chip(amount) }
        }
        VStack(spacing: 8) {
            Button {
                support.openPage(amount: support.amount)
                close()
            } label: {
                Label("Support with ₹\(String(support.amount))", systemImage: "heart.fill")
            }
            .buttonStyle(SupportStyle(filled: true))
            .help("Opens the payment page (Razorpay) in your browser")
            Button("Not Today", action: close).buttonStyle(SupportStyle(filled: false))
        }
        Button { support.hasSupported() } label: {
            Text("I’ve already supported").font(.callout).underline().contentShape(Rectangle())
        }
        .buttonStyle(ControlPress()).foregroundStyle(.secondary)
        .help("Ends this daily reminder")
    }

    @ViewBuilder private var check: some View {
        words("Did Your Support Go Through?",
              "I can’t see payments from inside the app, so I have to ask. If it worked: thank you. It really means a lot to me.")
        VStack(spacing: 8) {
            Button { support.hasSupported() } label: { Label("Yes, It Did", systemImage: "heart.fill") }
                .buttonStyle(SupportStyle(filled: true))
            Button("Not Yet") { support.notYet() }.buttonStyle(SupportStyle(filled: false))
        }
    }

    @ViewBuilder private var thanks: some View {
        words("Thank You!", "You’re helping me keep Phone Mirror going. I won’t ask again on this Mac.")
        Button("Close", action: close).buttonStyle(SupportStyle(filled: false))
    }

    private func chip(_ amount: Int) -> some View {
        let chosen = support.amount == amount
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button { support.amount = amount } label: {
            Text(verbatim: "₹\(amount)").font(.system(size: 14, weight: .semibold)).monospacedDigit()
                .frame(maxWidth: .infinity).frame(height: 36)
                .background(chosen ? AnyShapeStyle(Color.support.opacity(0.2)) : AnyShapeStyle(.primary.opacity(0.05)), in: shape)
                .overlay(shape.strokeBorder(chosen ? AnyShapeStyle(Color.support) : AnyShapeStyle(.primary.opacity(0.12)),
                                            lineWidth: chosen ? 1.5 : 1))
                .contentShape(shape)
        }
        .buttonStyle(ControlPress())
        .accessibilityLabel("\(amount) rupees").accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The card's wide buttons. Drawn by hand, because macOS greys out its own while a window doesn't have the keyboard.
private struct SupportStyle: ButtonStyle {
    let filled: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        configuration.label
            .font(.system(size: 14, weight: filled ? .semibold : .medium))
            .foregroundStyle(filled ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(maxWidth: .infinity).frame(height: filled ? 40 : 34)
            .background(filled ? AnyShapeStyle(Color.support.gradient) : AnyShapeStyle(.primary.opacity(0.07)), in: shape)
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// The button right below Mirror Phone. Smaller and calmer than that one, so nobody hits it by mistake.
struct SupportButton: View {
    @ObservedObject var support: SupportAsk
    /// Called after the page was opened (the panel floats above the browser, so it has to go away).
    let opened: () -> Void

    var body: some View {
        if support.isOffered {
            Button {
                support.openPage()
                opened()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "heart.fill").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.pink).accessibilityHidden(true)
                    Text(support.isSupporter ? "Thank You for Your Support" : "Support Phone Mirror")
                        .font(.system(size: 13, weight: .medium))
                }
                .frame(maxWidth: .infinity).frame(height: 32)
                .background(.pink.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(PanelPress())
            .help(support.isSupporter ? "Opens the payment page again, if you’d like to support once more"
                                      : "Opens the payment page (Razorpay) in your browser")
            .padding(.top, 8)
        }
    }
}
