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
            With the cable: use one that carries data, not only power. Unlock the phone, and check that USB debugging is \
            on in Developer options. On a Samsung, is it greyed out? Switch off Settings → Security and privacy → Auto \
            Blocker first.
            Without it: the phone and this Mac need the same Wi-Fi, and Wireless debugging has to be on in \
            Developer options. Restarting the phone usually switches it off. If you used “Go Wireless”, plug in the \
            cable once and click it again.
            """ + (looksBlockedByMacOS(details)
                   ? "\nmacOS may also be blocking it: allow Phone Mirror in System Settings → Privacy & Security → Local Network." : ""),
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

    /// adb's words when macOS refused to let it reach an address on the local network. macOS 14 doesn't ask about
    /// that and has no such settings page: there it really is the network.
    static func looksBlockedByMacOS(_ adbOutput: String) -> Bool {
        guard #available(macOS 15, *) else { return false }
        return adbOutput.localizedCaseInsensitiveContains("No route to host")
    }

    static let toolsMissing = FriendlyError(
        title: "A part of Phone Mirror is missing.",
        advice: "Download Phone Mirror again from phonemirror.in and replace the copy in your Applications folder. Your settings stay.",
        details: "No scrcpy, no adb: the copies inside the app are missing or were changed, and there are none in /opt/homebrew.")

    static func controlRefused(details: String) -> FriendlyError {
        FriendlyError(
            title: "The phone blocked mouse/keyboard control.",
            advice: "On a Xiaomi, POCO or Redmi phone, turn on “USB debugging (Security settings)” in Developer options (it needs a SIM and a Mi account sign-in). Then restart the phone and mirror again.",
            details: details)
    }

    /// scrcpy's line for a click or key that Android refused. It shows the picture and carries on, so waiting for its
    /// end would leave the person with a mirror that ignores every click.
    static func saysControlIsRefused(_ line: String) -> Bool { line.contains("INJECT_EVENTS permission") }

    /// Turn scrcpy's output into a helpful message.
    static func fromScrcpy(exitCode: Int32, output: String) -> FriendlyError {
        let text = output.lowercased()

        if text.contains("unauthorized") {
            return .unauthorized(details: output)
        }
        if text.contains("injecting input") || text.contains("inject_events") || text.contains("securityexception") {
            return .controlRefused(details: output)
        }
        if text.contains("recording failed to") {
            return FriendlyError(
                title: "The recording stopped, and the mirror with it.",
                advice: "The video couldn’t be saved. Your Mac’s disk may be full, or the folder for recordings can’t be used. Make some room or choose another folder in Settings → Tools, then try again.",
                details: output)
        }
        // Only when it is the phone that isn't there: "Main display not found" is something else.
        if text.contains("could not find any adb device") || text.contains("could not find adb device") || text.contains("no devices")
            || text.contains("device offline") || text.contains("could not be connected (state=")
            || text.range(of: #"device (\S+ )?not found"#, options: .regularExpression) != nil {
            return .phoneNotFound(details: output)
        }
        if ScrcpyOutput.lostConnection(exitCode: exitCode, output: output) {
            return FriendlyError(
                title: "The connection to your phone was lost.",
                advice: "The cable was unplugged or Wi-Fi dropped. Reconnect and click “Mirror Phone” again.",
                details: output)
        }
        return FriendlyError(
            title: "Mirroring stopped unexpectedly.",
            advice: "Try unplugging and replugging the cable, or choose “Low latency” under Video quality. Click “Show Details” to see the technical message.",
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
