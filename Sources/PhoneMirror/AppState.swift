import AppKit
import Combine
import ServiceManagement

/// One FPS reading from scrcpy's counter.
struct FPSReading: Equatable {
    var fps: Int
    var skipped: Int
}

/// The running mirror's frame rate, a new one every second. An object of its own: as a part of AppState it would make
/// every window of the app draw itself again each time.
@MainActor
final class FrameRate: ObservableObject {
    @Published var reading: FPSReading?
}

/// The app's "brain": current status, saved settings, and the Mirror action.
/// Wireless/hotspot actions live in AppState+Wireless.swift and the connection
/// quality check in AppState+Quality.swift.
/// Everything here runs on the main thread; slow work (adb, ping) is awaited.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    // MARK: Live status (shown in the menu, changed only by AppState's own code)

    @Published var devices: [Device] = []
    @Published var isMirroring = false {
        didSet {
            updateToolbar()
            if isMirroring != oldValue { areas.forEach { $0.mirrorChanged(self) } }
        }
    }
    @Published var busyMessage: String?          // e.g. "Connecting…"
    @Published var lastError: FriendlyError?
    @Published var launchAtLogin = false
    @Published var quality: ConnectionQuality?   // measured only while the menu is open
    @Published var isCheckingQuality = false
    let frameRate = FrameRate()                  // live, while mirroring with "Show FPS" on
    @Published var mirroringLabel: String?       // which settings the running mirror uses
    /// The phone that is used from this Mac is in Pocket mode: dark, awake, and locked when it ends (PocketMode.swift).
    @Published var mirroringInPocketMode = false {
        didSet { if mirroringInPocketMode != oldValue { updateToolbar() } }
    }
    /// "Use Phone": the screen is lit for a while although Pocket mode is on (PhoneInHand.swift).
    @Published var phoneInHand = false
    @Published var switchingScreen = false
    let phoneScreen = PhoneScreen()
    @Published var macRouterIP: String?          // the Mac's Wi-Fi router (= phone on hotspot)
    @Published var quickShareStatus = QuickShareReceiver.Status.off
    @Published var battery: PhoneBattery?        // read only while the menu is open
    /// "Record the Phone's Screen" was clicked: every mirror records until "Stop Recording". Stays on during a pause.
    @Published var recordingWanted = false {
        didSet { if !recordingWanted, recordingFile == nil { capture.recording.finish() } }
    }
    @Published var recordingFile: URL?           // the file the running mirror records into
    /// The newest screenshot or recording, for "Show in Finder" in the menu.
    @Published var lastCapture: URL?
    /// The phone's apps, once loaded ("Open an App"), for the phone they were read from.
    @Published var phoneApps: (phone: String, apps: [PhoneApp])?
    @Published var isLoadingApps = false
    /// The phone picked in the panel, when several are connected (memory only; PhonePicker.swift).
    @Published var chosenSerial: String?
    /// The phone model whose settings are in use, and whether they are being put in place right now.
    var settingsModel: String?
    var applyingProfile = false
    /// Pinned apps (AppsPage.swift).
    @Published var favorites: [PhoneApp] = [] { didSet { saveFavorites() } }
    /// Set while the app looks for a phone whose connection dropped (AppState+Reconnect.swift).
    @Published var reconnecting: Reconnect.Progress?
    var reconnectTask: Task<Void, Never>?
    var reconnects: [Date] = []
    /// Phone apps that are open in their own Mac windows (PhoneWindows.swift).
    @Published var phoneWindows: [PhoneWindow] = []
    var phoneWindowRunners: [UUID: ScrcpyRunner] = [:]
    /// A newer version that phonemirror.in announced (see UpdateCheck.swift).
    @Published var availableUpdate: NewVersion?
    var isRestarting = false

    // MARK: Saved settings (UserDefaults: the phone IP, UI choices and, since 1.4, the usage
    // count's random number and the days it last sent something; see UsageCount.swift)

    let defaults: UserDefaults

    @Published var preset: QualityPreset {
        didSet {
            defaults.set(preset.rawValue, forKey: "preset")
            rememberPhoneSettings()
        }
    }
    @Published var pocketMode: Bool {
        didSet {
            defaults.set(pocketMode, forKey: "pocketMode")
            rememberPhoneSettings()
            applyPocketMode() // at once; the mirror carries on
        }
    }
    @Published var stayAwake: Bool     { didSet { defaults.set(stayAwake, forKey: "stayAwake") } }
    @Published var realKeyboard: Bool  { didSet { defaults.set(realKeyboard, forKey: "realKeyboard") } }
    @Published var audio: Bool {
        didSet {
            defaults.set(audio, forKey: "audio")
            rememberPhoneSettings()
        }
    }
    @Published var gamepad: Bool       { didSet { defaults.set(gamepad, forKey: "gamepad") } }
    @Published var showFPS: Bool       { didSet { defaults.set(showFPS, forKey: "showFPS") } }
    /// The mirror window stays above other windows. Applies at once (the mirror restarts).
    @Published var alwaysOnTop: Bool {
        didSet {
            defaults.set(alwaysOnTop, forKey: "alwaysOnTop")
            rememberPhoneSettings()
            if isMirroring, canChangeStream, alwaysOnTop != mirroringOnTop { restartMirror() }
        }
    }
    /// The toolbar with the phone's buttons next to the mirror (MirrorToolbar.swift).
    @Published var showToolbar: Bool {
        didSet {
            defaults.set(showToolbar, forKey: "showToolbar")
            updateToolbar()
        }
    }
    /// Start the mirror again by itself after the connection dropped.
    @Published var autoReconnect: Bool { didSet { defaults.set(autoReconnect, forKey: "autoReconnect") } }
    /// "Open apps in their own window" (on) or inside the mirror (off).
    @Published var appsInOwnWindow: Bool {
        didSet { defaults.set(appsInOwnWindow, forKey: "appsInOwnWindow") }
    }
    @Published var appWindowShape: AppWindowShape {
        didSet { defaults.set(appWindowShape.rawValue, forKey: "appWindowShape") }
    }
    /// The phone's notifications on this Mac (PhoneAlerts.swift). Off by default.
    @Published var phoneAlertsOn: Bool {
        didSet {
            guard phoneAlertsOn != oldValue else { return }
            defaults.set(phoneAlertsOn, forKey: "phoneAlerts")
            applyPhoneAlerts()
        }
    }
    @Published var alertsShowText: Bool { didSet { defaults.set(alertsShowText, forKey: "phoneAlertsShowText") } }
    @Published var mutedAlertApps: Set<String> {
        didSet { defaults.set(mutedAlertApps.sorted(), forKey: "phoneAlertsMuted") }
    }
    @Published var alertsProblem: PhoneAlerts.Problem?
    var alerts: PhoneAlerts?
    @Published var autoDisableWirelessOnQuit: Bool {
        didSet { defaults.set(autoDisableWirelessOnQuit, forKey: "autoDisableWirelessOnQuit") }
    }
    @Published private(set) var visibility: ShareVisibility
    @Published private(set) var visibleUntil: Date?
    private var visibilityTimer: Timer?

    func setVisibility(_ choice: ShareVisibility, now: Date = Date()) {
        visibilityTimer?.invalidate()
        visibilityTimer = nil
        visibility = choice
        defaults.set(choice == .always, forKey: "quickShareReceive")
        visibleUntil = choice.deadline(from: now)
        if let deadline = visibleUntil {
            let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.expireVisibility() }
            }
            RunLoop.main.add(timer, forMode: .common)
            visibilityTimer = timer
        }
        applyQuickShare()
    }

    func expireVisibility(now: Date = Date()) {
        guard let deadline = visibleUntil, now >= deadline else { return }
        visibilityTimer?.invalidate()
        visibilityTimer = nil
        visibleUntil = nil
        visibility = .off
        quickShare.expire()
    }

    /// "Send anonymous usage count": on until the person switches it off.
    @Published var usageCountOn: Bool {
        didSet { usage.isOn = usageCountOn }
    }
    /// "Tell me about new versions": on until the person switches it off.
    @Published var updateCheckOn: Bool {
        didSet {
            updates.isOn = updateCheckOn
            if !updateCheckOn { availableUpdate = nil }
        }
    }

    /// Last known phone IP on the home Wi-Fi (validated before saving AND before using).
    var savedIP: String? {
        get {
            guard let ip = defaults.string(forKey: "lastPhoneIP"), Validation.isPrivateLANIPv4(ip) else { return nil }
            return ip
        }
        set {
            if let ip = newValue, Validation.isPrivateLANIPv4(ip) {
                defaults.set(ip, forKey: "lastPhoneIP")
            } else {
                defaults.removeObject(forKey: "lastPhoneIP")
            }
        }
    }
    /// Was the last wireless connection made through the phone's hotspot?
    var lastWasHotspot: Bool {
        get { defaults.bool(forKey: "lastWasHotspot") }
        set { defaults.set(newValue, forKey: "lastWasHotspot") }
    }
    let wirelessPort = 5555

    // MARK: Tools and helpers

    let adb: ADB?
    let scrcpyURL: URL?
    let scrcpy = ScrcpyRunner()
    let quickShare = QuickShareReceiver()
    let shareOptions: () -> QuickShareReceiver.Options?
    let usage: UsageCount
    let updates: UpdateCheck
    let support: SupportAsk
    /// The tests put something else here, so that no card pops up on the screen while they run.
    var showSupportCard: (SupportAsk) -> Void = { SupportCard.shared.show($0) }
    var showUpdate: (_ version: NewVersion, _ byItself: Bool) -> Void = { UpdateWindowController.shared.show($0, installed: appVersion, byItself: $1) }
    var showThankYou: () -> Void = { ThankYouWindowController.shared.show() }
    /// One of the app's windows that wants an answer is open.
    var isAsking: () -> Bool = {
        ThankYouWindowController.shared.isVisible || UpdateWindowController.shared.isVisible || SupportCard.shared.isVisible
            || SetupWindowController.shared.isVisible || PairingWindowController.shared.isVisible
    }
    var presentError: (FriendlyError) -> Void = { $0.present() }
    let shortcuts: Shortcuts
    /// Which tools stand in the panel and in the toolbar (PanelTools.swift).
    let placement: ToolPlacement
    /// The app's areas beside mirroring (Tools.swift).
    let mac: MacTools
    let share: ShareTools
    let capture: CaptureTools
    var areaChanges: [AnyCancellable] = []
    @Published var mirroredSerial: String? {
        didSet {
            if oldValue != mirroredSerial {
                FilesWindowController.shared.refreshIfVisible()
                if mirroredSerial != nil { areas.forEach { $0.mirrorChanged(self) } }
            }
        }
    }
    private var refreshTimer: Timer?
    /// See `prepareADB`.
    private(set) var adbStart: Task<Void, Never>?
    /// Checks once an hour whether today's "opened" count still has to go (the app often runs for days).
    private var usageTimer: Timer?

    /// Hardware encoder found per phone model (memory only; nil = none found).
    private var encoderCache: [String: String?] = [:]
    /// Phones whose encoder refused our extra encoder options this session.
    private var encoderTweaksRejected: Set<String> = []
    private var toldControlIsBlocked: Set<String> = []
    /// The connection check that is running right now, if any (see AppState+Quality.swift).
    var qualitySerial: String?
    var qualityCheck: (serial: String, link: ConnectionQuality.Link, task: Task<ConnectionQuality, Never>)?
    /// What the running mirror was started with (used for the automatic retry).
    private var currentLaunch: (settings: StreamSettings, target: Device, usedTweaks: Bool, startedAt: Date,
                                startApp: String?)?
    /// Set while the app itself is starting the mirror again: what to start once the old one has ended.
    private var relaunchAfterStop: (target: Device, startApp: String?)?
    struct StreamPreferences: Equatable {
        let preset: QualityPreset
        let audio, stayAwake, realKeyboard, gamepad, showFPS: Bool
    }
    private var runningPreferences: StreamPreferences?
    private var preferences: StreamPreferences {
        StreamPreferences(preset: preset, audio: audio, stayAwake: stayAwake,
                          realKeyboard: realKeyboard, gamepad: gamepad, showFPS: showFPS)
    }
    var needsApply: Bool { isMirroring && runningPreferences != preferences }
    var recordingActive: Bool { recordingWanted || recordingFile != nil || capture.recording.isJoining }
    /// When the part that is being recorded now began. nil: nothing is being written at this moment.
    var recordingStartedAt: Date? { capture.recording.startedAt }
    var canChangeStream: Bool { !recordingActive && !isBusy }

    func applyStreamChanges() {
        guard needsApply, canChangeStream else { return }
        restartMirror()
    }
    /// The running mirror's window stays on top.
    private var mirroringOnTop = false
    /// When the battery was last read (it is read at most every 10 seconds; AppState+Phone.swift).
    var batterySerial: String?
    var batteryReadAt: Date?
    /// Watches the phone while it is in Pocket mode (see `startPocketGuard`).
    var pocketGuard: Task<Void, Never>?
    /// When the phone was woken again after its power button was pressed in Pocket mode.
    var pocketWakeUps: [Date] = []
    var pocketGuardWait = 3.0
    /// When Pocket mode was put in place again after its line had broken.
    var pocketRepairs: [Date] = []

    /// True the very first time the app runs on this Mac (nothing saved yet).
    let isFirstLaunch: Bool

    init(defaults: UserDefaults = .standard, shareOptions: @escaping () -> QuickShareReceiver.Options? = {
        guard let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return nil }
        return .init(name: QuickShareReceiver.macName(), saveFolder: folder)
    }, tools: (adb: ADB, scrcpy: URL)? = nil) { // the tests bring a pretend phone
        self.shareOptions = shareOptions
        self.defaults = defaults
        usage = UsageCount(defaults: defaults)
        updates = UpdateCheck(defaults: defaults)
        support = SupportAsk(defaults: defaults)
        shortcuts = Shortcuts(defaults: defaults)
        placement = ToolPlacement(defaults: defaults)
        mac = MacTools(defaults: defaults)
        share = ShareTools(defaults: defaults)
        capture = CaptureTools(defaults: defaults)
        adb = tools?.adb ?? ToolLocator.findADB().map { ADB(executable: $0) }
        scrcpyURL = tools?.scrcpy ?? ToolLocator.findScrcpy()
        mac.icons.mayRead = tools != nil || defaults === UserDefaults.standard
        isFirstLaunch = defaults.object(forKey: "settingsVersion") == nil

        // Version 2 of the settings introduced "Auto"; switch to it once.
        if defaults.integer(forKey: "settingsVersion") < 2 {
            defaults.set(QualityPreset.auto.rawValue, forKey: "preset")
            defaults.set(2, forKey: "settingsVersion")
        }
        preset = QualityPreset(rawValue: defaults.string(forKey: "preset") ?? "") ?? .auto
        // "Pocket mode" replaced the older "Turn phone screen off" choice.
        pocketMode = defaults.object(forKey: "pocketMode") as? Bool ?? defaults.bool(forKey: "turnScreenOff")
        stayAwake = defaults.object(forKey: "stayAwake") as? Bool ?? true
        realKeyboard = defaults.bool(forKey: "realKeyboard")
        gamepad = defaults.bool(forKey: "gamepad")
        audio = defaults.bool(forKey: "audio")
        showFPS = defaults.bool(forKey: "showFPS")
        alwaysOnTop = defaults.bool(forKey: "alwaysOnTop")
        showToolbar = defaults.object(forKey: "showToolbar") as? Bool ?? true
        favorites = Self.loadFavorites(defaults)
        autoReconnect = defaults.object(forKey: "autoReconnect") as? Bool ?? true
        appsInOwnWindow = defaults.object(forKey: "appsInOwnWindow") as? Bool ?? true
        appWindowShape = AppWindowShape(rawValue: defaults.string(forKey: "appWindowShape") ?? "") ?? .phone
        phoneAlertsOn = defaults.bool(forKey: "phoneAlerts")
        alertsShowText = defaults.object(forKey: "phoneAlertsShowText") as? Bool ?? true
        mutedAlertApps = Set((defaults.stringArray(forKey: "phoneAlertsMuted") ?? []).filter(Validation.isSafePackageName))
        autoDisableWirelessOnQuit = defaults.object(forKey: "autoDisableWirelessOnQuit") as? Bool ?? true
        visibility = defaults.bool(forKey: "quickShareReceive") ? .always : .off
        usageCountOn = usage.isOn
        updateCheckOn = updates.isOn
        connectAreas()
        capture.connect(self)
    }

    // MARK: Derived values for the menu

    var toolsFound: Bool { adb != nil && scrcpyURL != nil }
    var isBusy: Bool { busyMessage != nil }
    var hasUSBDevice: Bool { devices.contains { $0.isOnCable && $0.isReady } }
    /// Any Wi-Fi adb connection means wireless debugging is on.
    var wirelessActive: Bool { devices.contains { $0.connection == .wifi } }

    /// True when a connected phone's address is the Mac's Wi-Fi router, i.e. the Mac is
    /// joined to the phone's hotspot.
    func isHotspot(_ device: Device) -> Bool {
        guard device.connection == .wifi, let ip = ADB.ipAddress(ofSerial: device.serial) else { return false }
        return ip == macRouterIP
    }
    var isOnHotspot: Bool { devices.contains { $0.isReady && isHotspot($0) } }

    var statusText: String {
        guard toolsFound else { return "adb or scrcpy not found" }
        let ready = devices.filter(\.isReady)
        let wifi = ready.first { $0.connection == .wifi }
        let usb = ready.first(where: \.isOnCable) ?? (wifi == nil ? ready.first : nil)
        let name = (usb ?? wifi)?.model.map { " (\($0))" } ?? ""
        let wifiKind = wifi.map { isHotspot($0) ? "Hotspot" : "Wi-Fi" } ?? "Wi-Fi"

        if usb != nil && wifi != nil { return "Connected via USB + \(wifiKind)\(name)" }
        if usb != nil { return "Connected via USB\(name)" }
        if wifi != nil { return "Connected via \(wifiKind)\(name)" }
        if devices.contains(where: { $0.state == "unauthorized" }) { return "Tap “Allow” on your phone" }
        return "Phone not found"
    }

    /// e.g. "Mirroring: Smooth (Wi-Fi) · 58 fps (+2 skipped)"
    var mirroringLine: String? {
        guard isMirroring, let mirroringLabel else { return nil }
        var text = "Mirroring: \(mirroringLabel)"
        if let rate = frameRate.reading {
            text += " · \(rate.fps) fps"
            if rate.skipped > 0 { text += " (+\(rate.skipped) skipped)" }
        }
        return text
    }

    var menuBarSymbol: String {
        if recordingFile != nil || cameraRecording != nil { return "record.circle" }
        if capture.webcam.isOn { return "web.camera" }
        return isMirroring ? "iphone.radiowaves.left.and.right" : "smartphone"
    }

    // MARK: Startup and status refresh

    /// Called once when the app launches.
    func start() {
        launchAtLogin = SMAppService.mainApp.status == .enabled

        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                          object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppState.shared.expireVisibility() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification,
                                                          object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppState.shared.macWillSleep() }
        }

        let adbStart = prepareADB()
        Task {
            await adbStart.value
            await refresh()
        }
        // Runs scrcpy once, for its version. Ready here for the first Mini Mirror or clipboard line, without the
        // person having to wait for it.
        Task.detached(priority: .utility) { _ = PhoneLink.Server.found }
        connectShortcuts()
        connectQuickShare()
        applyQuickShare()
        applyPhoneAlerts()
        areas.forEach { $0.appStarted(self) }

        // The anonymous usage count: now, then once an hour in case the day has changed.
        usage.appStarted()
        let usageTimer = Timer(timeInterval: 3600, repeats: true) { _ in
            Task { @MainActor in
                AppState.shared.usage.record(.opened)
                await AppState.shared.checkForUpdateIfDue() // reads the file at most once a day
            }
        }
        usageTimer.tolerance = 600
        RunLoop.main.add(usageTimer, forMode: .common)
        self.usageTimer = usageTimer

        // Offer Wi-Fi, USB and file receiving on first launch.
        if isFirstLaunch { showSetup() }
        // Someone who already used the app gets a thank-you once (new people get it later, after
        // their first mirror; see ThankYouWindow.swift). A moment after launch, not in the way of it.
        let firstLaunch = isFirstLaunch
        Task {
            try? await Task.sleep(for: .seconds(2))
            thankIfDue(.launch, isFirstLaunch: firstLaunch)
            // A newer version? Looked for a little later, so it never competes with the start.
            try? await Task.sleep(for: .seconds(13))
            await checkForUpdateIfDue()
        }
    }

    /// adb's server must be one this app has started, not a leftover from an earlier run or version (see ADB.swift).
    /// Mirrors and windows wait for this: one that opens while the old server is being stopped loses its phone.
    @discardableResult
    func prepareADB() -> Task<Void, Never> {
        let task = Task { [adb] () -> Void in await adb?.ensureOwnServer() }
        adbStart = task
        return task
    }

    func menuOpened() {
        mac.icons.panelChanged(isOpen: true)
        expireVisibility()
        launchAtLogin = SMAppService.mainApp.status == .enabled
        Task {
            await refresh()
            checkQualityIfNeeded()
            await readBatteryIfNeeded()
        }
        refreshTimer?.invalidate()
        // .common mode so the timer also fires while the menu is being shown.
        let timer = Timer(timeInterval: 3, repeats: true) { _ in
            Task { @MainActor in
                await AppState.shared.refresh()
                AppState.shared.checkQualityIfNeeded()
                await AppState.shared.readBatteryIfNeeded()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    func menuClosed() {
        mac.icons.panelChanged(isOpen: false)
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    /// Ask adb which phones are connected (and which router the Mac's Wi-Fi uses).
    func refresh() async {
        guard let adb else { return }
        let found = await adb.devices(), router = MacNetwork.wifiRouterIP()
        // Only news: this runs every three seconds, and every change draws the whole panel again.
        if devices != found { devices = found }
        if macRouterIP != router { macRouterIP = router }
        usePhoneSettings()
    }

    // MARK: Mirror

    /// - startApp: open this app on the phone as the mirror starts ("Open an App").
    func mirror(startApp: String? = nil) {
        guard !isMirroring, !isBusy else { return }
        busyMessage = "Looking for your phone…"
        Task { await mirrorNow(startApp: startApp) }
    }

    private func mirrorNow(startApp: String?) async {
        // A recording that was asked for but couldn't start must not carry over to the next mirror.
        defer { if !isMirroring { recordingWanted = false } }
        guard let adb, scrcpyURL != nil else { return show(.toolsMissing) }
        defer { busyMessage = nil }

        await adbStart?.value
        var found = await adb.devices()
        macRouterIP = MacNetwork.wifiRouterIP()
        var target = pickDevice(from: found)

        // No phone? Try reconnecting to the addresses we remember.
        var reconnectOutput = ""
        if target == nil {
            for ip in reconnectAddresses() {
                busyMessage = "Reconnecting to \(ip)…"
                reconnectOutput = await adb.connect(ip: ip, port: wirelessPort).output
                try? await Task.sleep(for: .milliseconds(500))
                found = await adb.devices()
                target = pickDevice(from: found)
                if target != nil { break }
            }
        }
        // A phone paired without a cable is connected by adb itself, and adb only does that for
        // phones this Mac has paired with (it checks). It needs a moment after it hears the
        // phone's announcement, so wait briefly when one is on the network. The app never
        // connects to an announced phone itself: any device on the Wi-Fi can announce one.
        if target == nil, await adb.mdnsServices().contains(where: { $0.kind == .connect }) {
            busyMessage = "Waiting for your phone…"
            for _ in 0..<8 where target == nil {
                try? await Task.sleep(for: .milliseconds(500))
                found = await adb.devices()
                target = pickDevice(from: found)
            }
        }
        devices = found

        guard let target else {
            if found.contains(where: { $0.state == "unauthorized" }) { return show(.unauthorized()) }
            return show(.phoneNotFound(details: reconnectOutput))
        }

        usePhoneSettings()
        let settings = await streamSettings(for: target)
        await launch(settings, on: target, safeMode: encoderTweaksRejected.contains(encoderKey(target)),
                     startApp: startApp)
    }

    /// Last home Wi-Fi IP, and (if the last wireless connection was through the phone's
    /// hotspot) the Mac's current Wi-Fi router, which is the phone on a hotspot.
    func reconnectAddresses() -> [String] {
        var addresses: [String] = []
        let hotspotIP = lastWasHotspot ? macRouterIP : nil
        if let hotspotIP { addresses.append(hotspotIP) }
        if let savedIP, savedIP != hotspotIP { addresses.append(savedIP) }
        return addresses
    }

    /// Prefer a ready USB phone, then a ready Wi-Fi phone (private IPs only), and Android Studio's emulator last.
    /// Passing its exact serial with `-s` avoids the "multiple devices" error.
    func pickDevice(from list: [Device]) -> Device? {
        if mirroredSerial == nil, let chosen = list.first(where: { $0.serial == chosenSerial && $0.isReady }) { return chosen }
        return Self.readyDevice(in: list, pinnedTo: mirroredSerial)
    }

    static func readyDevice(in list: [Device], pinnedTo serial: String?) -> Device? {
        if let serial { return list.first { $0.serial == serial && $0.isReady } }
        let ready = list.filter(\.isReady)
        if let usb = ready.first(where: \.isOnCable) { return usb }
        return ready.first { device in
            device.connection == .wifi &&
            (Validation.privateHostPort(device.serial) != nil || device.serial.contains("._adb-tls-connect._tcp"))
        } ?? ready.first(where: \.isEmulator)
    }

    /// Turn the chosen preset into concrete settings. "Auto" looks at the connection:
    /// USB → Best, fast Wi-Fi → Sharp, other Wi-Fi → Smooth, weak Wi-Fi → smaller, half the data.
    func streamSettings(for target: Device) async -> StreamSettings {
        switch preset {
        case .best:       return .best
        case .smooth:     return .smooth
        case .sharp:      return .sharp
        case .lowLag:     return .dataSaver
        case .lowLatency: return .lowLatency
        case .auto:
            if target.connection == .usb { return .auto(usb: true, quality: nil) }
            busyMessage = "Checking Wi-Fi quality…"
            return .auto(usb: false, quality: await recentQuality(for: target))
        }
    }

    /// Hardware encoders are looked up per phone model.
    private func encoderKey(_ device: Device) -> String { device.model ?? device.serial }

    /// Finds the phone's hardware H.264 encoder once (`scrcpy --list-encoders`), then
    /// remembers it in memory for this session.
    private func hardwareEncoder(for target: Device) async -> String? {
        let key = encoderKey(target)
        if let cached = encoderCache[key] { return cached }
        guard let adb, let scrcpyURL else { return nil }
        busyMessage = "Checking your phone’s video encoder…"
        let result = await ProcessRunner.run(scrcpyURL, ["-s", target.serial, "--list-encoders"],
                                             environment: adb.environment, timeout: 20)
        let name = ScrcpyOutput.hardwareH264Encoder(in: result.combinedOutput)
        encoderCache[key] = .some(name)
        return name
    }

    /// Start scrcpy with the given settings.
    /// - safeMode: leave out the extra encoder options (used after the phone rejected them).
    /// - startApp: open this app on the phone as the mirror starts.
    private func launch(_ settings: StreamSettings, on target: Device, safeMode: Bool,
                        startApp: String? = nil) async {
        // A phone that waited dark for a mirror that isn't coming locks itself.
        defer { if !isMirroring { endPocketMode() } }
        guard let adb, let scrcpyURL else { return show(.toolsMissing) }

        // Dark first, then the mirror. On a restart the phone is still dark, or in the hand, and stays that way.
        var pocketProblem: FriendlyError?
        if pocketMode { pocketProblem = await enterPocketMode(target.serial) } else { await phoneScreen.settled() }

        var encoder: String?
        if settings.wantsHardwareEncoder && !safeMode {
            encoder = await hardwareEncoder(for: target)
        }

        var arguments = MirrorOptions.basics(serial: target.serial)
        arguments += settings.scrcpyArguments(hardwareEncoder: encoder, safeMode: safeMode)
        let recording = recordingWanted && !capture.recording.isPaused ? capture.newFile(.recording)?.url : nil
        let options = MirrorOptions(stayAwake: stayAwake, realKeyboard: realKeyboard, gamepad: gamepad,
                                    audio: audio, showFPS: showFPS, overWiFi: target.connection == .wifi,
                                    alwaysOnTop: alwaysOnTop, recordTo: recording?.path, startApp: startApp)
        arguments += options.arguments

        do {
            frameRate.reading = nil
            try scrcpy.start(executable: scrcpyURL, arguments: arguments, environment: adb.environment,
                             onLine: { [weak self] line in
                                 if PhoneRecording.hasBegun(line) {
                                     DispatchQueue.main.async { MainActor.assumeIsolated { self?.capture.recording.began() } }
                                 }
                                 if ScrcpyOutput.saysControlIsBlocked(line) {
                                     DispatchQueue.main.async { MainActor.assumeIsolated { self?.controlIsBlocked(on: target, line) } }
                                 }
                                 guard let reading = ScrcpyOutput.fps(in: line) else { return }
                                 DispatchQueue.main.async {
                                     MainActor.assumeIsolated {
                                         self?.frameRate.reading = FPSReading(fps: reading.fps, skipped: reading.skipped)
                                     }
                                 }
                             },
                             onExit: { [weak self] exitCode, output, stoppedByUser in
                                 self?.mirroringEnded(exitCode: exitCode, output: output, stoppedByUser: stoppedByUser)
                             })
            runningPreferences = preferences
            isMirroring = true
            SupportCard.shared.close() // it would sit in front of the mirror
            mirroringOnTop = options.alwaysOnTop
            recordingFile = recording
            mirroredSerial = target.serial
            mirroringLabel = settings.label + (safeMode && settings.usesEncoderTweaks(hardwareEncoder: nil) ? " – basic mode" : "")
            lastError = nil
            currentLaunch = (settings, target, !safeMode && settings.usesEncoderTweaks(hardwareEncoder: encoder), Date(),
                             startApp)
            usage.record(.mirrored)
            applyPocketMode() // the switch may have been used while the mirror was starting
            if let pocketProblem { show(pocketProblem) }
        } catch {
            mirroredSerial = nil
            recordingWanted = false
            show(FriendlyError(title: "Couldn’t start the mirror.",
                               advice: "Click “Mirror Phone” again. If it keeps happening, download Phone Mirror again from phonemirror.in and replace the copy in your Applications folder.",
                               details: error.localizedDescription))
        }
    }

    /// Clicks do nothing in the mirror, and the person can't know why. Said once per phone: watching still works, and
    /// not everybody can switch it on (Xiaomi wants a SIM card for it).
    private func controlIsBlocked(on phone: Device, _ line: String) {
        guard isMirroring, mirroredSerial == phone.serial, toldControlIsBlocked.insert(encoderKey(phone)).inserted else { return }
        show(.controlBlocked(details: line))
    }

    /// Starts the mirror on a phone that has just come back, with the settings as they are now.
    func launchAgain(on phone: Device) async {
        guard !isMirroring else { return }
        busyMessage = "Restarting mirror…"
        defer { busyMessage = nil }
        let settings = await streamSettings(for: phone)
        await launch(settings, on: phone, safeMode: encoderTweaksRejected.contains(encoderKey(phone)))
    }

    private func mirroringEnded(exitCode: Int32, output: String, stoppedByUser: Bool) {
        isMirroring = false
        mirroringOnTop = false
        finishRecording()
        if relaunchAfterStop == nil { mirroredSerial = nil }
        mirroringLabel = nil
        frameRate.reading = nil
        let launched = currentLaunch
        currentLaunch = nil

        // The app stopped this mirror itself in order to start it again (see `restartMirror`). Pocket mode carries on.
        if let again = relaunchAfterStop {
            relaunchAfterStop = nil
            busyMessage = "Restarting mirror…"
            Task {
                defer { busyMessage = nil }
                let settings = await streamSettings(for: again.target)
                await launch(settings, on: again.target,
                             safeMode: encoderTweaksRejected.contains(encoderKey(again.target)), startApp: again.startApp)
            }
            return
        }

        // Exit code 0 = you closed the window. Anything else is a problem.
        let failed = !stoppedByUser && exitCode != 0
        // If the phone's encoder refused our extra options, quietly try once more
        // with plain settings (and remember that for this phone).
        if failed, let launched, launched.usedTweaks,
           Date().timeIntervalSince(launched.startedAt) < 20,
           ScrcpyOutput.looksLikeEncoderError(output) {
            encoderTweaksRejected.insert(encoderKey(launched.target))
            Task { await launch(launched.settings, on: launched.target, safeMode: true, startApp: launched.startApp) }
            return
        }
        endPocketMode() // the phone locks itself
        if failed {
            // What was recorded so far is saved; the mirror that comes back doesn't record.
            capture.endedEarly = recordingWanted
            recordingWanted = false
            if let launched,
               reconnectIfPossible(to: launched.target, ranFor: Date().timeIntervalSince(launched.startedAt),
                                   exitCode: exitCode, stoppedByUser: stoppedByUser, output: output) { return }
            show(.fromScrcpy(exitCode: exitCode, output: output))
        }
        // The mirror is over (closed by the person or stopped): so is the recording. The next
        // mirror doesn't record unless "Record the Phone's Screen" is clicked again.
        recordingWanted = false
        // It worked for a while and ended normally: a good moment for a first-time thank-you, and on
        // later days for asking for support (once a week at most; SupportCard.swift).
        if stoppedByUser || exitCode == 0, let launched, Date().timeIntervalSince(launched.startedAt) >= 30 {
            thankIfDue(.itJustWorked, isFirstLaunch: isFirstLaunch)
            somethingWorked()
        }
        // A newer version found while mirroring waited until now, so it never interrupted.
        presentUpdateIfDue()
        Task { await refresh() }
    }

    func stopMirroring() {
        relaunchAfterStop = nil
        scrcpy.stop(grace: stopGrace)
    }

    /// Stops the running mirror and starts it again with the selected preset and the options as they
    /// are now. The window closes and comes back about two seconds later.
    /// - startApp: open this app on the phone when the mirror is back.
    func restartMirror(startApp: String? = nil) {
        guard isMirroring, let launched = currentLaunch else { return }
        relaunchAfterStop = (launched.target, startApp)
        scrcpy.stop(grace: stopGrace)
    }

    /// A mirror that records gets longer to stop: scrcpy finishes writing the video file first.
    private var stopGrace: TimeInterval { recordingFile == nil ? 3 : 15 }

    // MARK: Recording

    /// "Record the Phone's Screen": starts the mirror (or starts it again) with recording on, after the
    /// countdown if there is one. Asked again during the countdown, it is called off.
    func startRecording() {
        if capture.countdown.isRunning { return capture.countdown.cancel() }
        if capture.recording.isPaused { return resumeRecording() }
        guard !recordingActive, !isBusy else { return }
        guard capture.recordingDelay > 0 else { return beginRecording() }
        Task { if await capture.countdown.run(capture.recordingDelay, for: "Recording") { beginRecording() } }
    }

    private func beginRecording() {
        guard !recordingActive, !isBusy else { return NSSound.beep() } // something else began during the countdown
        guard capture.folders.place(for: .recording) != nil else {
            return show(FriendlyError(title: "Couldn’t find your Movies folder.", advice: "Nothing was recorded."))
        }
        recordingWanted = true
        if isMirroring { restartMirror() } else { mirror() }
    }

    /// "Stop Recording": the video is saved and the mirror carries on without recording.
    func stopRecording() {
        guard recordingWanted else { return }
        recordingWanted = false
        // During a pause the mirror doesn't record, so it needn't start again.
        if recordingFile != nil, relaunchAfterStop == nil { restartMirror() }
    }

    /// Pausing ends the video file and going on begins another one; they become one video at the end
    /// (Recording.swift). Both start the mirror again.
    var canPauseRecording: Bool {
        recordingWanted && isMirroring && !isBusy && relaunchAfterStop == nil
            && (capture.recording.isPaused || recordingStartedAt != nil)
    }

    func pauseRecording() {
        guard canPauseRecording, !capture.recording.isPaused else { return }
        capture.recording.pause()
        restartMirror()
    }

    func resumeRecording() {
        guard canPauseRecording, capture.recording.isPaused else { return }
        capture.recording.resume()
        restartMirror()
    }

    /// After a mirror that recorded: keep the video, or remove the file if nothing was written
    /// into it (the mirror ended before the first picture arrived).
    private func finishRecording() {
        guard let file = recordingFile else { return }
        recordingFile = nil
        capture.recording.partEnded(file)
        if !recordingWanted { capture.recording.finish() }
    }

    /// The same for a recording of the phone's camera, which always is one file.
    func keepRecording(_ file: URL) {
        capture.cameraClock.reset()
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        if let size, size > 0 {
            capture.finished(file, kind: .camera)
            capture.check(file, kind: .camera)
        } else if size == 0 {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// A free file name like "Phone Recording 2026-11-26 at 14.03.12.mp4" in the given folder ("… (2).mp4" if
    /// that is taken).
    static func freeCaptureFile(in directory: URL, prefix: String, ending: String, now: Date = Date()) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "\(prefix) \(formatter.string(from: now))"
        var candidate = directory.appendingPathComponent("\(base).\(ending)")
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base) (\(number)).\(ending)")
            number += 1
        }
        return candidate
    }

    // MARK: Files

    /// Opens the "Phone Files" window (drag files in and out of the phone).
    func showFiles() {
        FilesWindowController.shared.show()
    }

    /// Opens the "Send to Phone" window (SendWindow.swift).
    func showSend() {
        SendWindowController.shared.show()
    }

    /// The version of this copy of the app, e.g. "1.3.1" (from Info.plist).
    static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    /// Where the newest version can be downloaded.
    static let downloadPage = URL(string: "https://www.phonemirror.in/download/")!

    /// Opens the website's download page in the browser, for updating by hand: download, drag to
    /// Applications, Replace.
    func openDownloadPage() {
        NSWorkspace.shared.open(Self.downloadPage)
    }

    // MARK: New versions (UpdateCheck.swift)

    /// Looks at phonemirror.in for a newer version (at most once a day) and, if there is one, shows
    /// the update window at a calm moment.
    func checkForUpdateIfDue() async {
        switch await updates.check() {
        case .newer(let version): availableUpdate = version
        case .upToDate:           availableUpdate = nil
        case .couldNotCheck, .notDue: break
        }
        presentUpdateIfDue()
    }

    /// Shows the update window by itself only when nothing else is going on, and not while "Later" is
    /// running. A mirror that failed doesn't keep it back: the new version may be the cure.
    func presentUpdateIfDue() {
        guard let version = availableUpdate else { return }
        guard updates.mayPresent(version, busy: !mayInterrupt) else { return }
        showUpdate(version, true)
    }

    /// The "Update to …" line at the top of the menu: shows the window, "Later" or not.
    func showUpdateWindow() {
        if let version = availableUpdate { showUpdate(version, false) }
    }

    var isFreeToUpdate: Bool {
        !isMirroring && !isBusy && !recordingActive && phoneWindows.isEmpty && !PhoneSending.shared.step.isBusy
            && !FileBrowser.shared.transfers.isBusy && !QuickSharePrompts.shared.isBusy && !areas.contains { $0.isBusy }
    }

    /// May one of the app's windows come up by itself now? Nothing is running or being connected again, and no
    /// other window of the app wants an answer.
    var mayInterrupt: Bool { isFreeToUpdate && reconnecting == nil && !isAsking() }

    /// The "Update Now" button. Never in the middle of something: the app has to close for it.
    func updateNow(_ model: UpdateWindowModel) {
        guard isFreeToUpdate else {
            return FriendlyError.info("Phone Mirror is busy.",
                                      "Stop the mirror, close the phone’s windows and let transfers finish. Then click Update Now again.")
        }
        model.updateNow()
    }

    /// The new version is in place of this one: start it, then quit. Returns false if it didn't start.
    func restartAfterUpdate() async -> Bool {
        let settings = NSWorkspace.OpenConfiguration()
        settings.createsNewApplicationInstance = true
        settings.arguments = [Updater.afterUpdate, String(ProcessInfo.processInfo.processIdentifier)]
        guard (try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: settings)) != nil else { return false }
        isRestarting = true
        NSApp.terminate(nil)
        return true
    }

    func updateLater(_ version: NewVersion) {
        updates.snooze(version)
    }

    /// "Check for Updates…": looks right now. If phonemirror.in can't be reached, the download page
    /// opens in the browser instead, as it did before there was a check.
    func checkForUpdatesNow() {
        guard !isBusy else { return }
        Task {
            busyMessage = "Looking for a new version…"
            let outcome = await updates.check(force: true)
            busyMessage = nil
            switch outcome {
            case .newer(let version):
                availableUpdate = version
                showUpdateWindow()
            case .upToDate:
                availableUpdate = nil
                FriendlyError.info("You have the newest version.", "Phone Mirror \(Self.appVersion) is the newest version there is.")
            case .couldNotCheck, .notDue:
                openDownloadPage()
            }
        }
    }

    /// Opens the "Pair Without Cable" window (Android 11+ wireless debugging with a QR code).
    func showPairing() {
        PairingWindowController.shared.show()
    }

    /// Opens the connection and sharing guide.
    func showSetup() {
        SetupWindowController.shared.show()
    }

    // MARK: Launch at login

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            show(FriendlyError(title: "Couldn’t change “Launch at login”.",
                               advice: "Make sure Phone Mirror is in your Applications folder, then try again. You can also check System Settings → General → Login Items.",
                               details: error.localizedDescription))
        }
        if SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Errors

    func show(_ error: FriendlyError) {
        lastError = error
        busyMessage = nil
        if capture.presentation.holds(error) { return } // not in front of an audience; it is shown afterwards
        presentError(error)
    }

    func showLastErrorDetails() {
        guard let lastError else { return }
        FriendlyError.showDetails(lastError.details.isEmpty
                                  ? "\(lastError.title)\n\n\(lastError.advice)"
                                  : lastError.details)
    }

    func showScrcpyOutput() {
        FriendlyError.showDetails(scrcpy.recentOutput)
    }

    // MARK: Quit

    /// The mirror and the phone's windows. All of them are asked first and waited for afterwards, so that five
    /// windows don't take five times as long: a Mac that shuts down doesn't wait for ever.
    func stopScrcpyForQuit() {
        scrcpy.askToStop()
        phoneWindowRunners.values.forEach { $0.askToStop() }
        scrcpy.stopAndWait(grace: recordingFile == nil ? 2 : 8)
        phoneScreen.endAndWait()              // a phone in Pocket mode locks itself
        finishRecording()
        for window in phoneWindows {
            phoneWindowRunners[window.id]?.stopAndWait(grace: window.recording == nil ? 2 : 8)
            if let file = window.recording { keepRecording(file) }
        }
    }

    /// Called when the app quits: close the mirror window, and (if enabled)
    /// switch wireless debugging off. Runs synchronously with short timeouts.
    func cleanupForQuit() {
        reconnectTask?.cancel()
        alerts?.stop()                        // takes the phone's notifications off this Mac
        stopScrcpyForQuit()
        FileBrowser.shared.transfers.cancel() // don't leave a half-finished copy running
        quickShare.stopAndWait()              // stop listening; half-received files are removed
        PhoneSending.shared.stopAndWait()     // tell a phone that is receiving right now
        areas.forEach { $0.quit(self) }
        LinkRegistry.shared.closeAllAndWait()

        // Quitting only to come back as the new version isn't a reason to disconnect the phone.
        guard autoDisableWirelessOnQuit, !isRestarting, let adb else { return }
        let current = adb.devicesBlocking()
        guard current.contains(where: { $0.connection == .wifi }) else { return }

        let announced = ADB.parseMDNSServices(adb.runBlocking(["mdns", "services"], timeout: 3).stdout)
        let paired = Set(announced.filter { $0.kind == .connect }.map { "\($0.ip):\($0.port)" })
        let plan = Self.wirelessOffPlan(current, pairedAddresses: paired, savedIP: nil, port: wirelessPort)
        for command in plan.phone.map(\.arguments) + plan.disconnect {
            _ = adb.runBlocking(command)
        }
    }
}
