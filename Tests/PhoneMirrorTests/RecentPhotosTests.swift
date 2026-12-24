import AppKit
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable @preconcurrency import PhoneMirror

@MainActor
private func photos(on phone: FakePhone, connected: Bool = true, pasteboard: NSPasteboard? = nil, panel: PretendPanel? = nil,
                    downloads: URL? = nil) -> RecentPhotos {
    let photos = RecentPhotos(pasteboard: pasteboard ?? ownPasteboard(), previews: PhonePreviews(panel: (panel ?? PretendPanel()).panel), downloads: downloads)
    let adb = phone.adb, device = phone.device
    photos.findPhone = { connected ? (adb, [device], device) : (adb, [], nil) }
    return photos
}

private func day(_ days: Int, hour: Int = 12) -> Date {
    Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date())!.addingTimeInterval(Double(days) * -86_400)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func recentPhotosFindsWhatPhonesKeepInDifferentPlaces() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let picture = TestPicture.file(.jpeg, 200, 150)
    try phone.add("DCIM/Camera/IMG_1.jpg", data: picture, modified: day(0))
    try phone.add("DCIM/Camera/IMG_2.HEIC", data: picture, modified: day(1))
    try phone.add("DCIM/Camera/VID_1.mp4", data: picture, modified: day(0))       // a video isn't a photo
    try phone.add("DCIM/Camera/.trashed-1.jpg", data: picture, modified: day(0))  // hidden
    try phone.add("DCIM/100ANDRO/DSC_1.jpg", data: picture, modified: day(40))
    try phone.add("DCIM/Some App/edited.jpg", data: picture, modified: day(2))    // only under All
    try phone.add("DCIM/Screenshots/Screenshot_1.png", data: picture, modified: day(0, hour: 13))
    try phone.add("Pictures/Screenshots/Screenshot_2.png", data: picture, modified: day(3))
    try phone.add("Download/meme.webp", data: picture, modified: day(1))
    try phone.add("Download/report.pdf", data: picture, modified: day(0))
    try phone.add("Download/empty.jpg", data: Data(), modified: day(0))

    let photos = photos(on: phone)
    photos.windowIsActive()
    #expect(photos.isLoading)
    try await soon { !photos.isLoading }
    #expect(photos.notice == nil && photos.source?.name == "Fake Phone")
    func names() -> [String] { photos.sections.flatMap(\.entries).map(\.file.name) }
    #expect(names() == ["Screenshot_1.png", "IMG_1.jpg", "meme.webp", "IMG_2.HEIC", "edited.jpg", "Screenshot_2.png", "DSC_1.jpg"])
    #expect(photos.sections.prefix(2).map(\.title) == ["Today", "Yesterday"])
    photos.filter = .camera
    #expect(names() == ["IMG_1.jpg", "IMG_2.HEIC", "DSC_1.jpg"])
    photos.filter = .screenshots
    #expect(names() == ["Screenshot_1.png", "Screenshot_2.png"])
    photos.filter = .downloads
    #expect(names() == ["meme.webp"])
    // Only lists were read so far, never a photo. And only through adb's file service.
    #expect(phone.calls.allSatisfy { $0.hasPrefix("ls ") })

    // Coming back to the window right away doesn't ask the phone again; Refresh does.
    let before = phone.calls.count
    photos.windowIsActive()
    #expect(!photos.isLoading && phone.calls.count == before)
    let version = photos.version
    photos.reload()
    try await soon { !photos.isLoading }
    #expect(phone.calls.count > before && photos.version == version) // nothing new: nothing is drawn again
    photos.windowClosed()
    #expect(photos.sections.isEmpty && photos.source == nil)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func recentPhotosExplainsWhatIsMissing() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let nothing = photos(on: phone)
    nothing.reload()
    try await soon { !nothing.isLoading }
    #expect(nothing.notice?.title == "No photos yet")
    nothing.filter = .screenshots
    #expect(nothing.notice?.title == "No screenshots")

    // Restarted and not unlocked: the storage isn't there at all.
    try FileManager.default.removeItem(at: phone.storage)
    nothing.reload()
    try await soon { !nothing.isLoading }
    #expect(nothing.notice?.title == "The phone’s storage is locked")

    let unplugged = photos(on: phone, connected: false)
    unplugged.reload()
    try await soon { !unplugged.isLoading }
    #expect(unplugged.notice?.title == "No phone connected")

    let adb = phone.adb
    unplugged.findPhone = { (adb, [Device(serial: "x", state: "unauthorized", model: nil, connection: .usb)], nil) }
    unplugged.reload()
    try await soon { !unplugged.isLoading }
    #expect(unplugged.notice?.title == "Allow this Mac on your phone")
}

@Test func daysAreNamedTheWayPeopleSayThem() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
    calendar.locale = Locale(identifier: "en_GB")
    let now = calendar.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 0, minute: 30))!
    func title(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> String {
        PhotoFinder.title(for: calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!, now: now, calendar: calendar)
    }
    #expect(title(2026, 1, 2, 0) == "Today")
    #expect(title(2026, 1, 1, 23) == "Yesterday") // an hour ago, but yesterday
    #expect(title(2025, 12, 31, 12) .replacingOccurrences(of: ",", with: "") == "Wednesday 31 December 2025")
    #expect(PhotoFinder.isCameraFolder("Camera") && PhotoFinder.isCameraFolder("100ANDRO") && !PhotoFinder.isCameraFolder("Facebook"))
}

@Test func tenThousandsOfPhotosArePutInOrderQuickly() {
    let folder = PhoneFolder(names: ["DCIM", "Camera"])
    var dice = SplitMix(seed: 7)
    let many = (0..<20_000).map { index in
        PhonePhoto(filter: .camera, entry: PhoneEntry(folder: folder, file: PhoneFile(name: "IMG_\(index).jpg", kind: .file, size: 3_000_000,
            modified: Date(timeIntervalSince1970: 1_600_000_000 + Double.random(in: 0...150_000_000, using: &dice).rounded()))))
    }
    let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) // the work itself, however busy the Mac is
    let days = PhotoFinder.days(many, filter: .all)
    #expect(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9 < 3) // about half a second, also in this slower test build
    let all = days.flatMap(\.entries)
    #expect(all.count == 20_000 && Set(all.map(\.id)).count == 20_000)
    #expect(zip(all, all.dropFirst()).allSatisfy { $0.file.modified >= $1.file.modified })
}

@MainActor
@Test(.timeLimit(.minutes(1))) func aHugeGalleryOnlyMakesWhatIsOnScreen() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    _ = NSApplication.shared
    let folder = PhoneFolder(names: ["DCIM", "Camera"])
    let many = (0..<12_000).map { index in
        PhoneEntry(folder: folder, file: PhoneFile(name: "IMG_\(index).jpg", kind: .file, size: 3_000_000, modified: Date(timeIntervalSince1970: 1_760_000_000 - Double(index) * 600)))
    }
    let thumbnails = PhoneThumbnails()
    thumbnails.source = .init(adb: phone.adb, serial: phone.serial)
    let previews = PhonePreviews(panel: PretendPanel().panel)
    var chosen: [PhoneEntry] = []
    let grid = PhoneGrid(look: .photos, sections: [.init(title: "Today", entries: Array(many.prefix(40))), .init(title: "Yesterday", entries: Array(many.dropFirst(40)))],
                         version: 1, selected: [], thumbnails: thumbnails, transfers: FileTransfers(), previews: previews,
                         actions: .init(select: { chosen = $0 }))
    let host = NSHostingView(rootView: grid)
    let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 700, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    let start = Date()
    window.orderBack(nil)
    host.layoutSubtreeIfNeeded()
    #expect(Date().timeIntervalSince(start) < 8)
    func find(_ view: NSView) -> GridView? { (view as? GridView) ?? view.subviews.lazy.compactMap(find).first }
    let view = try #require(find(host))
    try await soon { !view.visibleItems().isEmpty }
    #expect(view.numberOfSections == 2 && view.numberOfItems(inSection: 1) == 11_960)
    #expect(view.visibleItems().count < 80)

    // Everything can be chosen at once, and it is reported in order.
    let choosing = Date()
    view.selectAll(nil)
    try await soon { chosen.count == 12_000 }
    #expect(Date().timeIntervalSince(choosing) < 8)
    #expect(chosen.first?.file.name == "IMG_0.jpg" && chosen.last?.file.name == "IMG_11999.jpg")
    // Far down it is as quick as at the top, and only a few pictures were asked for.
    view.scrollToItems(at: [IndexPath(item: 11_000, section: 1)], scrollPosition: .top)
    host.layoutSubtreeIfNeeded()
    try await soon { view.indexPathsForVisibleItems().contains { $0.section == 1 && $0.item > 10_000 } }
    try await Task.sleep(for: .milliseconds(300))
    #expect(phone.calls.count < 300)
    thumbnails.stop()
}

@MainActor
@Test(.timeLimit(.minutes(1))) func picturesAreCopiedSavedAndDraggedAsOriginals() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let jpeg = TestPicture.file(.jpeg, 600, 400, orientation: 6)
    try phone.add("DCIM/Camera/IMG_1.jpg", data: jpeg, modified: day(0))
    try phone.add("DCIM/Camera/IMG_2.jpg", data: TestPicture.file(.jpeg, 300, 200), modified: day(1))
    let mac = try phone.macFolder("mac"), pasteboard = ownPasteboard()
    defer { pasteboard.releaseGlobally() }
    let photos = photos(on: phone, pasteboard: pasteboard, downloads: nil)
    photos.reload()
    try await soon { !photos.isLoading }
    let all = photos.sections.flatMap(\.entries)

    // Two chosen: nothing to copy. One: the file's own data, and a TIFF for those who want one.
    photos.choose(all)
    #expect(!photos.canCopy)
    photos.choose([all[0]])
    photos.copySelection()
    try await soon { photos.resultLine?.hasPrefix("✓") == true }
    #expect(pasteboard.data(forType: .init(UTType.jpeg.identifier)) == jpeg)
    let tiff = try #require(pasteboard.data(forType: .tiff).flatMap(NSBitmapImageRep.init(data:)))
    #expect(tiff.pixelsWide == 400 && tiff.pixelsHigh == 600) // upright, in full size
    #expect(pasteboard.string(forType: .fileURL) == nil) // the temporary file is nobody's business

    // Dragged: the same promise as in Phone Files.
    let promised = try #require(photos.promise(for: all[0]))
    let place = mac.appendingPathComponent("IMG_1.jpg")
    #expect(promised.serial == phone.serial)
    let transfers = promised.transfers
    transfers.queue.addOperation { _ = transfers.writePromised(promised.item, to: place, using: promised.adb, serial: promised.serial) }
    try await soon { (try? Data(contentsOf: place)) == jpeg && !transfers.isBusy }

    // Closing the window removes the temporary copies.
    let copy = try #require(photos.previews.copies.known(all[0]))
    #expect(FileManager.default.fileExists(atPath: copy.path))
    photos.windowClosed()
    #expect(!FileManager.default.fileExists(atPath: copy.path))
    #expect(phone.names(in: "DCIM/Camera") == ["IMG_1.jpg", "IMG_2.jpg"])
}

@Test func whatIsNoPictureNeverReachesTheClipboard() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-tests-\(UUID().uuidString).jpg")
    try Data("not a picture".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let pasteboard = await ownPasteboard()
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    pasteboard.setString("before", forType: .string)
    #expect(!PictureClipboard.put(file, on: pasteboard))
    #expect(pasteboard.string(forType: .string) == "before")
}

/// Pictures of the Recent Photos window:
///   PHONEMIRROR_SNAPSHOTS=/some/folder swift test --filter pictureOfRecentPhotos
@MainActor
@Test(.timeLimit(.minutes(2))) func pictureOfRecentPhotos() async throws {
    guard let folder = ProcessInfo.processInfo.environment["PHONEMIRROR_SNAPSHOTS"] else { return }
    _ = NSApplication.shared
    let phone = try FakePhone()
    defer { phone.remove() }
    for index in 0..<14 {
        let screenshot = index % 5 == 2
        let data = screenshot ? TestPicture.file(.png, 270, 600, hue: 0.62) : TestPicture.file(.jpeg, 1200, 900, hue: CGFloat(index) * 0.13, orientation: index % 3 == 0 ? 6 : 1)
        try phone.add(screenshot ? "DCIM/Screenshots/Screenshot_\(index).png" : "DCIM/Camera/IMG_\(index).jpg", data: data,
                      modified: day(index < 6 ? 0 : index < 9 ? 1 : 6, hour: 20 - index))
    }
    let photos = photos(on: phone)
    let window = pictureWindow(RecentPhotosView().environmentObject(photos), title: "Recent Photos", size: NSSize(width: 780, height: 560))
    func snap(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(500))
        window.contentView?.layoutSubtreeIfNeeded()
        try savePicture(of: window, to: URL(fileURLWithPath: folder).appendingPathComponent(name))
    }
    photos.reload()
    try await snap("photos-loading.png")
    try await soon { !photos.isLoading && photos.thumbnails.isIdle }
    try await snap("photos.png")
    photos.choose(Array(photos.sections[0].entries.prefix(3)))
    try await snap("photos-chosen.png")
    photos.filter = .downloads
    try await snap("photos-empty.png")
    window.close()
}

/// The window looks again whenever it comes to the front: the bar must not move or cut its words then, not even in the smallest window.
@MainActor
@Test(.timeLimit(.minutes(1))) func lookingAgainDoesNotSqueezeTheButtons() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.add("DCIM/Camera/IMG_1.jpg", data: TestPicture.file(.jpeg, 120, 90, hue: 0.3, orientation: 1), modified: day(0))
    let photos = photos(on: phone)
    photos.reload()
    try await soon { !photos.isLoading && !photos.sections.isEmpty }
    let window = pictureWindow(RecentPhotosView().environmentObject(photos), title: "Recent Photos", size: NSSize(width: 1000, height: 400))
    defer { window.close() }
    func width() throws -> CGFloat { try #require(try Spoken.now(in: window).first { $0.name == "Save to Downloads" }).size.width }
    let whole = try width()
    window.setContentSize(NSSize(width: 770, height: 400))
    #expect(try width() == whole)
    photos.reload()
    #expect(photos.isLoading)
    #expect(try width() == whole)
}

/// Making the window wider or narrower keeps the photos close together: they used to stay at their old size, with wide gaps.
@MainActor
@Test(.timeLimit(.minutes(1))) func photosFillTheRowAfterResizingTheWindow() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    let data = TestPicture.file(.jpeg, 120, 90, hue: 0.3, orientation: 1)
    for index in 0..<14 { try phone.add("DCIM/Camera/IMG_\(index).jpg", data: data, modified: day(0)) }
    let photos = photos(on: phone)
    photos.reload()
    try await soon { !photos.isLoading && !photos.sections.isEmpty }
    let window = pictureWindow(RecentPhotosView().environmentObject(photos), title: "Recent Photos", size: NSSize(width: 780, height: 560))
    defer { window.close() }
    func grid(in view: NSView) -> NSCollectionView? { (view as? NSCollectionView) ?? view.subviews.lazy.compactMap { grid(in: $0) }.first }
    let content = try #require(window.contentView)
    try await soon { grid(in: content)?.numberOfSections == 1 }
    let view = try #require(grid(in: content))
    for width in [780.0, 1000, 800, 1300, 780] {
        window.setContentSize(NSSize(width: width, height: 560))
        content.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        content.layoutSubtreeIfNeeded()
        let first = view.frameForItem(at: 0), second = view.frameForItem(at: 1)
        #expect(second.minX - first.maxX < 9, "\(Int(width)) points wide: photos of \(Int(first.width)), a gap of \(Int(second.minX - first.maxX))")
    }
}
