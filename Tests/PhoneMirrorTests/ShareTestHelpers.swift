import AppKit
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable @preconcurrency import PhoneMirror

/// What the tests of the files and sharing features have in common. Nothing here touches the real clipboard,
/// the real folders or the screen's front.

/// A clipboard of the test's own. The real one is never touched.
@MainActor
func ownPasteboard() -> NSPasteboard { NSPasteboard(name: .init("phonemirror-tests-\(UUID().uuidString)")) }

/// Quick Look without its window.
@MainActor
final class PretendPanel {
    var isOpen = false, reloads = 0, refreshes = 0
    var panel: PhonePreviews.Panel {
        .init(isOpen: { self.isOpen }, open: { self.isOpen = true }, close: { self.isOpen = false },
              reload: { self.reloads += 1 }, refresh: { self.refreshes += 1 })
    }
}

/// Pictures for the tests: coloured bars, made here, saved the way a phone's camera saves them.
enum TestPicture {
    static func draw(_ width: Int, _ height: Int, hue: CGFloat = 0.55) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for step in 0..<12 {
            let share = CGFloat(step) / 12
            context.setFillColor(NSColor(calibratedHue: (hue + share * 0.18).truncatingRemainder(dividingBy: 1),
                                         saturation: 0.7 - share * 0.4, brightness: 0.55 + share * 0.4, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: CGFloat(height) * share, width: CGFloat(width), height: CGFloat(height) / 12 + 1))
        }
        context.setFillColor(CGColor(red: 1, green: 0.93, blue: 0.75, alpha: 1))
        context.fillEllipse(in: CGRect(x: CGFloat(width) * 0.58, y: CGFloat(height) * 0.55, width: CGFloat(width) * 0.2, height: CGFloat(width) * 0.2))
        return context.makeImage()!
    }

    static func file(_ type: UTType, _ width: Int, _ height: Int, hue: CGFloat = 0.55, orientation: Int = 1, small: Bool = true) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, draw(width, height, hue: hue),
                                   [kCGImageDestinationEmbedThumbnail: small, kCGImagePropertyOrientation: orientation,
                                    kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// The colour in the middle of one of the four quarters, as (red, green, blue).
    static func colour(of image: CGImage, x: CGFloat, y: CGFloat) -> [Int] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: -CGFloat(image.width) * x, y: -CGFloat(image.height) * y,
                                       width: CGFloat(image.width), height: CGFloat(image.height)))
        return pixel.prefix(3).map(Int.init)
    }
}

/// A dice that always rolls the same, so that a failure can be repeated.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

func listed(_ listing: FolderListing) -> [PhoneFile]? {
    if case .files(let files, _) = listing { return files }
    return nil
}

/// Waits until something is true. How long that may take is the test's own time limit and nothing else: in a full
/// run hundreds of tests share the main thread, and each of them may wait a while for its turn. When the limit
/// is over the test ends here, because going on could crash and take all the others with it.
@MainActor
func soon(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    while !condition() {
        do { try await Task.sleep(for: .milliseconds(20)) } catch {
            Issue.record("This never happened.", sourceLocation: sourceLocation)
            throw error
        }
    }
}

/// A window for a picture, behind everything else on the screen.
@MainActor
func pictureWindow<V: View>(_ view: V, title: String, size: NSSize? = nil, style: NSWindow.StyleMask = [.titled, .closable, .resizable]) -> NSWindow {
    let host = NSHostingView(rootView: view)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size ?? NSSize(width: 400, height: 300)), styleMask: style, backing: .buffered, defer: false)
    window.title = title
    window.isReleasedWhenClosed = false
    switch ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOT_LOOK"] {
    case "light": window.appearance = NSAppearance(named: .aqua)
    case "dark":  window.appearance = NSAppearance(named: .darkAqua)
    default:      break
    }
    window.contentView = host
    window.setContentSize(size ?? host.fittingSize)
    window.orderBack(nil)
    return window
}

/// For tests that calculate or wait for a while: not on one of the few threads that all tests share.
func onItsOwnThread<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { done in
        DispatchQueue.global(qos: .utility).async { done.resume(with: Result { try work() }) }
    }
}
