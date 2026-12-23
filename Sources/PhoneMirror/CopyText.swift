import SwiftUI

/// "Copy Text": takes a still of the phone's screen, reads the words in it (or in the part that is marked) and
/// offers them to be copied. The still only exists in memory, for as long as the window is open, unless "Save
/// Picture" is clicked. Nothing leaves the Mac.
///
/// What an app has protected stays protected: Android sends black in its place, and the window says so.
@MainActor
final class CopyTextModel: ObservableObject {
    enum Step: Equatable {
        case loading, reading, done
        /// A picture came, but nothing was found in the marked part.
        case nothing
        /// The app on the screen doesn't allow pictures of itself.
        case protected
        case asleep
        case failed(String, String)
    }

    /// Where the picture comes from.
    enum Source {
        case phone(ADB, String)
        case picture(Data)
        case file(URL)
    }

    @Published private(set) var step = Step.loading
    @Published private(set) var picture: CGImage?
    /// The marked part, 0…1 from the top left. nil: the whole screen.
    @Published private(set) var area: CGRect?
    @Published var text = ""
    @Published private(set) var finds: [TextReader.Find] = []
    @Published var hasSelection = false
    /// macOS prepares its text recognition the first time, which can take a minute.
    @Published private(set) var isSlow = false
    @Published private(set) var copied: String?
    @Published private(set) var isSaved = false
    /// nil: found out by macOS.
    @Published var language: String? {
        didSet {
            guard language != oldValue else { return }
            defaults.set(language, forKey: "copyTextLanguage")
            if picture != nil { read() }
        }
    }

    private let defaults: UserDefaults
    private var png: Data?
    private var source: Source?
    private var work: Task<Void, Never>?
    /// Set by CaptureTools.
    var copy: (String) -> Void = { _ in }
    var savePicture: (Data) -> URL? = { _ in nil }
    /// The words that are selected in the text field.
    var selectedText: () -> String = { "" }
    /// The tests bring a reader that is there at once.
    var reader: @Sendable (CGImage, String?) async throws -> [TextReader.Line] = { try await TextReader.read($0, language: $1) }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let saved = defaults.string(forKey: "copyTextLanguage")
        language = saved.flatMap { TextReader.languages.contains($0) ? $0 : nil }
    }

    var canTakeAnother: Bool {
        if case .phone? = source { return step != .loading }
        return false
    }

    func open(_ source: Source) {
        self.source = source
        load()
    }

    /// Another picture of the same phone.
    func takeAnother() { if canTakeAnother { load() } }

    private func load() {
        guard let source else { return }
        work?.cancel()
        forgetPicture()
        step = .loading
        work = Task {
            let data: Data
            switch source {
            case .picture(let png): data = png
            case .file(let url):
                guard let png = await Task.detached(operation: { try? Data(contentsOf: url) }).value else {
                    return fail("Couldn’t open the picture.", "It may have been moved or deleted.")
                }
                data = png
            case .phone(let adb, let serial):
                let still = await CaptureTools.still(adb: adb, serial: serial)
                guard !Task.isCancelled else { return }
                switch still {
                case .picture(let png): data = png
                case .problem(let problem):
                    guard await adb.devices().contains(where: { $0.serial == serial && $0.isReady }) else {
                        return fail("Your phone isn’t connected any more.", "Reconnect it, then click Try Again.")
                    }
                    return fail(problem.title, problem.advice)
                }
            }
            let picture = await Task.detached { () -> (CGImage, Bool)? in
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
                return (image, TextReader.isBlack(image))
            }.value
            guard !Task.isCancelled else { return }
            guard let picture else { return fail("Couldn’t open the picture.", "Click Try Again.") }
            png = data
            self.picture = picture.0
            if picture.1 {
                var isAwake: Bool? = true
                if case .phone(let adb, let serial) = source { isAwake = await adb.isAwake(serial: serial) }
                guard !Task.isCancelled else { return }
                step = isAwake == false ? .asleep : .protected
                Announcement.say(heading?.title ?? "")
            } else {
                read()
            }
        }
    }

    private func fail(_ title: String, _ advice: String) {
        guard !Task.isCancelled else { return }
        step = .failed(title, advice)
        Announcement.say("\(title) \(advice)")
    }

    /// Marks another part and reads it. nil reads everything.
    func mark(_ area: CGRect?) {
        self.area = area
        read(after: .milliseconds(200)) // arrow keys that are held down move it many times
    }

    func read(after pause: Duration = .zero) {
        guard let picture, step != .protected, step != .asleep else { return }
        work?.cancel()
        step = .reading
        isSlow = false
        copied = nil
        let area = area, language = language, reader = reader
        work = Task {
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            let slow = Task {
                try await Task.sleep(for: .seconds(4))
                isSlow = true
            }
            defer { slow.cancel() }
            let part = area.flatMap { TextReader.crop(picture, to: $0) } ?? picture
            let lines: [TextReader.Line]
            do { lines = try await reader(part, language) } catch {
                guard !Task.isCancelled else { return }
                return fail("Couldn’t read the text.", "Try again, or choose the language yourself.")
            }
            guard !Task.isCancelled else { return }
            text = TextReader.text(lines, shape: CGFloat(part.width) / CGFloat(max(1, part.height)))
            finds = TextReader.finds(in: text)
            hasSelection = false
            step = text.isEmpty ? .nothing : .done
            Announcement.say(text.isEmpty ? "No text found" : "Text found")
        }
    }

    // MARK: Buttons

    func copyAll() { copy(text, saying: "All copied") }
    func copySelection() { copy(selectedText(), saying: "Selection copied") }
    func copy(_ find: TextReader.Find) { copy(find.text, saying: "Copied the \(find.title)") }

    private func copy(_ words: String, saying message: String) {
        guard !words.isEmpty else { return }
        copy(words)
        copied = message
        Announcement.say(message)
    }

    func save() {
        guard let png, !isSaved else { return }
        isSaved = savePicture(png) != nil
    }

    /// The window was closed: the picture and the text are let go.
    func forget() {
        work?.cancel()
        work = nil
        forgetPicture()
        source = nil
        step = .loading
    }

    private func forgetPicture() {
        picture = nil
        png = nil
        area = nil
        text = ""
        finds = []
        copied = nil
        isSaved = false
        isSlow = false
        hasSelection = false
    }

    /// What is said in place of the text.
    var heading: (symbol: String, title: String, advice: String)? {
        switch step {
        case .loading: return ("", "Taking a picture of the phone’s screen…", "")
        case .reading: return ("", "Reading…", isSlow ? "The first time, macOS gets its text recognition ready. That can take a minute." : "")
        case .done:    return nil
        case .nothing: return ("text.magnifyingglass", "No text found", area == nil ? "There don’t seem to be any words in this picture." : "Mark another part of the picture, or read the whole screen.")
        case .protected:
            return ("lock.shield", "This app doesn’t allow pictures",
                    "The phone sent a black picture. Banking apps, some video apps and private browser tabs protect their screen, and Phone Mirror respects that. Open something else on the phone and try again.")
        case .asleep:  return ("moon.zzz", "Your phone is asleep", "Wake and unlock it, then click Try Again.")
        case .failed(let title, let advice): return ("exclamationmark.triangle", title, advice)
        }
    }
}

struct CopyTextView: View {
    @ObservedObject var model: CopyTextModel

    var body: some View {
        HStack(spacing: 0) {
            screen.frame(width: 300)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Text").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Picker("Language", selection: $model.language) {
                        Text("Automatic").tag(String?.none)
                        Divider()
                        ForEach(TextReader.languages, id: \.self) { Text(TextReader.name(of: $0)).tag(String?.some($0)) }
                    }.fixedSize()
                }
                words.frame(maxWidth: .infinity, maxHeight: .infinity).mirrorGroup(radius: 10)
                if !model.finds.isEmpty, model.step == .done { finds }
                bar
            }.padding(16)
        }
        .frame(minWidth: 720, minHeight: 460)
        .mirrorBackground()
    }

    private var screen: some View {
        VStack(spacing: 10) {
            ZStack {
                if let picture = model.picture {
                    AreaPicker(picture: picture, area: model.area, isEnabled: ![.protected, .asleep].contains(model.step)) { model.mark($0) }
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.05)).padding(8)
                        .overlay { Image(systemName: "smartphone").font(.system(size: 34)).foregroundStyle(.tertiary) }
                        .accessibilityHidden(true)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Text([.protected, .asleep].contains(model.step) || model.picture == nil ? " "
                 : model.area == nil ? "Drag over a part to read only that." : "Only the marked part is read.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("Whole Screen") { model.mark(nil) }.disabled(model.area == nil)
                Button(model.isSaved ? "Saved" : "Save Picture") { model.save() }.disabled(model.picture == nil || model.isSaved || model.step == .protected)
                    .help("Otherwise the picture is gone when you close this window")
            }
        }.padding(.vertical, 16).padding(.horizontal, 12)
    }

    @ViewBuilder private var words: some View {
        if let heading = model.heading {
            VStack(spacing: 9) {
                if heading.symbol.isEmpty { ProgressView().controlSize(.small) }
                else { Image(systemName: heading.symbol).font(.system(size: 30)).foregroundStyle(.secondary).accessibilityHidden(true) }
                Text(heading.title).font(.system(size: 14, weight: .semibold))
                if !heading.advice.isEmpty {
                    Text(heading.advice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 330)
                }
            }.multilineTextAlignment(.center).padding(20)
        } else {
            WordsView(model: model).padding(3)
        }
    }

    private var finds: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(model.finds) { find in
                    Button { model.copy(find) } label: {
                        Label(find.text, systemImage: find.symbol).lineLimit(1).frame(maxWidth: 210)
                    }
                    .buttonStyle(QuietButtonStyle()).help("Copy the \(find.title)")
                    .accessibilityLabel("Copy the \(find.title) \(find.text)")
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var bar: some View {
        HStack(spacing: 8) {
            if model.canTakeAnother {
                Button(model.step == .done || model.step == .nothing || model.step == .reading ? "New Picture" : "Try Again") { model.takeAnother() }
                    .help("Takes another picture of the phone’s screen (⌘R)")
            }
            if let copied = model.copied {
                Label(copied, systemImage: "checkmark").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Copy") { model.copySelection() }.disabled(!model.hasSelection || model.step != .done).help("Copies what you selected")
            Button("Copy All") { model.copyAll() }.keyboardShortcut(.defaultAction).disabled(model.step != .done || model.text.isEmpty)
        }
    }
}

// MARK: - The text

/// A plain text field of macOS's own: text can be selected, corrected, undone and read from right to left.
private struct WordsView: NSViewRepresentable {
    @ObservedObject var model: CopyTextModel

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.delegate = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = .systemFont(ofSize: 14)
        view.textContainerInset = NSSize(width: 6, height: 8)
        // What was read is what gets copied: no quotes or dashes changed behind the person's back.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.setAccessibilityLabel("Text from the phone’s screen")
        view.string = model.text
        model.selectedText = { [weak view] in view.map { ($0.string as NSString).substring(with: $0.selectedRange()) } ?? "" }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != model.text else { return }
        view.string = model.text
    }

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private let model: CopyTextModel
        init(_ model: CopyTextModel) { self.model = model }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            model.text = view.string
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            let selected = view.selectedRange().length > 0
            // Selections also change while SwiftUI is drawing.
            if selected != model.hasSelection { DispatchQueue.main.async { self.model.hasSelection = selected } }
        }
    }
}

// MARK: - The window

@MainActor
final class CopyTextWindowController: NSObject, NSWindowDelegate {
    private var window: CaptureWindow?
    private let model: CopyTextModel

    init(model: CopyTextModel) { self.model = model }

    func show(_ source: CopyTextModel.Source) {
        if window == nil {
            let size = NSSize(width: 800, height: 580)
            let window = CaptureWindow.make("Copy Text", size: size)
            window.contentViewController = NSHostingController(rootView: CopyTextView(model: model))
            window.setContentSize(size)
            window.contentMinSize = NSSize(width: 720, height: 460)
            window.onCommand = { [weak model] key, flags in
                guard key == "r", flags == .command, let model, model.canTakeAnother else { return false }
                model.takeAnother()
                return true
            }
            window.center()
            window.level = .floating // in front of the mirror too, also when that one stays on top
            window.delegate = self
            self.window = window
        }
        model.open(source)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { model.forget() }
    func close() { window?.close() }
}
