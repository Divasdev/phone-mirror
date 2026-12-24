import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Phone apps in the Mac's Dock. "Add to Mac" makes a small launcher with the phone app's name and icon in
/// ~/Applications/Phone Mirror Apps. It can stand in the Dock, Spotlight finds it, and a click on it opens the app
/// in its own window.
///
/// The launcher itself does almost nothing (Launcher/main.m): it gives Phone Mirror a document with a random number,
/// and ends. Which app that is, is only written down here. So nothing else can make Phone Mirror open an app: there
/// is no web address for it, and a number that this app didn't give away itself is refused.
struct PhoneLauncher: Identifiable, Equatable {
    let id: String
    let app: PhoneApp
    /// Which phone it is for, as the salted fingerprint of its model (PhonePicker.swift). Empty: any.
    var phone: String

    static let key = "phoneLaunchers", most = 100

    static func newID() -> String { (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined() }
    static func isID(_ text: String) -> Bool { text.utf8.count == 32 && text.allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase } }

    static func load(_ defaults: UserDefaults) -> [PhoneLauncher] {
        var seen = Set<String>()
        return ((defaults.array(forKey: key) as? [[String: String]]) ?? []).compactMap { entry -> PhoneLauncher? in
            guard let id = entry["id"], isID(id), seen.insert(id).inserted,
                  let package = entry["package"], Validation.isSafePackageName(package) else { return nil }
            return PhoneLauncher(id: id, app: PhoneApp(name: QuickShareInbound.cleanLabel(entry["name"] ?? "", fallback: package),
                                                       package: package, builtIn: false), phone: entry["phone"] ?? "")
        }
    }

    static func save(_ all: [PhoneLauncher], to defaults: UserDefaults) {
        defaults.set(all.map { ["id": $0.id, "name": $0.app.name, "package": $0.app.package, "phone": $0.phone] }, forKey: key)
    }
}

/// The launcher as a file: a small Mac app.
enum LauncherBundle {
    static let prefix = "in.phonemirror.launcher.", ending = "phoneapp"
    enum Problem: Error { case notSigned(String), noRoom }

    /// Builds and signs it in a private temporary folder, then moves it to its place. Never replaces anything.
    static func make(_ launcher: PhoneLauncher, icon: Data, stub: URL, opens app: URL, in folder: URL) throws -> URL {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent("phone-mirror-launcher-\(UUID().uuidString)")
        try files.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: work) }
        let bundle = work.appendingPathComponent("app.app"), contents = bundle.appendingPathComponent("Contents")
        let programs = contents.appendingPathComponent("MacOS"), resources = contents.appendingPathComponent("Resources")
        try files.createDirectory(at: programs, withIntermediateDirectories: true)
        try files.createDirectory(at: resources, withIntermediateDirectories: true)

        let program = programs.appendingPathComponent("launcher")
        try Data(contentsOf: stub).write(to: program)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        try icon.write(to: resources.appendingPathComponent("AppIcon.icns"))
        try Data(launcher.id.utf8).write(to: resources.appendingPathComponent("open.\(ending)"))
        let info: [String: Any] = [
            "CFBundleIdentifier": prefix + launcher.id, "CFBundleName": launcher.app.name, "CFBundleDisplayName": launcher.app.name,
            "CFBundleExecutable": "launcher", "CFBundleIconFile": "AppIcon", "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "LSMinimumSystemVersion": "14.0",
            "LSUIElement": true, "NSHighResolutionCapable": true, "PMAppPath": app.path,
            "NSHumanReadableCopyright": "Opens the app on your phone. Made by Phone Mirror.",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        try sign(bundle)

        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = fileName(launcher.app.name)
        for number in 1...99 {
            let place = folder.appendingPathComponent(number == 1 ? "\(name).app" : "\(name) \(number).app")
            // `moveItem` never replaces. A name that was taken in the meantime is simply the next try.
            if files.fileExists(atPath: place.path) { continue }
            do { try files.moveItem(at: bundle, to: place) } catch CocoaError.fileWriteFileExists { continue }
            return place
        }
        throw Problem.noRoom
    }

    /// A Mac only starts signed programs. This signature is made on this Mac and says who made the app to nobody.
    private static func sign(_ bundle: URL) throws {
        guard let codesign = ToolLocator.verifiedExecutable(atPath: "/usr/bin/codesign", allowedPrefixes: ["/usr/bin/"]) else {
            throw Problem.notSigned("codesign is missing")
        }
        let result = ProcessRunner.runBlocking(codesign, ["--force", "--sign", "-", "--options", "runtime", bundle.path],
                                               environment: ProcessRunner.safeEnvironment(adbPath: nil), timeout: 30)
        guard result.succeeded, ToolLocator.BuiltInTools.isExactlyAsSigned(bundle) else { throw Problem.notSigned(result.combinedOutput) }
    }

    static func fileName(_ name: String) -> String {
        let clean = QuickShareInbound.cleanFileName(String(String.UnicodeScalarView(name.unicodeScalars.map { $0 == "/" ? "-" : $0 })))
        return String(clean.prefix(60)).trimmingCharacters(in: .whitespaces)
    }

    /// The number of a launcher this app has made. nil for every other app.
    static func id(of bundle: URL) -> String? {
        let info = bundle.appendingPathComponent("Contents/Info.plist")
        guard bundle.pathExtension == "app", (try? bundle.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])).map({ $0.isDirectory == true && $0.isSymbolicLink != true }) == true,
              let data = try? Data(contentsOf: info), data.count < 100_000,
              let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let name = values["CFBundleIdentifier"] as? String, name.hasPrefix(prefix) else { return nil }
        let id = String(name.dropFirst(prefix.count))
        return PhoneLauncher.isID(id) ? id : nil
    }

    /// The number in a document that a launcher handed over. The document has to lie in the launcher it belongs to.
    static func id(from document: URL) -> String? {
        guard document.isFileURL, document.pathExtension == ending,
              (try? document.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])).map({ $0.isRegularFile == true && $0.fileSize == 32 }) == true,
              let data = try? Data(contentsOf: document) else { return nil }
        let id = String(decoding: data, as: UTF8.self)
        return PhoneLauncher.isID(id) && self.id(of: bundle(around: document)) == id ? id : nil
    }

    static func bundle(around document: URL) -> URL {
        document.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// A Mac icon file with the sizes the Dock, Finder and Spotlight ask for.
    static func icns(_ draw: (Int) -> CGImage?) -> Data? {
        let sizes = [16, 32, 128, 256, 512].compactMap(draw), data = NSMutableData()
        guard sizes.count == 5, let file = CGImageDestinationCreateWithData(data, UTType.icns.identifier as CFString, sizes.count, nil) else { return nil }
        for image in sizes { CGImageDestinationAddImage(file, image, nil) }
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}

/// The launchers of this Mac: making, finding, opening and removing them.
@MainActor
final class DockApps: ObservableObject {
    @Published private(set) var launchers: [PhoneLauncher]
    /// Where they are now. People may move them, e.g. to the Desktop.
    @Published private(set) var places: [String: URL] = [:]
    /// The name of the app that is being added.
    @Published private(set) var adding: String?
    @Published var justAdded: String?
    let opening = AppOpening()

    let folder: URL
    private let defaults: UserDefaults
    /// The launcher's program inside Phone Mirror. nil when this copy of the app has none.
    var stub: URL?
    var phoneMirror = Bundle.main.bundleURL
    /// Tests must not look around on the person's Mac, throw things in their Trash or open windows.
    var findElsewhere: (String) -> URL? = { _ in nil }
    var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    var showsWindow = true
    private var waiting: [URL] = [], hasStarted = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
        launchers = PhoneLauncher.load(defaults)
        guard defaults === UserDefaults.standard else {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-launchers-\(UUID().uuidString)")
            showsWindow = false
            return
        }
        folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Phone Mirror Apps", isDirectory: true)
        let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true).resolvingSymlinksInPath()
        stub = ToolLocator.verifiedExecutable(atPath: helpers.appendingPathComponent("phone-app").path, allowedPrefixes: [helpers.path + "/"])
        findElsewhere = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: LauncherBundle.prefix + $0) }
    }

    func launcher(for app: PhoneApp, phone: String) -> PhoneLauncher? { launchers.first { $0.app.package == app.package && $0.phone == phone } }

    // MARK: Adding and removing

    /// "Add to Mac": for the phone that is connected now. If it is there already, it is shown.
    func add(_ app: PhoneApp, _ state: AppState) {
        guard adding == nil, Validation.isSafePackageName(app.package) else { return }
        guard let stub, launchers.count < PhoneLauncher.most else {
            return state.show(stub == nil ? FriendlyError(title: "A part of Phone Mirror is missing.", advice: "Please download Phone Mirror again.")
                              : FriendlyError(title: "That’s a lot of phone apps.", advice: "Remove one from this Mac first."))
        }
        let phone = state.currentPhone.flatMap { $0.isReady ? $0 : nil }, icons = state.mac.icons
        let fingerprint = phone?.model.map { PhoneProfiles(defaults: defaults).id(for: $0) } ?? ""
        findPlaces()
        if let made = launcher(for: app, phone: fingerprint), places[made.id] != nil {
            justAdded = made.id
            return show(state)
        }
        adding = app.name
        justAdded = nil
        show(state)
        let launcher = PhoneLauncher(id: PhoneLauncher.newID(), app: app, phone: fingerprint)
        let folder = folder, phoneMirror = phoneMirror
        Task {
            defer { adding = nil }
            var picture = icons.picture(app.package)
            if let phone, let adb = state.adb, let full = await icons.full(app.package, adb: adb, phone: phone) { picture = full }
            do {
                guard let icon = LauncherBundle.icns({ MacIcon.draw(picture, app: app, size: $0) }) else { throw LauncherBundle.Problem.noRoom }
                let place = try await Task.detached(priority: .userInitiated) {
                    try LauncherBundle.make(launcher, icon: icon, stub: stub, opens: phoneMirror, in: folder)
                }.value
                // An older one for the same app and phone whose file is gone makes room for this one.
                launchers.removeAll { $0.app.package == app.package && $0.phone == fingerprint && places[$0.id] == nil }
                launchers.append(launcher)
                PhoneLauncher.save(launchers, to: defaults)
                places[launcher.id] = place
                justAdded = launcher.id
                if defaults === UserDefaults.standard { LSRegisterURL(place as CFURL, true) } // Spotlight and the Dock know it at once
                icons.tidy(state)
            } catch {
                state.show(FriendlyError(title: "Couldn’t add “\(app.name)” to this Mac.",
                                         advice: "Check that there is room on the disk, then try again.", details: "\(error)"))
            }
        }
    }

    /// Puts the launcher in the Trash. Only a launcher that this app has made.
    func remove(_ launcher: PhoneLauncher, _ state: AppState) {
        findPlaces()
        if let place = places[launcher.id] {
            guard LauncherBundle.id(of: place) == launcher.id else { return }
            do { try trash(place) } catch {
                return state.show(FriendlyError(title: "Couldn’t remove “\(launcher.app.name)”.",
                                                advice: "Move it to the Trash in Finder instead.", details: error.localizedDescription))
            }
        }
        places[launcher.id] = nil
        launchers.removeAll { $0.id == launcher.id }
        PhoneLauncher.save(launchers, to: defaults)
        if justAdded == launcher.id { justAdded = nil }
        state.mac.icons.tidy(state)
    }

    /// Looks where the launchers are: in their folder, or where macOS knows them.
    func findPlaces() {
        var found: [String: URL] = [:]
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
            if let id = LauncherBundle.id(of: file) { found[id] = file }
        }
        for launcher in launchers where found[launcher.id] == nil {
            if let place = places[launcher.id] ?? findElsewhere(launcher.id), !place.path.contains("/.Trash"),
               LauncherBundle.id(of: place) == launcher.id { found[launcher.id] = place }
        }
        if found != places { places = found }
    }

    // MARK: Opening

    /// What a launcher handed over. Everything else is left alone.
    func open(_ urls: [URL], _ state: AppState) {
        let documents = urls.filter { $0.isFileURL && $0.pathExtension == LauncherBundle.ending }
        guard hasStarted else { return waiting += documents } // the click has started Phone Mirror: a moment
        guard let document = documents.first else { return }
        guard let id = LauncherBundle.id(from: document), let launcher = launchers.first(where: { $0.id == id }) else {
            return state.show(FriendlyError(title: "Phone Mirror doesn’t know this app.",
                                            advice: "It was made by another copy of Phone Mirror, or its settings were reset. Move it to the Trash, then add the app again."))
        }
        places[id] = LauncherBundle.bundle(around: document)
        opening.open(launcher, state)
    }

    func started(_ state: AppState) {
        hasStarted = true
        let documents = waiting
        waiting = []
        if !documents.isEmpty { open(documents, state) }
    }

    /// The person said that this launcher belongs to this phone from now on.
    func bind(_ launcher: PhoneLauncher, to phone: Device) {
        guard let model = phone.model, let index = launchers.firstIndex(where: { $0.id == launcher.id }) else { return }
        launchers[index].phone = PhoneProfiles(defaults: defaults).id(for: model)
        PhoneLauncher.save(launchers, to: defaults)
    }

    func quit() { opening.cancel() }

    // MARK: The window

    private var window: NSWindow?

    func show(_ state: AppState) {
        findPlaces()
        guard showsWindow else { return }
        if window == nil {
            let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 420),
                                     styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "Phone Apps on This Mac"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: DockAppsView(apps: self).environmentObject(state))
            window.setContentSize(NSSize(width: 440, height: 420))
            window.contentMinSize = NSSize(width: 380, height: 300)
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Opening an app from the Dock

/// From the click on a launcher to the app's window: finds the right phone, waits a few seconds for it if it has to,
/// asks when it isn't clear, and says so when there is none. It never waits for ever and never picks another phone
/// by itself.
@MainActor
final class AppOpening: ObservableObject {
    enum Step: Equatable {
        case looking, opening
        case which([Device], isOther: Bool)
        case problem(title: String, text: String)
    }

    @Published private(set) var step: Step?
    private(set) var launcher: PhoneLauncher?
    var always = false
    /// Seconds to look for the phone, and until another one is offered instead.
    var patience = 8.0, offersOthersAfter = 3.0
    var showsCard = true
    private weak var state: AppState?
    private var task: Task<Void, Never>?, card: NSPanel?, closing: NSObjectProtocol?

    var isBusy: Bool { step != nil }

    func open(_ launcher: PhoneLauncher, _ state: AppState) {
        if self.launcher == launcher, step == .looking || step == .opening { return showCard() } // clicked twice
        cancel()
        self.launcher = launcher
        self.state = state
        always = false
        step = .looking
        run { await self.look() }
        // Most of the time the app is there before anybody needs to be told to wait.
        Task {
            try? await Task.sleep(for: .seconds(0.7))
            if self.launcher == launcher, step == .looking || step == .opening { showCard() }
        }
    }

    func tryAgain() {
        step = .looking
        run { await self.look() }
    }

    func choose(_ phone: Device) {
        guard let state, let launcher else { return }
        if always { state.mac.dock.bind(launcher, to: phone) }
        run { await self.go(phone) }
    }

    func cancel() {
        task?.cancel()
        finish()
    }

    /// For the pictures in the tests.
    func showForPictures(_ launcher: PhoneLauncher, _ step: Step) { (self.launcher, self.step) = (launcher, step) }

    private func run(_ work: @escaping @MainActor () async -> Void) {
        task?.cancel()
        task = Task { await work() }
    }

    private func finish() {
        (step, launcher, task) = (nil, nil, nil)
        if let closing { NotificationCenter.default.removeObserver(closing) }
        closing = nil
        card?.close()
        card = nil
    }

    private func ask(_ step: Step) {
        self.step = step
        showCard()
    }

    private func look() async {
        guard let state, let launcher else { return }
        guard let adb = state.adb else {
            finish()
            return state.show(.toolsMissing)
        }
        await state.adbStart?.value // the click may have started Phone Mirror
        if Task.isCancelled { return }
        let start = Date(), profiles = PhoneProfiles(defaults: state.defaults)
        func isRight(_ phone: Device) -> Bool { launcher.phone.isEmpty || phone.model.map(profiles.id) == launcher.phone }
        var hasReconnected = false
        repeat {
            state.devices = await adb.devices()
            if Task.isCancelled { return }
            // It is open already: that window.
            if let window = state.phoneWindows.first(where: { window in
                window.app?.package == launcher.app.package && (state.devices.first { $0.serial == window.serial }.map(isRight) ?? true)
            }) {
                finish()
                return state.bringToFront(window)
            }
            let ready = state.readyPhones, right = await adb.differentPhones(ready.filter(isRight))
            if Task.isCancelled { return }
            if right.count == 1 { return await go(right[0]) }
            if right.count > 1 { return ask(.which(right, isOther: false)) }
            if !hasReconnected { // a phone that was used over Wi-Fi before
                hasReconnected = true
                for address in state.reconnectAddresses() {
                    _ = await adb.connect(ip: address, port: state.wirelessPort)
                    if Task.isCancelled { return }
                }
                continue
            }
            if !ready.isEmpty, Date().timeIntervalSince(start) >= offersOthersAfter {
                return ask(.which(await adb.differentPhones(ready), isOther: true))
            }
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
        } while Date().timeIntervalSince(start) < patience
        ask(state.devices.contains { $0.state == "unauthorized" }
            ? .problem(title: "Your phone is waiting for permission.", text: "Unlock it and tap “Allow”, then try again.")
            : .problem(title: "Your phone isn’t connected.", text: "Plug in the cable, or switch on Wi-Fi and wireless debugging on the phone. Then try again."))
    }

    private func go(_ phone: Device) async {
        guard let state, let launcher else { return }
        step = .opening
        let end = Date().addingTimeInterval(patience)
        while state.isBusy, Date() < end {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
        }
        guard !state.isBusy else { return ask(.problem(title: "Phone Mirror is busy.", text: "Wait until it has finished, then try again.")) }
        state.busyMessage = "Opening \(launcher.app.name)…"
        let problem = await state.openWindowsNow([.init(app: launcher.app, shape: state.appWindowShape)], on: phone.serial, called: nil)
        guard !Task.isCancelled else { return }
        finish()
        if let problem { state.show(problem) }
    }

    private func showCard() {
        guard showsCard, step != nil, let state else { return }
        if card == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.title = "Opening a phone app"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isMovableByWindowBackground = true
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.level = .floating
            let host = NSHostingController(rootView: AppOpeningView(opening: self).environmentObject(state))
            host.sizingOptions = .preferredContentSize
            panel.contentViewController = host
            panel.center()
            closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.card != nil else { return }
                    self.card = nil
                    self.cancel()
                }
            }
            card = panel
        }
        card?.makeKeyAndOrderFront(nil)
    }
}

extension ADB {
    /// The same phone can be here twice, by cable and by Wi-Fi. That is one phone, and the cable is the better way to
    /// it. Asks (read-only) only when there is more than one.
    func differentPhones(_ phones: [Device]) async -> [Device] {
        guard phones.count > 1 else { return phones }
        var seen = Set<String>(), result: [Device] = []
        for phone in phones.sorted(by: { $0.connection == .usb && $1.connection != .usb }) {
            let answer = await bytes("getprop ro.serialno", serial: phone.serial, limit: 200, timeout: 4) ?? Data()
            let name = String(decoding: answer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if seen.insert(name.isEmpty ? phone.serial : name).inserted { result.append(phone) }
        }
        return result
    }
}

// MARK: - Views

/// "Opening “Chat”…", and the questions that can come up.
struct AppOpeningView: View {
    @ObservedObject var opening: AppOpening

    var body: some View {
        VStack(spacing: 12) {
            if let launcher = opening.launcher {
                AppTile(app: launcher.app, size: 52).padding(.top, 4)
                switch opening.step {
                case .looking?, .opening?, nil:
                    Text("Opening “\(launcher.app.name)”…").font(.headline).multilineTextAlignment(.center)
                    ProgressView().controlSize(.small)
                    cancel
                case .which(let phones, let isOther)?:
                    words(isOther ? "“\(launcher.app.name)” belongs to another phone." : "Which phone?",
                          isOther ? "That one isn’t connected. Open the app here instead?" : "More than one is connected. “\(launcher.app.name)” opens on the one you choose.")
                    VStack(spacing: 7) {
                        ForEach(phones, id: \.serial) { phone in
                            Button { opening.choose(phone) } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: phone.connection == .usb ? "cable.connector" : "wifi").accessibilityHidden(true)
                                    Text((phone.model ?? "Phone").replacingOccurrences(of: "_", with: " ")).lineLimit(1).truncationMode(.middle)
                                    // Two of the same model differ only in how they are connected.
                                    Text(phone.connection == .usb ? "USB" : Validation.privateHostPort(phone.serial)?.ip ?? "Wi-Fi")
                                        .foregroundStyle(.secondary).fixedSize()
                                }.frame(maxWidth: .infinity)
                            }.controlSize(.large)
                        }
                    }
                    if isOther || Set(phones.map(\.model)).count > 1 {
                        Toggle("Always use this phone for it", isOn: $opening.always).toggleStyle(.checkbox).font(.callout)
                    }
                    cancel
                case .problem(let title, let text)?:
                    words(title, text)
                    HStack {
                        cancel
                        Button("Try Again", action: opening.tryAgain).keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 22).frame(width: 320).mirrorBackground()
    }

    private var cancel: some View { Button("Cancel", action: opening.cancel).keyboardShortcut(.cancelAction) }

    private func words(_ title: String, _ text: String) -> some View {
        VStack(spacing: 5) {
            Text(title).font(.headline)
            Text(text).font(.callout).foregroundStyle(.secondary)
        }.multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }
}

/// The window "Phone Apps on This Mac".
struct DockAppsView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject var apps: DockApps
    final class Choice: ObservableObject {
        @Published var isAdding = false
        @Published var removing: PhoneLauncher?
    }
    @StateObject private var choice = Choice()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if apps.launchers.isEmpty, apps.adding == nil { empty } else {
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(apps.launchers.sorted { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }) { launcher in
                            row(launcher)
                        }
                        if let name = apps.adding {
                            HStack(spacing: 12) {
                                ProgressView().controlSize(.small).frame(width: 36, height: 36)
                                Text("Adding “\(name)”…").foregroundStyle(.secondary)
                                Spacer()
                            }.padding(.vertical, 6)
                        }
                    }.padding(.horizontal, 12).padding(.vertical, 4)
                }.mirrorGroup()
            }
            HStack {
                Button("Add an App…") { choice.isAdding = true }
                    .disabled(apps.adding != nil || state.currentPhone == nil)
                    .help(state.currentPhone == nil ? "Connect your phone first" : "Add one of your phone’s apps to this Mac")
                    .popover(isPresented: $choice.isAdding, arrowEdge: .bottom) {
                        AppChooser(title: "Add to this Mac") { app in
                            choice.isAdding = false
                            apps.add(app, state)
                        }.environmentObject(state)
                    }
                Spacer()
                if !apps.places.isEmpty {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(apps.places.values.prefix(20))) }
                }
            }
        }
        .padding(20).frame(minWidth: 380, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity, alignment: .top).mirrorBackground()
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in apps.findPlaces() }
        .alert("Remove “\(choice.removing?.app.name ?? "")” from this Mac?",
               isPresented: Binding(get: { choice.removing != nil }, set: { if !$0 { choice.removing = nil } }), presenting: choice.removing) { launcher in
            Button("Remove") { apps.remove(launcher, state) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It goes to the Trash. If it is in your Dock, drag it out of there. The app on your phone stays.")
        }
    }

    private var message: String {
        guard let added = apps.launchers.first(where: { $0.id == apps.justAdded }) else {
            return "Drag an icon to the Dock, or find the app with Spotlight."
        }
        return "“\(added.app.name)” is on this Mac now. Drag its icon to the Dock, or find it with Spotlight."
    }

    private func row(_ launcher: PhoneLauncher) -> some View {
        let place = apps.places[launcher.id], isNew = launcher.id == apps.justAdded
        return HStack(spacing: 12) {
            AppTile(app: launcher.app, size: 36)
                .opacity(place == nil ? 0.45 : 1)
                .onDrag { place.map { NSItemProvider(object: $0 as NSURL) } ?? NSItemProvider() }
                .help(place == nil ? "" : "Drag it to the Dock")
            VStack(alignment: .leading, spacing: 2) {
                Text(launcher.app.name).font(.system(size: 13, weight: .medium)).lineLimit(1).help(launcher.app.name)
                if place == nil {
                    Text("Not on this Mac any more").font(.system(size: 11)).foregroundStyle(.secondary)
                } else if isNew {
                    Text("Just added").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if let place {
                Button("Open") { apps.opening.open(launcher, state) }.accessibilityLabel("Open \(launcher.app.name)")
                Menu {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([place]) }
                    Divider()
                    Button("Remove from This Mac…") { choice.removing = launcher }
                } label: { Image(systemName: "ellipsis").frame(width: 22, height: 22).contentShape(Rectangle()) }
                    .menuStyle(.button).buttonStyle(PanelPress(radius: 6)).menuIndicator(.hidden).fixedSize()
                    .help("More for \(launcher.app.name)").accessibilityLabel("More for \(launcher.app.name)")
            } else {
                Button("Forget") { apps.remove(launcher, state) }.accessibilityLabel("Forget \(launcher.app.name)")
            }
        }.padding(.vertical, 6)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "dock.arrow.down.rectangle").font(.system(size: 34)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text("Put phone apps in your Dock").font(.title3.weight(.semibold))
            Text("Add a phone app to this Mac and it gets its own icon. A click on it opens the app in a window, even when Phone Mirror isn’t running yet.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 320)
            Spacer()
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The phone's apps with a search field, to choose one or more from.
struct AppChooser: View {
    @EnvironmentObject private var state: AppState
    @StateObject private var search = AppsPage.Search()
    let title: String
    /// Apps that are chosen already.
    var chosen: Set<String> = []
    let choose: (PhoneApp) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            if let all = state.appsForCurrentPhone {
                let apps = AppsPage.matching(search.text, in: all)
                TextField("Search apps", text: $search.text).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(apps) { app in
                            Button { choose(app) } label: {
                                HStack(spacing: 10) {
                                    AppTile(app: app)
                                    Text(app.name).lineLimit(1)
                                    Spacer(minLength: 0)
                                    if chosen.contains(app.package) { Image(systemName: "checkmark").foregroundStyle(.secondary).accessibilityLabel("Added") }
                                }.frame(height: 35).contentShape(Rectangle())
                            }.buttonStyle(PanelPress(radius: 8, spread: 5)).disabled(chosen.contains(app.package)).help(app.name)
                        }
                        if apps.isEmpty { Text("No app with that name.").foregroundStyle(.secondary).padding(.vertical, 20) }
                    }.padding(.horizontal, 5)
                }
            } else {
                VStack(spacing: 12) {
                    Text(state.isLoadingApps ? "Reading your phone’s apps…" : "Unlock your phone, then load its apps. This takes a few seconds.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    if state.isLoadingApps { ProgressView().controlSize(.small) }
                    else { Button("Load Phone Apps") { state.loadApps() }.buttonStyle(.borderedProminent) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.padding(14).frame(width: 280, height: 340)
    }
}
