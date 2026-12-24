import Foundation
import Testing
@testable import PhoneMirror

@MainActor
@Test func streamChoicesAndDevicePinning() throws {
    let suite = "panel-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "quickShareReceive")
    let state = AppState(defaults: defaults)
    #expect(state.visibility == .always)
    state.audio = true
    for preset in QualityPreset.allCases {
        state.preset = preset
        #expect(state.audio && defaults.bool(forKey: "audio"))
    }
    state.recordingWanted = true
    #expect(!state.canChangeStream)
    state.recordingFile = URL(fileURLWithPath: "/test.mp4")
    state.recordingWanted = false
    #expect(!state.canChangeStream)
    state.recordingFile = nil
    #expect(state.canChangeStream)
    let wifi = Device(serial: "192.168.1.2:5555", state: "device", model: "A", connection: .wifi)
    let usb = Device(serial: "ABC", state: "device", model: "B", connection: .usb)
    #expect(state.pickDevice(from: [wifi, usb]) == usb)
    state.mirroredSerial = wifi.serial
    #expect(state.pickDevice(from: [usb, wifi]) == wifi)
    #expect(state.pickDevice(from: [usb]) == nil)
}

@Test func visibilityDurations() {
    let now = Date()
    #expect(ShareVisibility.tenMinutes.deadline(from: now) == now.addingTimeInterval(600))
    #expect(ShareVisibility.hour.deadline(from: now) == now.addingTimeInterval(3600))
    for choice in [ShareVisibility.off, .session, .always] {
        #expect(choice.deadline(from: now) == nil)
    }
}

func releaseFeed() throws -> NewVersion {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let info = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
    let plist = try #require(PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any])
    let data = try Data(contentsOf: root.appendingPathComponent("website/whats-new.json"))
    var news = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    news["build"] = Int(plist["CFBundleVersion"] as? String ?? "")
    let version = try #require(NewVersion.parse(JSONSerialization.data(withJSONObject: news)))
    #expect(version.version == plist["CFBundleShortVersionString"] as? String)
    return version
}

@Test func releaseNotesFitTheAppPopup() throws {
    let release = try releaseFeed()
    #expect(release.build > 14)
}

/// Android Studio's pretend phone is listed like one on the cable, and used to be mirrored instead of the real one.
@MainActor
@Test func anEmulatorOnlyCountsWhenThereIsNoPhone() throws {
    let suite = "emulator-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(defaults: defaults, shareOptions: { nil }, tools: (ADB(executable: URL(fileURLWithPath: "/x/adb")), URL(fileURLWithPath: "/x/scrcpy")))
    let listed = ADB.parseDevices("""
    List of devices attached
    emulator-5554          device product:sdk_gphone64_arm64 model:sdk_gphone64_arm64 device:emu64a transport_id:1
    192.168.1.50:5555      device product:x model:Real_Phone device:x transport_id:2
    """)
    let (emulator, phone) = (try #require(listed.first), try #require(listed.last))
    #expect(emulator.isEmulator && !emulator.isOnCable && !phone.isEmulator)
    #expect(state.pickDevice(from: listed) == phone && state.pickDevice(from: [emulator]) == emulator)
    state.devices = listed
    #expect(state.statusText == "Connected via Wi-Fi (Real_Phone)" && !state.hasUSBDevice)
    state.devices = [emulator]
    #expect(state.statusText == "Connected via USB (sdk_gphone64_arm64)" && !state.hasUSBDevice) // no Go Wireless
    #expect(AppState.wirelessOffPlan([emulator], pairedAddresses: [], savedIP: nil, port: 5555).phone.isEmpty)
    let cable = Device(serial: "abc", state: "device", model: "Real_Phone", connection: .usb)
    #expect(state.pickDevice(from: [emulator, cable]) == cable)
    // Whoever wants to mirror it can still choose it.
    state.devices = listed
    state.choosePhone(emulator)
    #expect(state.pickDevice(from: listed) == emulator)
}

@MainActor
@Test func onlyAlwaysSurvivesRelaunchAndStaleTimersCannotStopNewSessions() throws {
    let suite = "share-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(defaults: defaults, shareOptions: { nil })
    let now = Date()
    #expect(state.visibility == .off)
    state.setVisibility(.always)
    #expect(AppState(defaults: defaults).visibility == .always)
    state.setVisibility(.tenMinutes, now: now)
    #expect(AppState(defaults: defaults).visibility == .off)
    state.setVisibility(.hour, now: now)
    state.expireVisibility(now: now.addingTimeInterval(600))
    #expect(state.visibility == .hour)
    state.expireVisibility(now: now.addingTimeInterval(3600))
    #expect(state.visibility == .off && state.visibleUntil == nil)
    state.setVisibility(.session)
    state.expireVisibility(now: .distantFuture)
    #expect(state.visibility == .session)
    #expect(AppState(defaults: defaults).visibility == .off)
    state.setVisibility(.off)
}

@MainActor
@Test func publishedFeedOffersThePopupToOlderBuildsOnly() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let data = try Data(contentsOf: root.appendingPathComponent("public/version.json"))
    // What is on the website right now. The sources may already describe the next version; if they
    // describe this one, the two have to agree.
    let release = try #require(NewVersion.parse(data))
    var next = try releaseFeed()
    #expect(next.build >= release.build)
    next.package = release.package
    if next.build == release.build { #expect(next == release) }
    let suite = "update-panel-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let previous = UpdateCheck(defaults: defaults, installedBuild: release.build - 1, fetch: { _ in data })
    let result = await previous.check()
    #expect(result == .newer(release))
    #expect(previous.mayPresent(release, busy: false))
    #expect(!previous.mayPresent(release, busy: true))
    let current = UpdateCheck(defaults: defaults, installedBuild: release.build, fetch: { _ in data })
    #expect(await current.check(force: true) == .upToDate)
}

@Test func autoPicksThePictureForTheConnection() {
    func size(_ settings: StreamSettings) -> String? { settings.arguments.first { $0.hasPrefix("--max-size=") } }
    let calm = PingResult(times: [4, 5, 4, 5], sent: 6), bad = PingResult(times: [40, 90, 35, 120], sent: 6)
    #expect(size(.auto(usb: true, quality: nil)) == "--max-size=1920")
    #expect(StreamSettings.auto(usb: true, quality: nil).label == "Auto → Best (USB)")
    // Twice the data only when both ends are known to be off 2.4 GHz and the link is calm.
    let fast = ConnectionQuality(link: .router, phoneBand: .ghz5, macBand: .ghz5, ping: calm)
    #expect(size(.auto(usb: false, quality: fast)) == "--max-size=1600")
    #expect(size(.auto(usb: false, quality: ConnectionQuality(link: .hotspot, macBand: .ghz5, ping: calm))) == "--max-size=1600")
    #expect(size(.auto(usb: false, quality: ConnectionQuality(link: .router, phoneBand: .ghz5, macBand: .ghz5, canPing: false))) == "--max-size=1600")
    for quality in [nil, ConnectionQuality(link: .router, phoneBand: .ghz2_4, macBand: .ghz2_4, ping: calm),
                    ConnectionQuality(link: .router, phoneBand: .ghz5, macBand: .ghz2_4, ping: calm),
                    ConnectionQuality(link: .router, phoneBand: nil, macBand: .ghz5, ping: calm),
                    ConnectionQuality(link: .router, phoneBand: .ghz5, macBand: nil, canPing: false)] {
        let settings = StreamSettings.auto(usb: false, quality: quality)
        #expect(size(settings) == "--max-size=1280" && settings.arguments.contains("--video-bit-rate=4M"))
    }
    let weak = StreamSettings.auto(usb: false, quality: ConnectionQuality(link: .router, phoneBand: .ghz5, macBand: .ghz5, ping: bad))
    #expect(size(weak) == "--max-size=1024" && weak.arguments.contains("--video-bit-rate=2M"))
    // Every picture has a size of its own: without one, a phone that can't encode its whole screen
    // falls back to 488x1088.
    for settings in [StreamSettings.best, .lowLatency, .smooth, .sharp, .weak, .dataSaver] {
        #expect(size(settings) != nil && settings.arguments.contains { $0.hasPrefix("--max-fps=") })
    }
}

@Test func controlPanelOffersEveryQualityPresetExactlyOnce() {
    let choices = QualityPreset.panelOrder
    #expect(Set(choices) == Set(QualityPreset.allCases))
    #expect(choices.count == QualityPreset.allCases.count)
    #expect(Set(choices.map(\.shortTitle)).count == choices.count)
}

@MainActor
@Test func eachPhoneKeepsItsOwnSettings() throws {
    let suite = "profile-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(defaults: defaults, shareOptions: { nil })
    let work = Device(serial: "AAA111", state: "device", model: "Pixel_8", connection: .usb)
    let old = Device(serial: "192.168.1.9:5555", state: "device", model: "Galaxy_A54", connection: .wifi)
    state.devices = [work, old]
    state.usePhoneSettings()
    #expect(state.currentPhone == work)
    state.preset = .smooth
    state.audio = true

    state.chosenSerial = old.serial
    #expect(state.currentPhone == old)
    state.usePhoneSettings()
    #expect(state.audio)               // new to this Mac: starts with what is set now
    state.audio = false
    state.preset = .lowLag

    state.chosenSerial = work.serial
    state.usePhoneSettings()
    #expect(state.audio && state.preset == .smooth)
    // The same phone over Wi-Fi is still the same phone.
    state.devices = [Device(serial: "192.168.1.8:5555", state: "device", model: "Pixel_8", connection: .wifi)]
    state.usePhoneSettings()
    #expect(state.audio && state.preset == .smooth)

    // A mirror is never disturbed, and stays with its own phone.
    state.devices = [work, old]
    state.mirroredSerial = work.serial
    state.chosenSerial = old.serial
    #expect(state.pickDevice(from: state.devices) == work)

    // Neither the names nor the serial numbers are on disk.
    let saved = "\(defaults.persistentDomain(forName: suite) ?? [:])"
    for secret in ["Pixel", "Galaxy", "AAA111", "192.168"] { #expect(!saved.contains(secret)) }
}

@Test func theWirelessWarningIsNeverHiddenBehindMore() {
    func notice(_ id: String, always: Bool = false) -> PanelNotice { PanelNotice(id: id, text: id, alwaysShown: always) }
    let few = [notice("a"), notice("b"), notice("c")]
    #expect(PanelNotice.arrange(few).shown.map(\.id) == ["a", "b", "c"])
    #expect(PanelNotice.arrange(few).more.isEmpty)
    let many = [notice("a"), notice("b"), notice("c"), notice("wireless", always: true), notice("d")]
    #expect(PanelNotice.arrange(many).shown.map(\.id) == ["a", "wireless"])
    #expect(PanelNotice.arrange(many).more.map(\.id) == ["b", "c", "d"])
}

@MainActor
@Test func thePersonChoosesTheToolsOfThePanelAndTheToolbar() throws {
    let suite = "placement-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let placement = ToolPlacement(defaults: defaults)
    #expect(placement[.panel] == [.files, .screenshot, .record, .apps])
    #expect(placement[.toolbar] == [.screenshot, .record])

    // Four fit in the panel: another one only after one has gone.
    #expect(!placement.canToggle(.camera, in: .panel))
    placement.toggle(.camera, in: .panel)
    #expect(!placement.has(.camera, in: .panel))
    placement.toggle(.files, in: .panel)
    placement.toggle(.camera, in: .panel)
    #expect(placement[.panel] == [.screenshot, .record, .apps, .camera])
    // The list of apps is a page of the panel and never a toolbar button.
    placement.toggle(.apps, in: .toolbar)
    #expect(!placement.has(.apps, in: .toolbar))
    placement.toggle(.camera, in: .toolbar)
    #expect(ToolPlacement(defaults: defaults)[.panel] == placement[.panel])     // remembered
    #expect(ToolPlacement(defaults: defaults)[.toolbar] == [.screenshot, .record, .camera])

    // Whatever is in the settings file: unknown names, doubles and too many are left out.
    defaults.set(["files", "files", "rm -rf", "send", "record", "camera", "screenshot", "apps"], forKey: "panelTools")
    #expect(ToolPlacement(defaults: defaults)[.panel] == [.files, .send, .record, .camera])
    defaults.set([String](), forKey: "panelTools")
    #expect(ToolPlacement(defaults: defaults)[.panel].isEmpty) // an empty row is a choice too
    placement.reset()
    #expect(ToolPlacement(defaults: defaults)[.panel] == ToolPlacement.Place.panel.standard)
}

@MainActor
@Test func everyToolHasAPlaceOnTheToolsPage() {
    let listed = Tool.Section.allCases.flatMap(\.ids)
    #expect(Set(listed) == Set(Tool.ID.allCases))
    #expect(listed.count == Tool.ID.allCases.count)
    let tools = AppState(defaults: .init(suiteName: "tools-\(UUID())")!, shareOptions: { nil }).tools
    #expect(Set(tools.map(\.id)).count == tools.count) // nobody describes a tool twice
}

@Test func batteryTemperatureAndConnectionWarnInPlainSight() throws {
    let fine = PhoneBattery(percent: 80, charging: false, temperature: 30)
    let slow = ConnectionQuality(link: .router, ping: .init(times: [90, 200, 40], sent: 4))
    #expect(PanelWarning.current(battery: fine, quality: nil) == nil)
    #expect(PanelWarning.current(battery: nil, quality: nil) == nil)
    #expect(PanelWarning.current(battery: PhoneBattery(percent: 9, charging: true), quality: nil) == nil) // already on the charger
    let low = try #require(PanelWarning.current(battery: PhoneBattery(percent: 9, charging: false), quality: nil))
    #expect(low.title == "Phone battery 9%" && !low.advice.isEmpty)
    #expect(PanelWarning.current(battery: fine, quality: slow)?.title == "Weak connection")
    let both = try #require(PanelWarning.current(battery: PhoneBattery(percent: 9, charging: false, temperature: 44), quality: slow))
    for word in ["9%", "44 °C", "Weak connection"] { #expect(both.title.contains(word)) }
}
