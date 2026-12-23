import AppKit
import SwiftUI

/// A few words that say what a shortcut or a toolbar button just did ("Copied from Pixel 8"), low on the
/// screen for a moment. Without it nobody would know whether something without a window has worked. It never
/// takes the keyboard, a click goes through it to what is behind (unless it has a button), and it never
/// shows what was copied. VoiceOver reads it out.
struct ActionNotice: Equatable {
    var symbol: String
    var title: String
    var detail = ""
    var isProblem = false
    /// It says that something is going on; the next notice replaces it.
    var isWorking = false
    var button: String?
}

@MainActor
final class ActionNoticePanel {
    static let shared = ActionNoticePanel()
    private var panel: NSPanel?
    private var hiding: Task<Void, Never>?

    func show(_ notice: ActionNotice, action: (() -> Void)? = nil) {
        hiding?.cancel()
        panel?.orderOut(nil)
        let panel = Self.makePanel(notice) { [weak self] in
            self?.hide()
            action?()
        }
        self.panel = panel
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let room = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: room.midX - panel.frame.width / 2, y: room.minY + min(90, room.height * 0.1)))
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        fade(panel, to: 1)
        Self.announce(notice)
        guard !notice.isWorking else { return }
        let seconds = notice.button != nil ? 12 : notice.isProblem ? 6 : 2.6
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.hide() }
        }
    }

    func hide() {
        hiding?.cancel()
        guard let panel else { return }
        self.panel = nil
        fade(panel, to: 0) { panel.orderOut(nil) }
    }

    private func fade(_ panel: NSPanel, to value: CGFloat, then: (@MainActor () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            panel.animator().alphaValue = value
        } completionHandler: {
            MainActor.assumeIsolated { then?() }
        }
    }

    private static func announce(_ notice: ActionNotice) {
        let words = [notice.title, notice.detail].filter { !$0.isEmpty }.joined(separator: ". ")
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    static func makePanel(_ notice: ActionNotice, action: @escaping () -> Void) -> NSPanel {
        let host = NSHostingView(rootView: ActionNoticeView(notice: notice, action: action))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = notice.button == nil
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        return panel
    }
}

struct ActionNoticeView: View {
    let notice: ActionNotice
    let action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    /// As wide as the longer line, but never wider than is comfortable to read: then the words wrap.
    private var textWidth: CGFloat {
        let title = (notice.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13.5, weight: .semibold)]).width
        let detail = (notice.detail as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
        return min(max(title, detail).rounded(.up) + 2, 330)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        HStack(spacing: 12) {
            Group {
                if notice.isWorking {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: notice.symbol).font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(notice.isProblem ? .orange : .blue)
                }
            }.frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(3)
                if !notice.detail.isEmpty {
                    Text(notice.detail).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }.frame(width: textWidth, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            if let button = notice.button {
                Button(button, action: action).padding(.leading, 6).fixedSize()
            }
        }
        .padding(.vertical, 12).padding(.leading, 14).padding(.trailing, 18)
        .fixedSize()
        .background {
            if opaque { shape.fill(Color(nsColor: .windowBackgroundColor)) } else { shape.fill(.regularMaterial) }
        }
        .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.12), lineWidth: 0.8))
        .clipShape(shape)
    }
}
