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
