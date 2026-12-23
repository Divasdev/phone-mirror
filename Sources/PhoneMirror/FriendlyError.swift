import AppKit

/// A plain-English error: what went wrong, what to check, and the raw
/// technical output (shown only if you click "Show Details").
struct FriendlyError {
    var title: String
    var advice: String
    var details: String = ""
    /// A way out that the message can offer as its main button, e.g. "Open in Mirror".
    var wayOut: (title: String, action: @MainActor () -> Void)?

    // MARK: Common messages

    static func phoneNotFound(details: String = "") -> FriendlyError {
        FriendlyError(
            title: "Phone not found.",
            advice: """
            Check:
            • Plug in the USB cable, or
            • Make sure the Mac and phone are on the same Wi-Fi, and
            • USB debugging is still ON in Developer options.
            If you rebooted the phone, plug in the cable and click “Go Wireless” again.
            """,
            details: details)
    }

    static func unauthorized(details: String = "") -> FriendlyError {
        FriendlyError(
            title: "Your phone is waiting for permission.",
            advice: "Unlock your phone and tap “Allow” on the “Allow USB debugging?” popup (tick “Always allow from this computer”). Then try again.",
            details: details)
    }

    /// macOS asks once whether an app may "find devices on your local network". Without that,
    /// every connection to the phone's Wi-Fi address fails with "No route to host", which says
    /// nothing useful to a person.
    static func localNetworkBlocked(details: String = "") -> FriendlyError {
        FriendlyError(
            title: "macOS is blocking the connection to your phone.",
            advice: """
            Open System Settings → Privacy & Security → Local Network and switch Phone Mirror on. \
            If it is already on, switch it off and on again. Then click “Go Wireless” once more.
            The cable still works in the meantime.
            """,
            details: details)
    }

    /// adb's words when macOS refused to let it reach an address on the local network.
    static func looksBlockedByMacOS(_ adbOutput: String) -> Bool {
        adbOutput.localizedCaseInsensitiveContains("No route to host")
    }

    static let toolsMissing = FriendlyError(
        title: "scrcpy or adb is missing.",
        advice: """
        Phone Mirror only runs these tools from Homebrew (/opt/homebrew).
        Install them with:
          brew install scrcpy
          brew install --cask android-platform-tools
        """)

    /// Turn scrcpy's output into a helpful message.
    static func fromScrcpy(exitCode: Int32, output: String) -> FriendlyError {
        let text = output.lowercased()

        if text.contains("unauthorized") {
            return .unauthorized(details: output)
        }
        if text.contains("injecting input") || text.contains("inject_events") || text.contains("securityexception") {
            return FriendlyError(
                title: "The phone blocked mouse/keyboard control.",
                advice: "On Xiaomi/POCO phones, turn ON “USB debugging (Security settings)” in Developer options (it needs a SIM and a Mi account sign-in), then restart mirroring.",
                details: output)
        }
        if text.contains("could not find any adb device") || text.contains("no devices")
            || text.contains("device offline") || text.contains("not found") {
            return .phoneNotFound(details: output)
        }
        if exitCode == 2 {
            return FriendlyError(
                title: "The connection to your phone was lost.",
                advice: "The cable was unplugged or Wi-Fi dropped. Reconnect and click “Mirror Phone” again.",
                details: output)
        }
        return FriendlyError(
            title: "Mirroring stopped unexpectedly.",
            advice: "Try unplugging and replugging the cable, or choose “Low latency (Wi-Fi)” under Video quality. Click “Show Details” to see scrcpy’s message.",
            details: output)
    }

    // MARK: Showing it

    /// Shows a native macOS alert with an optional "Show Details" button.
    @MainActor
    func present() {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = advice
        if let wayOut { alert.addButton(withTitle: wayOut.title) }
        alert.addButton(withTitle: wayOut == nil ? "OK" : "Not Now")
        if wayOut != nil { alert.buttons.last?.keyEquivalent = "\u{1b}" }
        if !details.isEmpty { alert.addButton(withTitle: "Show Details") }

        let first = wayOut == nil ? 0 : 1
        switch alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue {
        case 0 where wayOut != nil: wayOut?.action()
        case first + 1:             FriendlyError.showDetails(details)
        default:                    break
        }
    }

    /// A scrollable window with the raw technical output.
    @MainActor
    static func showDetails(_ text: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Details"
        alert.informativeText = "Technical output from adb/scrcpy (kept in memory only, never saved to disk):"

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 560, height: 260))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let textView = NSTextView(frame: scroll.bounds)
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.string = text.isEmpty ? "(no output)" : text
        textView.autoresizingMask = [.width]
        scroll.documentView = textView
        alert.accessoryView = scroll

        alert.addButton(withTitle: "Close")
        alert.runModal()
    }

    /// A simple "good news" alert.
    @MainActor
    static func info(_ title: String, _ message: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
