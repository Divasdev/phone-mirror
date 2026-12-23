import AppKit
import SwiftUI
import Testing
@testable import PhoneMirror

private typealias Line = TextReader.Line

private func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat = 0.3, _ height: CGFloat = 0.03) -> Line {
    Line(text: text, box: CGRect(x: x, y: y, width: width, height: height))
}

private func picture(_ data: Data) throws -> CGImage {
    try #require(NSBitmapImageRep(data: data)?.cgImage)
}

@Test func linesAreReadInTheRightOrder() {
    // As Vision returns them: in no particular order.
    let page = [line("second line", 0.1, 0.15), line("Total", 0.1, 0.4, 0.2), line("First line", 0.1, 0.1), line("9.50 €", 0.7, 0.402, 0.2), line("  ", 0.5, 0.2)]
    #expect(TextReader.text(page) == "First line\nsecond line\n\nTotal 9.50 €")
    // Right to left: the line starts on the right.
    #expect(TextReader.text([line("لندن", 0.1, 0.1), line("مرحبا بك في", 0.5, 0.1)]) == "مرحبا بك في لندن")
    // Chinese and Japanese without a space where one line was cut in two; Korean with.
    #expect(TextReader.text([line("今日は", 0.1, 0.1, 0.2), line("天気です", 0.305, 0.1, 0.2)]) == "今日は天気です")
    #expect(TextReader.text([line("안녕", 0.1, 0.1, 0.2), line("하세요", 0.305, 0.1, 0.2)]) == "안녕 하세요")
    #expect(TextReader.text([]) == "")
    #expect(TextReader.isRightToLeft("שלום") && !TextReader.isRightToLeft("Hello שלום there") && !TextReader.isRightToLeft("12:30"))
}

@Test func usefulPartsAreFound() {
    let finds = TextReader.finds(in: "Call +44 20 7946 0958 or write to hello@example.com. More on https://example.com/booking and https://example.com/booking")
    #expect(finds.map(\.kind) == [.phone, .email, .link])
    #expect(finds.map(\.text) == ["+44 20 7946 0958", "hello@example.com", "https://example.com/booking"])
    #expect(TextReader.finds(in: (0..<30).map { "https://example.com/\($0)" }.joined(separator: "\n")).count == 8)
    #expect(TextReader.finds(in: "nothing here").isEmpty)
}

@Test func theMacsOwnLanguagesComeFirst() {
    let languages = TextReader.favourites(["de-AT", "ar", "xx-XX", "en-IN"])
    #expect(languages.first == "de-DE" && languages.contains("ja-JP") && Set(languages).count == languages.count)
    #expect(Set(languages) == Set(TextReader.languages) && languages.firstIndex(of: "en-US")! < 4)
}

@MainActor
@Test func blackPicturesAreRecognised() throws {
    #expect(TextReader.isBlack(try picture(phonePicture(color: .black))))
    #expect(!TextReader.isBlack(try picture(phonePicture(color: .init(white: 0.12, alpha: 1))))) // a dark app
    #expect(!TextReader.isBlack(try picture(pretendScreen())))
    func screen(_ words: String, at place: Alignment) throws -> CGImage {
        let view = Text(words).font(.system(size: 14)).foregroundStyle(.white).padding(3).frame(width: 360, height: 800, alignment: place).background(.black)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return try #require(renderer.cgImage)
    }
    #expect(TextReader.isBlack(try screen("9:41", at: .topLeading)))  // only the status bar is drawn
    #expect(!TextReader.isBlack(try screen("ok", at: .center)))       // two small words on black
}

/// The real thing. The first run after a build takes up to a minute: macOS prepares its models for every new program.
@MainActor
@Test(.timeLimit(.minutes(5))) func macOSReadsAScreen() async throws {
    let screen = try picture(pretendScreen())
    let lines = try await TextReader.read(screen, language: nil)
    let text = TextReader.text(lines, shape: 0.45)
    #expect(text.contains("Weekend Trip") && text.contains("platform 4") && text.contains("See you on Saturday!"))
    #expect(TextReader.finds(in: text).map(\.kind).contains(.email))
    // Only the marked part.
    let part = try #require(TextReader.crop(screen, to: CGRect(x: 0, y: 0.05, width: 1, height: 0.12)))
    let title = TextReader.text(try await TextReader.read(part, language: "en-US"))
    #expect(title.contains("Weekend Trip") && !title.contains("Saturday"))
    #expect(TextReader.crop(screen, to: CGRect(x: 0.5, y: 0.5, width: 0, height: 0)) == nil)

    guard ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"] != nil else { return } // more models, another minute
    func render(_ words: String) throws -> CGImage {
        let renderer = ImageRenderer(content: Text(words).font(.system(size: 18)).padding(20).frame(width: 360).background(.white).foregroundStyle(.black))
        renderer.scale = 3
        return try #require(renderer.cgImage)
    }
    for words in ["今日は天気がいいですね。\n明日は東京へ行きます。", "你好，世界。\n今天的会议在三点开始。", "مرحبا بك في لندن\nهذا نص تجريبي", "नमस्ते दुनिया\nआज मौसम अच्छा है"] {
        #expect(TextReader.text(try await TextReader.read(render(words), language: nil)) == words)
    }
}

@MainActor
private func model(_ bench: CaptureBench, finding text: String = "Hello\nhello@example.com") -> CopyTextModel {
    let model = bench.tools().copyText
    model.reader = { picture, language in
        text.split(separator: "\n").enumerated().map { line("\(language.map { "[\($0)] " } ?? "")\($1)", 0.1, 0.1 + CGFloat($0) * 0.05) }
            + [line("\(picture.width)x\(picture.height)", 0.1, 0.5)]
    }
    return model
}

@MainActor
@Test(.timeLimit(.minutes(1))) func copyingTextFromThePhone() async throws {
    let bench = try CaptureBench(), phone = try FakePhone()
    defer { bench.remove(); phone.remove() }
    try phone.set("screen.bin", data: try phonePicture(width: 100, height: 200))
    let tools = bench.tools(), model = tools.copyText
    model.reader = { picture, _ in [line("Hello", 0.1, 0.1), line("hello@example.com", 0.1, 0.15), line("\(picture.width)x\(picture.height)", 0.1, 0.2)] }
    model.open(.phone(phone.adb, phone.serial))
    #expect(model.step == .loading && model.canTakeAnother == false)
    #expect(await eventually { model.step == .done })
    #expect(model.text == "Hello\nhello@example.com\n100x200" && model.finds.map(\.kind) == [.email])
    #expect(bench.pasteboard.string(forType: .string) == nil) // nothing is copied without a click
    model.copyAll()
    #expect(bench.pasteboard.string(forType: .string) == model.text && model.copied == "All copied")
    model.copy(model.finds[0])
    #expect(bench.pasteboard.string(forType: .string) == "hello@example.com")
    model.selectedText = { "Hell" }
    model.copySelection()
    #expect(bench.pasteboard.string(forType: .string) == "Hell")

    // Only a part; text that was corrected by hand is what is copied.
    model.mark(CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.25))
    #expect(await eventually { model.text.contains("50x50") })
    model.text = "Corrected"
    model.copyAll()
    #expect(bench.pasteboard.string(forType: .string) == "Corrected")

    // The picture is saved only when that is asked for.
    #expect(bench.files(bench.desktop).isEmpty)
    model.save()
    model.save()
    #expect(model.isSaved && bench.files(bench.desktop).count == 1)
    model.forget()
    #expect(model.picture == nil && model.text.isEmpty && !model.canTakeAnother)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func copyTextSaysWhatIsWrong() async throws {
    let bench = try CaptureBench(), phone = try FakePhone()
    defer { bench.remove(); phone.remove() }
    let model = model(bench)
    try phone.set("screen.bin", data: try phonePicture(color: .black))
    model.open(.phone(phone.adb, phone.serial))
    #expect(await eventually { model.step == .protected })
    #expect(model.heading?.advice.contains("Phone Mirror respects that") == true && model.text.isEmpty)
    model.mark(CGRect(x: 0, y: 0, width: 1, height: 0.5)) // no way around it
    #expect(model.step == .protected)

    try phone.set("wakefulness.txt", "Dozing")
    model.takeAnother()
    #expect(await eventually { model.step == .asleep })

    // The phone answers with words, then it is gone.
    try phone.set("screen.bin", "Failed to take screenshot")
    model.takeAnother()
    #expect(await eventually { model.step == .failed("Couldn’t take a screenshot.", "Unlock the phone and try again. Some apps (banking apps, for example) don’t allow screenshots of their screen.") })
    try phone.set("no-usb", "")
    model.takeAnother()
    #expect(await eventually { if case .failed(let title, _) = model.step { return title.contains("isn’t connected") } else { return false } })

    // A picture without words, and a reader that gives up.
    model.reader = { _, _ in [] }
    model.open(.picture(try phonePicture()))
    #expect(await eventually { model.step == .nothing })
    #expect(!model.canTakeAnother)
    model.reader = { _, _ in throw CocoaError(.featureUnsupported) }
    model.read()
    #expect(await eventually { if case .failed = model.step { return true } else { return false } })
    model.open(.file(bench.desktop.appendingPathComponent("gone.png")))
    #expect(await eventually { model.step == .failed("Couldn’t open the picture.", "It may have been moved or deleted.") })
}

@MainActor
@Test(.timeLimit(.minutes(1))) func theChosenLanguageIsRemembered() async throws {
    let bench = try CaptureBench()
    defer { bench.remove() }
    let model = model(bench)
    #expect(model.language == nil)
    model.open(.picture(try phonePicture()))
    #expect(await eventually { model.step == .done })
    model.language = "ar-SA"
    #expect(await eventually { model.step == .done && model.text.hasPrefix("[ar-SA] Hello") })
    #expect(CopyTextModel(defaults: bench.defaults).language == "ar-SA")
    model.language = nil
    #expect(CopyTextModel(defaults: bench.defaults).language == nil)
    bench.defaults.set("tlh-KX", forKey: "copyTextLanguage")
    #expect(CopyTextModel(defaults: bench.defaults).language == nil)
}

@MainActor
@Test func theMarkedPartFollowsMouseAndKeys() throws {
    _ = NSApplication.shared
    let view = AreaPickerView(frame: NSRect(x: 0, y: 0, width: 116, height: 216)) // a picture of exactly 100 x 200 points
    view.picture = try picture(phonePicture(width: 100, height: 200))
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = view
    defer { window.close() }
    #expect(view.frameOfPicture == CGRect(x: 8, y: 8, width: 100, height: 200))
    var reported: [CGRect?] = []
    view.onChange = { reported.append($0) }

    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
        // The window counts from the bottom, the view from the top.
        try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 216 - y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    func drag(_ from: (CGFloat, CGFloat), _ to: (CGFloat, CGFloat)) throws {
        view.mouseDown(with: try mouse(.leftMouseDown, from.0, from.1))
        view.mouseDragged(with: try mouse(.leftMouseDragged, to.0, to.1))
        view.mouseUp(with: try mouse(.leftMouseUp, to.0, to.1))
    }
    func isNear(_ a: CGRect?, _ b: CGRect) -> Bool {
        guard let a else { return false }
        return abs(a.minX - b.minX) < 0.001 && abs(a.minY - b.minY) < 0.001 && abs(a.width - b.width) < 0.001 && abs(a.height - b.height) < 0.001
    }
    try drag((68, 108), (18, 28)) // drawn from the lower right
    #expect(isNear(view.area, CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.4)) && reported.count == 1)
    try drag((40, 60), (60, 80)) // moved
    #expect(isNear(view.area, CGRect(x: 0.3, y: 0.2, width: 0.5, height: 0.4)))
    try drag((60, 80), (400, 400)) // never out of the picture
    #expect(isNear(view.area, CGRect(x: 0.5, y: 0.6, width: 0.5, height: 0.4)))
    try drag((58, 128), (28, 108)) // the upper left corner
    #expect(isNear(view.area, CGRect(x: 0.2, y: 0.5, width: 0.8, height: 0.5)))
    try drag((12, 12), (12, 12)) // a click beside it
    #expect(view.area == nil && reported.count == 5 && reported.last! == nil)
    try drag((50, 50), (51, 51)) // a slip of the hand
    #expect(view.area == nil && reported.count == 5)

    func key(_ character: Int, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
        let text = String(UnicodeScalar(UInt32(character))!)
        view.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                                         context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
    }
    try key(NSRightArrowFunctionKey, 124)
    let first = try #require(view.area)
    try key(NSRightArrowFunctionKey, 124)
    #expect(isNear(view.area, first.offsetBy(dx: 0.02, dy: 0)))
    try key(NSDownArrowFunctionKey, 125, [.shift, .option])
    #expect(abs(view.area!.height - first.height - 0.1) < 0.001)
    #expect((view.accessibilityValue() as? String)?.hasPrefix("From 30 to 80 percent") == true)
    try key(27, 53)
    #expect(view.area == nil && view.accessibilityValue() as? String == "Whole screen")
    #expect(view.accessibilityCustomActions()?.count == 4)
}

@MainActor
@Test(.timeLimit(.minutes(5))) func pictureOfCopyText() async throws {
    guard CapturePicture.folder != nil else { return }
    let bench = try CaptureBench(), phone = try FakePhone()
    defer { bench.remove(); phone.remove() }
    let size = NSSize(width: 800, height: 580)
    let model = bench.tools().copyText
    try phone.set("screen.bin", data: pretendScreen())
    model.open(.phone(phone.adb, phone.serial))
    #expect(await eventually(120) { model.step == .done })
    model.copyAll()
    try await CapturePicture.save(CopyTextView(model: model), "copytext", size: size, title: "Copy Text")
    model.mark(CGRect(x: 0.03, y: 0.12, width: 0.9, height: 0.13))
    #expect(await eventually(60) { model.step == .done })
    try await CapturePicture.save(CopyTextView(model: model), "copytext-part", size: size, title: "Copy Text")
    try phone.set("screen.bin", data: try phonePicture(color: .black))
    model.takeAnother()
    #expect(await eventually { model.step == .protected })
    try await CapturePicture.save(CopyTextView(model: model), "copytext-protected", size: size, title: "Copy Text")
    model.reader = { _, _ in try await Task.sleep(for: .seconds(30)); return [] }
    model.open(.picture(pretendScreen()))
    #expect(await eventually { model.isSlow })
    try await CapturePicture.save(CopyTextView(model: model), "copytext-reading", size: size, title: "Copy Text")
    model.forget()
}
