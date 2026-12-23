import AppKit
import Quartz
import SwiftUI
import Testing

@testable @preconcurrency import PhoneMirror

private func file(_ name: String, size: Int64 = 100, day: Double = 0, folder: Bool = false) -> PhoneFile {
    PhoneFile(name: name, kind: folder ? .folder : .file, size: size, modified: Date(timeIntervalSince1970: 1_760_000_000 + day * 86_400))
}

@MainActor
private func browser(for phone: FakePhone, panel: PretendPanel, defaults: UserDefaults? = nil, wireless: Bool = false,
                     copies: PhoneCopies? = nil) -> FileBrowser {
    let browser = FileBrowser(defaults: defaults, previews: PhonePreviews(copies: copies, panel: panel.panel))
    let adb = phone.adb, device = Device(serial: phone.serial, state: "device", model: "Fake_Phone", connection: wireless ? .wifi : .usb)
    browser.findPhone = { (adb, [device], device) }
    return browser
}

@Test func filesAreSortedInEveryWayWithFoldersFirst() {
    let files = [file("b10.jpg", size: 5, day: 1), file("B2.pdf", size: 900, day: 3), file("Zoo", day: 0, folder: true),
                 file("a.mp3", size: 50, day: 2), file("Album", day: 5, folder: true)]
    func names(_ key: FileOrder.Key, _ ascending: Bool) -> [String] {
        FileOrder.sorted(files, by: FileOrder(key: key, ascending: ascending)).map(\.name)
    }
    #expect(names(.name, true) == ["Album", "Zoo", "a.mp3", "B2.pdf", "b10.jpg"]) // as in Finder: 2 before 10
    #expect(names(.name, false) == ["Zoo", "Album", "b10.jpg", "B2.pdf", "a.mp3"])
    #expect(names(.date, false) == ["Album", "Zoo", "B2.pdf", "a.mp3", "b10.jpg"])
    #expect(names(.date, true) == ["Zoo", "Album", "b10.jpg", "a.mp3", "B2.pdf"])
    #expect(names(.size, false) == ["Album", "Zoo", "B2.pdf", "a.mp3", "b10.jpg"])
    #expect(names(.size, true) == ["Album", "Zoo", "b10.jpg", "a.mp3", "B2.pdf"])
    let kinds = FileOrder.sorted(files, by: FileOrder(key: .kind, ascending: true), kindName: { $0.fileExtension })
    #expect(kinds.map(\.name) == ["Album", "Zoo", "b10.jpg", "a.mp3", "B2.pdf"])
}

@Test func filesBelongToTheKindPeopleExpect() {
    let expected: [(String, FileCategory)] = [("a.JPG", .photos), ("a.heic", .photos), ("a.dng", .photos), ("a.mkv", .videos), ("a.mp4", .videos),
                                              ("a.opus", .audio), ("a.mp3", .audio), ("a.docx", .documents), ("a.pdf", .documents), ("a.txt", .documents),
                                              ("a.apk", .other), ("a.zip", .other), ("noending", .other), ("a.whatever", .other)]
    for (name, category) in expected { #expect(FileCategory.of(file(name)) == category, "\(name)") }
    #expect(PhoneFile.kindName(file("a.apk")) == "Android app" && PhoneFile.kindName(file("x")) == "File" && PhoneFile.kindName(file("x", folder: true)) == "Folder")
    #expect(file("Café Menü.pdf").matches("cafe") && file("Café.pdf").matches("") && !file("a.pdf").matches("b"))
}

@MainActor
@Test(.timeLimit(.minutes(1))) func searchingAndFilteringOnlyChangeWhatIsShown() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    for name in ["Trip.jpg", "trip notes.pdf", "song.mp3", "Trips/day1.jpg", "Music/x.mp3"] { try phone.add("Download/" + name) }
    let suite = "phonemirror-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let browser = browser(for: phone, panel: PretendPanel(), defaults: defaults)
    browser.order = FileOrder(key: .name, ascending: true)
    browser.reload()
    try await eventually { !browser.isLoading }
    #expect(browser.rows.map(\.name) == ["Music", "Trips", "song.mp3", "trip notes.pdf", "Trip.jpg"])

    browser.choose(["song.mp3", "Trip.jpg"])
    browser.search = " TRIP "
    #expect(browser.rows.map(\.name) == ["Trips", "trip notes.pdf", "Trip.jpg"])
    #expect(browser.selectedNames == ["Trip.jpg"]) // what can't be seen isn't chosen any more
    browser.category = .photos
    #expect(browser.rows.map(\.name) == ["Trips", "Trip.jpg"])
    browser.search = "zzz"
    #expect(browser.nothingFound && browser.files.count == 5)
    browser.showEverything()
    #expect(browser.rows.count == 5)

    // The search belongs to its folder; the look and the order stay, also for the next time.
    browser.search = "trip"
    browser.look = .icons
    browser.order = FileOrder(key: .size, ascending: true)
    browser.open(browser.folder.child("Trips"))
    #expect(browser.search.isEmpty && browser.rows.isEmpty)
    try await eventually { !browser.isLoading }
    let next = FileBrowser(defaults: defaults)
    #expect(next.look == .icons && next.order == FileOrder(key: .size, ascending: true))
    #expect(Set((defaults.persistentDomain(forName: suite) ?? [:]).keys) == ["filesLook", "filesOrder", "filesOrderAscending"])
    #expect(FileBrowser().look == .list && FileBrowser().order == FileOrder(key: .date, ascending: false))
}

@MainActor
@Test(.timeLimit(.minutes(1))) func spaceShowsAFileFromAPrivateCopy() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.add("Download/a.txt", "first")
    try phone.add("Download/b.txt", "second")
    try phone.add("Download/Trips/x.txt")
    let panel = PretendPanel()
    let browser = browser(for: phone, panel: panel)
    let previews = browser.previews
    browser.order = FileOrder(key: .name, ascending: true)
    browser.reload()
    try await eventually { !browser.isLoading }

    browser.choose(["a.txt"])
    browser.preview()
    #expect(panel.isOpen && previews.items.count == 1 && previews.items[0].url == nil) // "loading" until it is here
    try await eventually { previews.items.first?.isReal == true }
    let copy = try #require(previews.items[0].url)
    #expect(try String(contentsOf: copy, encoding: .utf8) == "first" && copy.lastPathComponent == "a.txt")
    #expect(previews.items[0].previewItemTitle == "a.txt")
    let facts = try FileManager.default.attributesOfItem(atPath: copy.path)
    #expect(facts[.posixPermissions] as? Int == 0o400)
    #expect(try copy.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties?["LSQuarantineAgentName"] as? String == "Phone Mirror")
    let home = copy.deletingLastPathComponent().deletingLastPathComponent()
    #expect(home.lastPathComponent.hasPrefix(PrivateFolder.namePrefix))

    // Choosing another file while it is open: the preview follows. A folder has nothing to show.
    browser.choose(["b.txt"])
    try await eventually { previews.items.first?.url?.lastPathComponent == "b.txt" }
    #expect(panel.reloads == 1)
    browser.choose(["Trips"])
    try await eventually { previews.items.first?.url?.lastPathComponent == "message.png" }
    #expect(previews.items[0].isReal == false)
    // Back to the first: it is still here, so the phone isn't asked again.
    let pulls = phone.calls.filter { $0.hasPrefix("pull") }.count
    browser.choose(["a.txt"])
    try await eventually { previews.items.first?.isReal == true }
    #expect(phone.calls.filter { $0.hasPrefix("pull") }.count == pulls)

    // Several files: Quick Look's own arrows, and only what is looked at is fetched.
    browser.choose(["a.txt", "b.txt"])
    try await eventually { previews.items.count == 2 && previews.items[0].isReal }
    #expect(previews.items[1].url == nil)
    previews.moved(to: 1)
    try await eventually { previews.items[1].isReal }

    // Closed: tidied away after a while. Space closes it, too.
    browser.preview()
    #expect(!panel.isOpen)
    previews.ended(keepFor: .milliseconds(50))
    try await eventually { !FileManager.default.fileExists(atPath: home.path) }
    #expect(phone.names(in: "Download") == ["Trips", "a.txt", "b.txt"])
}

@MainActor
@Test(.timeLimit(.minutes(1))) func bigFilesAreOnlyFetchedAfterAsking() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.add("Download/small.txt", "small")
    // 60 MB that take no space: a file with a hole. Too big for Wi-Fi without asking, not for the cable.
    let film = phone.storage.appendingPathComponent("Download/film.mp4")
    FileManager.default.createFile(atPath: film.path, contents: nil)
    let handle = try FileHandle(forWritingTo: film)
    try handle.truncate(atOffset: 60_000_000)
    try handle.close()
    #expect(PhoneCopies.isSmall(60_000_000, wireless: false) && !PhoneCopies.isSmall(60_000_000, wireless: true))

    let panel = PretendPanel()
    let browser = browser(for: phone, panel: panel, wireless: true)
    let previews = browser.previews
    browser.reload()
    try await eventually { !browser.isLoading }
    browser.choose(["film.mp4"])
    browser.preview()
    #expect(!panel.isOpen && previews.question?.file.name == "film.mp4")
    #expect(!phone.calls.contains { $0.hasPrefix("pull") })
    browser.choose(["small.txt"]) // another file: the question is gone
    #expect(previews.question == nil)

    // Moved onto it with the preview open: a message instead of the film.
    browser.preview()
    #expect(panel.isOpen)
    browser.choose(["film.mp4"])
    #expect(previews.question?.file.name == "film.mp4" && previews.items.first?.url?.lastPathComponent == "message.png")
    previews.loadAnyway()
    #expect(previews.question == nil)
    try await eventually { previews.items.first?.isReal == true }
    #expect(!previews.needsAsking(previews.items[0].entry))
    browser.windowClosed()
    #expect(!panel.isOpen && previews.copies.isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func aPreviewCanBeStoppedAndLeavesNothing() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.add("Download/a.txt", String(repeating: "x", count: 5000))
    phone.setSlow(true)
    let folder = PrivateFolder()
    let copies = PhoneCopies(folder: folder)
    let source = PhoneSource(adb: phone.adb, phone: phone.device)
    let entry = PhoneEntry(folder: .downloads, file: file("a.txt", size: 5000))
    var outcome: PhoneCopies.Outcome?
    copies.fetch(entry, from: source) { outcome = $0 }
    try await eventually { copies.progress != nil }
    #expect(copies.progress?.total == 5000 && copies.progress?.name == "a.txt")
    copies.cancel()
    #expect(outcome == .stopped && copies.progress == nil)
    try await eventually { (try? FileManager.default.contentsOfDirectory(atPath: folder.url?.path ?? "")) == [] }

    // What is no longer there is said in words, and a file that is too big isn't even begun.
    phone.setSlow(false)
    copies.fetch(PhoneEntry(folder: .downloads, file: file("gone.txt")), from: source) { outcome = $0 }
    try await eventually { outcome == .failed("it is no longer there") }
    copies.fetch(PhoneEntry(folder: .downloads, file: file("huge.mp4", size: 90_000_000_000)), from: source) { outcome = $0 }
    #expect(outcome == .failed("it is too big for a preview. Save it to Downloads instead"))
    copies.clean()
    #expect(folder.url == nil)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func theOldestCopiesMakeRoomForNewOnes() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    for name in ["a", "b", "c"] { try phone.add("Download/\(name).txt", String(repeating: name, count: 400)) }
    let copies = PhoneCopies(limit: 1000), source = PhoneSource(adb: phone.adb, phone: phone.device)
    defer { copies.clean() }
    let entries = ["a", "b", "c"].map { PhoneEntry(folder: .downloads, file: file("\($0).txt", size: 400)) }
    for entry in entries {
        var done = false
        copies.fetch(entry, from: source) { done = $0 != .stopped }
        try await eventually { done }
    }
    #expect(copies.known(entries[0]) == nil && copies.known(entries[1]) != nil && copies.known(entries[2]) != nil)
}

@MainActor
@Test func theFilesWindowLendsItselfToQuickLook() {
    _ = NSApplication.shared
    let window = FilesWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    #expect(!window.acceptsPreviewPanelControl(nil))
    window.previewer = PhonePreviews(panel: PretendPanel().panel)
    #expect(window.acceptsPreviewPanelControl(nil))
}

/// Pictures of Phone Files with its views, questions and messages:
///   PHONEMIRROR_SNAPSHOTS=/some/folder swift test --filter pictureOfPhoneFiles
@MainActor
@Test(.timeLimit(.minutes(2))) func pictureOfPhoneFiles() async throws {
    guard let folder = ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"] else { return }
    _ = NSApplication.shared
    let phone = try FakePhone()
    defer { phone.remove() }
    for index in 0..<4 {
        try phone.add("Download/IMG_2026100\(index)_184502.jpg", data: TestPicture.file(.jpeg, 1200, 900, hue: CGFloat(index) * 0.21, orientation: index == 2 ? 6 : 1))
    }
    for (name, size) in [("notes for class.pdf", 172_000), ("song.mp3", 4_200_000), ("Screenshot_2026-10-06-07-12-44-812_com.android.chrome.png", 900),
                         ("app-release.apk", 28_000_000), ("Holiday in the mountains, the long version with everything.mp4", 61_000_000)] {
        FileManager.default.createFile(atPath: phone.storage.appendingPathComponent("Download/" + name).path, contents: nil)
        let handle = try FileHandle(forWritingTo: phone.storage.appendingPathComponent("Download/" + name))
        try handle.truncate(atOffset: UInt64(size))
        try handle.close()
    }
    try phone.add("Download/Trips/day1.jpg")
    let panel = PretendPanel()
    let browser = browser(for: phone, panel: panel, wireless: true)
    let window = pictureWindow(FilesView().environmentObject(browser), title: "Phone Files", size: NSSize(width: 820, height: 490))
    func snap(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(500))
        window.contentView?.layoutSubtreeIfNeeded()
        try savePicture(of: window, to: URL(fileURLWithPath: folder).appendingPathComponent(name))
    }
    browser.look = .icons
    browser.order = FileOrder(key: .name, ascending: true)
    browser.reload()
    try await eventually { !browser.isLoading && browser.thumbnails.isIdle }
    browser.choose(["IMG_20261001_184502.jpg", "song.mp3", "Screenshot_2026-10-06-07-12-44-812_com.android.chrome.png"])
    try await snap("files-icons.png")
    browser.choose(["Holiday in the mountains, the long version with everything.mp4"])
    browser.preview()
    try await snap("files-question.png")
    browser.look = .list
    browser.search = "zebra"
    try await snap("files-nothing.png")
    window.close()

    let entries = browser.files.map { PhoneEntry(folder: .downloads, file: $0) }
    for (name, chosen) in [("files-info.png", entries.filter { $0.file.name.hasPrefix("Holiday") }), ("files-info-many.png", entries)] {
        let info = pictureWindow(FileInfo(entries: chosen, phone: "Fake Phone"), title: "Info", style: [.titled])
        try await Task.sleep(for: .milliseconds(200))
        try savePicture(of: info, to: URL(fileURLWithPath: folder).appendingPathComponent(name))
        info.close()
    }
    let message = try #require(PhonePreviews.message("61 MB", "Too big to load by itself. Click Load Preview in the window behind this one.", symbol: "doc"))
    try message.write(to: URL(fileURLWithPath: folder).appendingPathComponent("files-message.png"))
}
