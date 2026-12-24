import AVFoundation
import Carbon.HIToolbox
import SwiftUI

/// Shows the picture of a `PhoneLink` and, when the link has `control`, sends clicks, drags, scrolling and
/// typing in it to the phone. A plain AppKit view, so any window can hold it.
/// The picture keeps its shape; what is left over stays see-through.
final class PhoneScreenView: NSView {
    private let screen = AVSampleBufferDisplayLayer()
    private(set) weak var link: PhoneLink?
    /// Clicks and keys go to the phone. Off for a picture that is only looked at.
    var isInteractive = true
    /// Called on the main thread when the picture's size or direction has changed.
    var onSize: ((CGSize) -> Void)?
    private(set) var pictureSize = CGSize.zero
    private var touching = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        screen.videoGravity = .resizeAspect
        layer?.addSublayer(screen)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("The phone’s screen")
    }
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isInteractive }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screen.frame = bounds
        CATransaction.commit()
    }

    /// Shows this link's picture from now on. Call it before `link.open()`.
    func show(_ link: PhoneLink) {
        self.link = link
        let renderer = screen.sampleBufferRenderer
        link.onFrame = { [weak link] frame in
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                renderer.flush()
                if !frame.isKey { link?.send(.resetVideo) }
            }
            renderer.enqueue(frame.sample)
        }
        link.onSize = { [weak self] size in
            self?.pictureSize = size
            self?.onSize?(size)
        }
    }

    /// Takes the last picture away.
    func clear() { screen.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil) }

    // MARK: From the view to the phone

    /// Where the picture is inside the view.
    static func pictureFrame(_ picture: CGSize, in bounds: CGRect) -> CGRect {
        guard picture.width > 0, picture.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        return AVMakeRect(aspectRatio: picture, insideRect: bounds)
    }

    /// A place in the view as a place in the picture; nil outside of it, unless a drag has to end somewhere.
    static func pointInPicture(_ point: CGPoint, picture: CGSize, bounds: CGRect, clamped: Bool = false) -> CGPoint? {
        let frame = pictureFrame(picture, in: bounds)
        guard frame.width > 0, clamped || frame.contains(point) else { return nil }
        return CGPoint(x: min(max((point.x - frame.minX) / frame.width * picture.width, 0), picture.width - 1),
                       y: min(max((point.y - frame.minY) / frame.height * picture.height, 0), picture.height - 1))
    }

    private func touch(_ action: PhoneCommand.Touch, _ event: NSEvent) {
        guard isInteractive, let link else { return }
        let place = convert(event.locationInWindow, from: nil)
        guard let point = Self.pointInPicture(place, picture: pictureSize, bounds: bounds, clamped: touching) else { return }
        touching = action != .up
        link.send(.touch(action, at: point, in: pictureSize))
    }

    override func mouseDown(with event: NSEvent) {
        if isInteractive { window?.makeFirstResponder(self) }
        touch(.down, event)
    }
    override func mouseDragged(with event: NSEvent) { if touching { touch(.move, event) } }
    override func mouseUp(with event: NSEvent) { if touching { touch(.up, event) } }
    /// Like in the mirror window: the right button is Back.
    override func rightMouseDown(with event: NSEvent) { if isInteractive { link?.send(.back(down: true)) } else { super.rightMouseDown(with: event) } }
    override func rightMouseUp(with event: NSEvent) { if isInteractive { link?.send(.back(down: false)) } else { super.rightMouseUp(with: event) } }

    override func scrollWheel(with event: NSEvent) {
        guard isInteractive, let link,
              let point = Self.pointInPicture(convert(event.locationInWindow, from: nil), picture: pictureSize, bounds: bounds) else { return }
        let amount = Self.scroll(event)
        if amount.dx != 0 || amount.dy != 0 { link.send(.scroll(amount, at: point, in: pictureSize)) }
    }

    /// How far the phone scrolls, the same as in the mirror window. Sideways Android counts the other way round, and one
    /// click of a mouse wheel turned slowly is only 0.1 for macOS, which the phone would hardly show: it counts as one.
    static func scroll(_ event: NSEvent) -> CGVector {
        func amount(_ value: CGFloat) -> CGFloat { event.hasPreciseScrollingDeltas ? value * 0.1 : value.rounded(.awayFromZero) }
        return CGVector(dx: -amount(event.scrollingDeltaX), dy: amount(event.scrollingDeltaY))
    }

    override func keyDown(with event: NSEvent) {
        guard isInteractive, let link, !event.modifierFlags.contains(.command) else { return super.keyDown(with: event) }
        if let key = Self.androidKey(Int(event.keyCode)) {
            link.send(.key(key, down: true, repeats: event.isARepeat ? 1 : 0))
            link.send(.key(key, down: false))
        } else if let text = event.characters, !text.isEmpty, !text.unicodeScalars.contains(where: { $0.value < 0x20 || (0xF700...0xF8FF).contains($0.value) }) {
            // The phone's key map only knows plain letters; everything else goes in through its clipboard.
            guard !text.allSatisfy(\.isASCII) else { return link.send(.type(text)) }
            link.onTypedPaste?(text)
            Task { _ = await link.setPhoneClipboard(text, pasting: true) }
        }
    }

    static func androidKey(_ code: Int) -> Int? {
        [kVK_Return: 66, kVK_ANSI_KeypadEnter: 66, kVK_Delete: 67, kVK_ForwardDelete: 112, kVK_Tab: 61, kVK_Escape: 4,
         kVK_UpArrow: 19, kVK_DownArrow: 20, kVK_LeftArrow: 21, kVK_RightArrow: 22, kVK_Home: 122, kVK_End: 123,
         kVK_PageUp: 92, kVK_PageDown: 93][code]
    }
}
