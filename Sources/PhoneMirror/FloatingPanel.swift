import SwiftUI

/// Small panels that lie above the other windows and never take the keyboard: the countdown and the
/// little preview after a screenshot. Whoever is typing keeps typing.
@MainActor
enum FloatingPanel {
    static func make<Content: View>(_ content: Content, title: String) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = title
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: content)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        return panel
    }
}

/// Words for VoiceOver, said right away. Silent when VoiceOver is off.
@MainActor
enum Announcement {
    static func say(_ words: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled, let app = NSApp else { return }
        NSAccessibility.post(element: app.mainWindow ?? app.windows.first ?? app, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

private struct FloatingSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(opaque ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.regularMaterial), in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.12), lineWidth: 0.8).allowsHitTesting(false))
            .clipShape(shape)
    }
}

extension View {
    /// The see-through ground of the floating panels.
    func floatingSurface(radius: CGFloat = 16) -> some View { modifier(FloatingSurface(radius: radius)) }
}

/// A plain small button. Drawn by hand, because macOS greys out its own in a window without the keyboard.
struct QuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label.font(.system(size: 12, weight: .medium)).lineLimit(1)
            .padding(.horizontal, 11).frame(height: 26)
            .background(.primary.opacity(configuration.isPressed ? 0.2 : 0.09), in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0), lineWidth: 1))
            .contentShape(shape).opacity(enabled ? 1 : 0.45)
    }
}
