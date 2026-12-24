import CoreTransferable
import SwiftUI

/// The "Send to Phone" window. When a phone is connected, sending to that phone is the main thing: its name is on
/// the big button. The QR code, for any other phone, is folded away then, and in the middle when none is
/// connected. What the window does is in PhoneSending.swift.

@MainActor
final class SendWindowController: NSObject, NSWindowDelegate {
    static let shared = SendWindowController()
    private var window: NSWindow?

    /// - handed: what another part of the app, Finder or another app wants to send. It is only shown.
    func show(_ handed: HandOver? = nil) {
        if window == nil {
            let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: SendView.width, height: 480),
                                     styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Send to Phone"
            window.isReleasedWhenClosed = false
            window.paste = { PhoneSending.shared.paste(from: .general) }
            let host = NSHostingView(rootView: SendWindowContent { [weak self] in self?.fit($0) }.environmentObject(PhoneSending.shared))
            host.sizingOptions = [] // the window's size is set here, see `fit`
            window.contentView = host
            window.center()
            window.delegate = self
            // In front of the mirror too, also when that one is set to stay on top.
            window.level = .floating
            self.window = window
        }
        PhoneSending.shared.windowOpened()
        if let handed { PhoneSending.shared.take(handed) }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// Makes the window as tall as what it shows. Its top edge stays where it is.
    private func fit(_ height: CGFloat) {
        guard let window, height > 0, let room = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let titleBar = window.frame.height - window.contentLayoutRect.height
        let frame = Self.frame(for: height + titleBar, now: window.frame, room: room)
        guard abs(frame.height - window.frame.height) > 0.5 else { return }
        guard window.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            return window.setFrame(frame, display: true)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrame(frame, display: true)
        }
    }

    /// Never taller than the screen has room for (the contents scroll then), and never partly outside of it.
    nonisolated static func frame(for height: CGFloat, now: NSRect, room: NSRect) -> NSRect {
        var frame = now
        frame.size.height = min(height, room.height - 12).rounded()
        frame.origin.y = min(max(now.maxY - frame.height, room.minY + 6), room.maxY - frame.height)
        return frame
    }

    /// Closing the window ends a running transfer, so ask first.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard PhoneSending.shared.step.isBusy else { return true }
        let alert = NSAlert()
        alert.messageText = "Stop sending?"
        alert.informativeText = "Closing this window stops the transfer to your phone."
        alert.addButton(withTitle: "Keep Sending")
        alert.addButton(withTitle: "Stop")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        PhoneSending.shared.windowClosed()
        if PhoneSending.shared.hasSent { AppState.shared.somethingWorked() }
    }
}

/// The view, in a window that may be smaller than what it shows.
struct SendWindowContent: View {
    let resized: (CGFloat) -> Void

    var body: some View {
        ScrollView {
            SendView(hasBackground: false).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resized($0) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: SendView.width)
        .mirrorBackground()
        .modifier(SendDrop())
    }
}

/// Something dropped on the window: files, a link or a text.
enum DroppedThing: Transferable {
    case url(URL), text(String)

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (url: URL) in DroppedThing.url(url) })
        ProxyRepresentation(importing: { (text: String) in DroppedThing.text(text) })
    }

    static func handOver(_ things: [DroppedThing]) -> HandOver? {
        let files = things.compactMap { if case .url(let url) = $0, url.isFileURL { url } else { nil } }
        if !files.isEmpty { return .files(files) }
        let texts = things.map { thing in
            switch thing {
            case .url(let url):   return url.absoluteString
            case .text(let text): return text
            }
        }
        return texts.isEmpty ? nil : .text(texts.joined(separator: "\n"))
    }
}

struct SendDrop: ViewModifier {
    @EnvironmentObject private var sending: PhoneSending

    func body(content: Content) -> some View {
        content.dropDestination(for: DroppedThing.self) { things, _ in
            guard let handed = DroppedThing.handOver(things) else { return false }
            sending.take(handed)
            return true
        } isTargeted: { sending.dropping = $0 }
    }
}

struct SendView: View {
    static let width: CGFloat = 566
    var hasBackground = true
    @EnvironmentObject private var sending: PhoneSending
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 14) {
            switch sending.step {
            case .choosing:                             choosing
            case .connecting(let name):                 progress("Connecting to “\(name)”…", detail: sending.what)
            case .waiting(let name, let code):          waiting(name, code)
            case .sending(let name, let done, let total):
                progress("Sending \(sending.what) to “\(name)”…", detail: amount(done, total),
                         fraction: total > 0 ? Double(done) / Double(total) : 1)
            case .copying(let name, let line):
                let total = sending.totalBytes
                progress("Sending to “\(name)”…", detail: line, more: sending.copied.map { amount($0, total) },
                         fraction: sending.copied.flatMap { total > 0 ? Double($0) / Double(total) : nil })
            case .done(let name, let result):           done(name, result)
            }
        }
        .padding(24)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .animation(still ? nil : .easeOut(duration: 0.15), value: sending.dropping)
        .onChange(of: sending.step) { _, step in
            guard case .done(let name, let result) = step else { return }
            let words = PhoneSending.words(for: result, name: name, isText: sending.kind == .text)
            AccessibilityNotification.Announcement("\(words.title). \(words.detail)").post()
        }
        if hasBackground { content.mirrorBackground() } else { content }
    }

    private func amount(_ done: Int64, _ total: Int64) -> String {
        "\(ShareCard.size(min(done, total))) of \(ShareCard.size(total))" + (sending.timeLeft.map { " · \($0)" } ?? "")
    }

    // MARK: Choosing

    /// The code and the list are out: always when no phone is connected.
    private var showsOthers: Bool { sending.phones.isEmpty || sending.showsOthers || sending.phoneIsScanning }

    @ViewBuilder private var choosing: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Send to your phone").font(.title.bold()).accessibilityAddTraits(.isHeader)
            if sending.phones.isEmpty {
                Text("With the phone’s own Quick Share: same Wi-Fi, no cable, nothing to install.").foregroundStyle(.secondary)
            }
        }
        if let phone = sending.connected { phoneCard(phone) } else if !sending.phones.isEmpty { phoneChoice }
        Picker("What to send", selection: $sending.kind) {
            ForEach(PhoneSending.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented)
        if sending.phones.isEmpty {
            HStack(alignment: .top, spacing: 16) {
                things.frame(height: 238)
                qrCode(158).frame(width: 184)
            }
            question
            nearby
            notes
        } else {
            things.frame(height: thingsHeight)
            if sending.question != nil { question } else if let phone = sending.connected { sendButton(phone) }
            notes
            others
        }
    }

    /// Only as tall as it has to be, so that everything fits on a small screen.
    private var thingsHeight: CGFloat {
        if sending.kind == .text { return showsOthers ? 104 : 150 }
        if sending.files.isEmpty { return showsOthers ? 118 : 132 }
        // Half a row at the end says that there is more to scroll to.
        let count = CGFloat(sending.files.count), most: CGFloat = showsOthers ? 2 : 5
        return (count > most ? most - 0.5 : count) * 34 + 46
    }

    @ViewBuilder private var things: some View {
        Group {
            if sending.kind == .files { filePicker } else { textEntry }
        }.frame(maxWidth: .infinity)
    }

    @ViewBuilder private var notes: some View {
        if let note = sending.note {
            Label(note, systemImage: "info.circle.fill").font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: The connected phone

    private func phoneCard(_ phone: ConnectedPhone) -> some View {
        HStack(spacing: 13) {
            PhonePortrait(height: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(phone.name).font(.headline).lineLimit(1).truncationMode(.middle).help(phone.name)
                Label(Self.status(phone), systemImage: phone.isWireless ? "wifi" : "cable.connector")
                    .font(.callout).foregroundStyle(.secondary)
            }.accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if sending.phones.count > 1 {
                Menu("Change") {
                    ForEach(sending.phones) { other in
                        Button { sending.choose(other) } label: {
                            if other.serial == phone.serial { Image(systemName: "checkmark") }
                            Text(Self.title(other))
                        }
                    }
                }.fixedSize().accessibilityLabel("Change the phone")
            }
        }.padding(.horizontal, 14).padding(.vertical, 10).mirrorGroup()
    }

    static func status(_ phone: ConnectedPhone) -> String {
        (phone.isWireless ? "Connected over Wi-Fi" : "Connected by cable")
            + (phone.isDark ? " · mirrored, its screen stays dark" : phone.isMirrored ? " · mirrored" : "")
    }

    static func title(_ phone: ConnectedPhone) -> String { "\(phone.name) (\(phone.isWireless ? "Wi-Fi" : "cable"))" }

    /// Several phones are connected and none of them is the one that was shown before.
    private var phoneChoice: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(sending.lost.map { "“\($0.name)” was disconnected. Which phone do you want to send to?" } ?? "Which phone do you want to send to?")
                .font(.headline).fixedSize(horizontal: false, vertical: true)
            ForEach(sending.phones) { phone in
                HStack(spacing: 10) {
                    Image(systemName: "smartphone").font(.system(size: 16)).foregroundStyle(.blue).frame(width: 22).accessibilityHidden(true)
                    Text(Self.title(phone)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose") { sending.choose(phone) }.accessibilityLabel("Choose \(Self.title(phone))")
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).mirrorGroup()
    }

    private func sendButton(_ phone: ConnectedPhone) -> some View {
        VStack(spacing: 8) {
            Button { sending.sendToConnectedPhone(phone) } label: {
                Label(buttonTitle(phone), systemImage: sending.direct == .openLink ? "safari" : "arrow.up")
                    .lineLimit(1).truncationMode(.middle).padding(.horizontal, 14)
            }
            .buttonStyle(MirrorButtonStyle())
            // Return starts a new line while a text is written.
            .keyboardShortcut(.return, modifiers: sending.kind == .text ? .command : [])
            .disabled(sending.direct == nil)
            HStack(spacing: 10) {
                Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if sending.direct == .openLink {
                    Button("Copy to Its Clipboard Instead") { sending.sendToConnectedPhone(phone, as: .copyText) }
                        .buttonStyle(.link).font(.callout)
                }
            }.frame(maxWidth: .infinity)
        }
    }

    private func buttonTitle(_ phone: ConnectedPhone) -> String {
        switch sending.direct {
        case .openLink?: return "Open Link on \(phone.name)"
        case .copyText?: return "Copy to \(phone.name)’s Clipboard"
        default:         return "Send to \(phone.name)"
        }
    }

    private var hint: String {
        switch sending.direct {
        case .copy?:     return "Goes to the phone’s Downloads folder. Nothing to tap there: it can stay in your pocket."
        case .openLink?: return "Opens in the phone’s browser."
        case .copyText?: return "Then touch and hold a text field on the phone and tap Paste."
        case nil:        return sending.kind == .files ? "Add files first: drop them here, or press ⌘V." : sending.textIsTooLong ? "This text is too long for the phone’s clipboard." : "A link opens on the phone, a text goes on its clipboard."
        }
    }

    // MARK: Files and texts

    private var filePicker: some View {
        VStack(spacing: 0) {
            if sending.files.isEmpty || sending.dropping {
                VStack(spacing: 9) {
                    Image(systemName: sending.dropping ? "arrow.down.doc.fill" : "arrow.up.doc")
                        .font(.system(size: 28, weight: .medium)).foregroundStyle(.blue).scaleEffect(sending.dropping && !still ? 1.15 : 1)
                    Text(sending.dropping ? (sending.files.isEmpty ? "Let go to add" : "Let go to add to the \(filesLine)") : "Drop files here").font(.headline)
                    if !sending.dropping { Button("Choose Files…", action: choose) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(sending.files, id: \.self) { url in fileRow(url) }
                    }.padding(.vertical, 2)
                }
                Divider()
                HStack {
                    Text("\(filesLine) · \(ShareCard.size(sending.totalBytes))")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear") { sending.clear() }
                    Button("Add…", action: choose)
                }.controlSize(.small).padding(.horizontal, 12).frame(height: 40)
            }
        }
        .modifier(DropSurface(isTarget: sending.dropping))
    }

    private var filesLine: String { sending.files.count == 1 ? "1 file" : "\(sending.files.count.formatted()) files" }

    private func fileRow(_ url: URL) -> some View {
        HStack(spacing: 9) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 22, height: 22)
                .accessibilityHidden(true)
            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.lastPathComponent)
            Spacer(minLength: 4)
            Text(ShareCard.size(sending.size(of: url))).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            Button { sending.remove(url) } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 25, height: 34).contentShape(Rectangle())
            }
                .buttonStyle(.plain).padding(.trailing, -6).accessibilityLabel("Remove \(url.lastPathComponent)")
        }.padding(.horizontal, 12).frame(height: 34)
    }

    private var textEntry: some View {
        VStack(spacing: 0) {
            TextEditor(text: $sending.text)
                .font(.body).scrollContentBackground(.hidden).padding(.horizontal, 10).padding(.top, 10)
                .overlay(alignment: .topLeading) {
                    if sending.text.isEmpty {
                        Text(sending.dropping ? "Let go to add" : "Type or paste a text or a link").foregroundStyle(.tertiary)
                            .padding(.leading, 15).padding(.top, 10).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("Text or link to send")
            Divider()
            HStack(spacing: 8) {
                Text(sending.text.isEmpty ? "" : SmartClipboard.size(sending.text)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                if sending.textIsTooLong { Button("Send as a File") { sending.makeTextAFile() } }
                if !sending.text.isEmpty { Button("Clear") { sending.clear() } }
                // The system's own button: macOS knows that the person asked for it, so it doesn't ask again.
                PasteButton(payloadType: String.self) { texts in
                    sending.text += texts.joined(separator: "\n")
                }.labelStyle(.titleAndIcon)
            }.controlSize(.small).padding(.horizontal, 12).frame(height: 38)
        }
        .modifier(DropSurface(isTarget: sending.dropping))
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Add"
        panel.message = "Choose the files to send to your phone."
        guard panel.runModal() == .OK else { return }
        sending.add(panel.urls)
    }

    @ViewBuilder private var question: some View {
        if let question = sending.question {
            VStack(alignment: .leading, spacing: 10) {
                Label(question.title, systemImage: "doc.on.doc").font(.headline)
                Text(question.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Cancel") { sending.answer(again: false) }.keyboardShortcut(.cancelAction)
                    if question.others > 0 {
                        Button("Send All") { sending.answer(again: true) }
                        Button(question.others == 1 ? "Send Only the New File" : "Send Only the \(question.others) New Files") { sending.sendOnlyNew() }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button("Send Again") { sending.answer(again: true) }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(14).mirrorGroup()
        }
    }

    // MARK: Any other phone

    private var others: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { sending.showsOthers.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showsOthers ? 90 : 0)).frame(width: 12)
                    Text("Send to Another Phone").fontWeight(.medium)
                    Spacer()
                    Text(sending.devices.isEmpty ? "with its own Quick Share" : "\(sending.devices.count) nearby")
                        .font(.callout).foregroundStyle(.secondary)
                }.padding(.vertical, 5).contentShape(Rectangle())
            }
            .buttonStyle(PanelPress(radius: 8, spread: 8))
            .accessibilityValue(showsOthers ? "Unfolded" : "Folded")
            if showsOthers {
                HStack(alignment: .top, spacing: 16) {
                    qrCode(126).frame(width: 148)
                    nearby
                }
            }
        }
    }

    private func qrCode(_ size: CGFloat) -> some View {
        VStack(spacing: 9) {
            if let image = PairingQRCode.picture(of: sending.qr.text, size: size) {
                Image(nsImage: image).interpolation(.none).resizable().frame(width: size, height: size)
                    .padding(11).background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .opacity(sending.share == nil ? 0.35 : 1)
                    .accessibilityLabel("Quick Share QR code")
            }
            if sending.phones.isEmpty { hintBelowCode }
        }
    }

    private var hintBelowCode: some View {
        Text(scanHint).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(sending.phones.isEmpty ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var scanHint: String {
        if sending.share == nil { return "Add something to send first." }
        if sending.phoneIsScanning { return "Your phone’s camera is open. Point it at the code." }
        return sending.phones.isEmpty ? "Scan with your phone’s camera and it starts."
            : "Scan the code with that phone’s camera and it starts. Both have to be on the same Wi-Fi."
    }

    private var nearby: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !sending.phones.isEmpty {
                hintBelowCode
                if let phone = sending.connected, !sending.phoneIsScanning, sending.share != nil {
                    Button { sending.scanWithConnectedPhone() } label: {
                        if sending.preparingPhone { ProgressView().controlSize(.small) } else { Text("Scan with My Phone") }
                    }
                    .disabled(sending.preparingPhone)
                    .help("Lights the screen of \(phone.name), also in Pocket mode, and opens its camera")
                }
                if !sending.devices.isEmpty { Divider() }
            }
            if sending.isLookingBlocked {
                Label("macOS isn’t letting Phone Mirror look for phones. Check System Settings → Privacy & Security → Local Network.",
                      systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Color.caution)
                    .fixedSize(horizontal: false, vertical: true)
            } else if sending.devices.isEmpty {
                if sending.phones.isEmpty {
                    HStack(alignment: .top, spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Looking for phones. If yours has no QR scanner for Quick Share, open Quick Share in the phone’s settings and let everyone nearby share with you: it then shows up here.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text("Nearby").font(.headline)
                ForEach(sending.devices.prefix(5)) { device in
                    HStack(spacing: 10) {
                        Image(systemName: device.symbol).font(.system(size: 16)).foregroundStyle(.blue).frame(width: 22)
                            .accessibilityHidden(true)
                        Text(device.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        if device.scanned {
                            Label("Scanned the code", systemImage: "qrcode").font(.callout).foregroundStyle(.secondary).fixedSize()
                        }
                        Spacer()
                        Button("Send") { sending.send(to: device) }.disabled(sending.share == nil || sending.question != nil)
                            .accessibilityLabel("Send to \(device.name)")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14).mirrorGroup()
    }

    // MARK: Sending and the result

    private func waiting(_ name: String, _ code: String) -> some View {
        VStack(spacing: 16) {
            progress("Tap Accept on “\(name)”", detail: "Your phone is asking about \(sending.what).", stop: false)
            HStack(spacing: 14) {
                Text(code).font(.system(size: 21, weight: .semibold, design: .monospaced)).tracking(2).fixedSize()
                    .accessibilityLabel("Code \(code)")
                Text("If your phone shows a code, check that it is this one.").font(.callout).foregroundStyle(.secondary)
            }.padding(13).mirrorGroup(radius: 12)
            Button("Stop") { sending.stop() }
        }.frame(maxWidth: .infinity)
    }

    private func progress(_ title: String, detail: String, more: String? = nil, fraction: Double? = nil, stop: Bool = true) -> some View {
        VStack(spacing: 14) {
            PhonePortrait(height: 86)
            Text(title).font(.title2.bold()).multilineTextAlignment(.center).lineLimit(3).truncationMode(.middle)
            Group {
                if let fraction { ProgressView(value: min(1, max(0, fraction))) } else { ProgressView().progressViewStyle(.linear) }
            }.frame(maxWidth: 360)
            VStack(spacing: 4) {
                Text(detail).lineLimit(2).truncationMode(.middle)
                if let more { Text(more) }
            }.font(.callout.monospacedDigit()).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if sending.hasWaiting {
                Label(Self.waitingLine(sending.waiting.files.count), systemImage: "tray.and.arrow.down").font(.callout).foregroundStyle(.secondary)
            }
            if stop { Button("Stop") { sending.stop() } }
        }.frame(maxWidth: .infinity).padding(.top, 14)
    }

    static func waitingLine(_ files: Int) -> String {
        files == 0 ? "A text is waiting. It is next." : files == 1 ? "1 more file is waiting. It is next." : "\(files.formatted()) more files are waiting. They are next."
    }

    private func done(_ name: String, _ result: SendResult) -> some View {
        let words = PhoneSending.words(for: result, name: name, isText: sending.kind == .text)
        let good = sending.step.wentWell
        let missing = sending.outcome.failures
        return VStack(spacing: 14) {
            PhonePortrait(height: 86).overlay(alignment: .bottomTrailing) {
                Image(systemName: good ? "checkmark.circle.fill" : "exclamationmark.circle.fill").font(.title)
                    .foregroundStyle(.white, good ? .green : .orange).offset(x: 10, y: 4)
            }
            Text(missing.count > 1 ? "\(missing.count) files didn’t arrive" : words.title).font(.title2.bold()).multilineTextAlignment(.center)
            if missing.count > 1 {
                if sending.outcome.arrived > 0 {
                    Text(sending.outcome.arrived == 1 ? "1 file is in the phone’s Downloads folder." : "\(sending.outcome.arrived) files are in the phone’s Downloads folder.")
                        .foregroundStyle(.secondary)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(Array(missing.prefix(100).enumerated()), id: \.offset) { _, line in
                            Label(line, systemImage: "xmark.circle").fixedSize(horizontal: false, vertical: true)
                        }
                        if missing.count > 100 { Text("and \(missing.count - 100) more") }
                    }.font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.frame(height: min(CGFloat(missing.count) * 26 + 18, 122)).mirrorGroup(radius: 12)
            } else {
                Text(words.detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 400).fixedSize(horizontal: false, vertical: true)
            }
            if let note = sending.note { Text(note).font(.callout).foregroundStyle(.secondary) }
            HStack {
                Button("Done") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut(.cancelAction)
                if good, sending.outcome.serial != nil {
                    Button("Show on Phone") { sending.showOnPhone() }.disabled(sending.isShowing)
                        .help("Opens the phone’s Downloads folder on the phone")
                }
                Button(nextTitle(good, missing.count)) { sending.again(keepingFiles: !good) }.keyboardShortcut(.defaultAction)
            }.padding(.top, 2)
        }.frame(maxWidth: .infinity).padding(.vertical, 14)
    }

    private func nextTitle(_ good: Bool, _ missing: Int) -> String {
        if !good { return missing > 1 ? "Try the \(missing) Missing Files Again" : "Try Again" }
        let waiting = sending.waiting.files.count
        return waiting > 0 ? "Continue with \(waiting == 1 ? "1 File" : "\(waiting.formatted()) Files")" : sending.hasWaiting ? "Continue with the Text" : "Send More"
    }
}

/// Where things can be dropped: blue while something is held over the window.
private struct DropSurface: ViewModifier {
    let isTarget: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        content.mirrorGroup()
            .background(.blue.opacity(isTarget ? 0.14 : 0), in: shape)
            .overlay(shape.strokeBorder(.blue, lineWidth: 2.5).opacity(isTarget ? 1 : 0).allowsHitTesting(false))
    }
}
