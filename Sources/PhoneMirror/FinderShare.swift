import AppKit

/// "Send to Android" in Finder's right-click menu, and "Send Text to Android" for a selected text or link in
/// other apps. Both open the Send to Phone window with the things in it and the phone's name on the
/// button: nothing is sent before somebody clicks there.
///
/// They are macOS Services (NSServices in Info.plist): the one way into these menus that needs neither a
/// permission nor a paid developer account. macOS gives the app exactly what is selected, and only at that moment.
/// It also starts the app when it isn't running. Folders aren't offered, because the phone's Quick Share
/// can't take them. People can hide the two, or give them keys, in System Settings → Keyboard → Keyboard Shortcuts →
/// Services. (That is also why the app has no shortcut of its own for "send the selected text": seeing what is
/// selected in another app would need the Accessibility permission.)
@MainActor
final class SendServices: NSObject {
    private let handOver: (HandOver) -> Void

    init(handOver: @escaping (HandOver) -> Void) { self.handOver = handOver }

    /// Which version of the menu entries macOS was told about, see `register`.
    static let versionKey = "servicesVersion"

    func register(defaults: UserDefaults) {
        NSApp.servicesProvider = self
        // macOS looks for new entries when somebody logs in. After an update it is asked to look now, once.
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        guard let build, Bundle.main.bundleURL.pathExtension == "app", defaults.string(forKey: Self.versionKey) != build else { return }
        defaults.set(build, forKey: Self.versionKey)
        NSUpdateDynamicServices()
    }

    /// The names of these two are in Info.plist (NSMessage).
    @objc(sendFilesToPhone:userData:error:)
    func sendFilesToPhone(_ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        let found = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        // As paths: Finder hands over references that would follow a file when it is moved.
        let files = found.map { URL(fileURLWithPath: $0.path) }
        guard !files.isEmpty else {
            error?.pointee = "There was no file to send."
            return
        }
        pass(.files(files))
    }

    @objc(sendTextToPhone:userData:error:)
    func sendTextToPhone(_ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        let text = board.string(forType: .string) ?? board.string(forType: .URL) ?? ""
        guard !text.allSatisfy(\.isWhitespace) else {
            error?.pointee = "There was no text to send."
            return
        }
        pass(.text(text))
    }

    /// The other app waits until the method returns, so the window opens afterwards.
    private func pass(_ handed: HandOver) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.handOver(handed) } }
    }
}
