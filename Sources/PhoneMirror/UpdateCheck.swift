import SwiftUI

/// "Tell me about new versions". The owner's decision of 2026-11-26, a third exception to the rule
/// "no update checks": at most once a day the app reads https://www.phonemirror.in/version.json, a
/// small public file that says which version is the newest and what is new in it.
///  - Nothing about the person or the Mac is sent: a plain GET with a fixed User-Agent, no cookies,
///    no cache, no redirects followed.
///  - It never downloads or installs anything by itself. The window offers "Update Now" (Updater.swift:
///    after a click, and only a download signed by the maker) or the download page in the browser.
///  - The file is read strictly, its text is shown as plain text, and no address is ever taken from
///    it: the download's address and its page are fixed in the app.
///  - "Tell me about new versions" in the menu switches it off.

/// What version.json says about the newest version.
struct NewVersion: Equatable {
    let version: String     // "1.6"
    let build: Int          // 12: what is compared (it goes up with every release)
    let important: Bool     // a security fix: firmer words, a shorter "Later"
    let headline: String
    let news: [String]
    /// The size, fingerprint and signature of the download, for "Update Now".
    var package: UpdatePackage?

    /// Reads version.json. Anything unexpected (a missing field, odd text, too much of it) gives nil,
    /// which the app treats as "nothing to report".
    static func parse(_ data: Data) -> NewVersion? {
        guard data.count <= UpdateCheck.maxBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["version"] as? String, isVersionNumber(version),
              let build = object["build"] as? Int, (1...1_000_000).contains(build),
              let headline = (object["headline"] as? String).flatMap({ plain($0, limit: 100) }),
              let rawNews = object["news"] as? [String], (1...8).contains(rawNews.count) else { return nil }
        let news = rawNews.compactMap { plain($0, limit: 140) }
        guard news.count == rawNews.count else { return nil }
        return NewVersion(version: version, build: build, important: object["important"] as? Bool ?? false,
                          headline: headline, news: news, package: UpdatePackage(object))
    }

    /// "1.6", "1.10.2": up to four numbers of up to three digits.
    static func isVersionNumber(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return (1...4).contains(parts.count)
            && parts.allSatisfy { (1...3).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    /// Plain, single-line text: no control characters, no characters that flip the reading direction
    /// (they can make text look like something else), not empty, not too long.
    static func plain(_ text: String, limit: Int) -> String? {
        let cleaned = text.unicodeScalars.filter { scalar in
            !(scalar.value < 0x20 || scalar.value == 0x7F || (0x80...0x9F).contains(scalar.value)
              || (0x200E...0x200F).contains(scalar.value) || (0x202A...0x202E).contains(scalar.value)
              || (0x2066...0x2069).contains(scalar.value))
        }
        let result = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespaces)
        return result.isEmpty || result.count > limit ? nil : result
    }
}

@MainActor
final class UpdateCheck {
    enum Outcome: Equatable {
        case newer(NewVersion)
        case upToDate
        case couldNotCheck
        case notDue        // checked less than a day ago, or switched off
    }

    /// Reads one URL; nil on any problem.
    typealias Fetcher = @Sendable (URLRequest) async -> Data?

    nonisolated static let endpoint = URL(string: "https://www.phonemirror.in/version.json")!
    nonisolated static let maxBytes = 16 * 1024

    // UserDefaults keys
    static let onKey = "updateCheckOn"              // the menu switch (missing = on)
    static let checkedKey = "updateCheckedAt"       // when the file was last read
    static let snoozeKey = "updateSnoozedUntil"     // "Later" was clicked: quiet until then…
    static let snoozedBuildKey = "updateSnoozedBuild" // …for this version only

    let installedBuild: Int
    let installedVersion: String
    private let defaults: UserDefaults
    private let fetch: Fetcher
    private let now: () -> Date

    init(defaults: UserDefaults = .standard,
         installedBuild: Int = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0,
         installedVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?",
         fetch: @escaping Fetcher = UpdateCheck.fetchOverHTTPS, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.installedBuild = installedBuild
        self.installedVersion = installedVersion
        self.fetch = fetch
        self.now = now
    }

    var isOn: Bool {
        get { defaults.object(forKey: Self.onKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.onKey) }
    }

    /// Reads version.json if the last look was a day ago or more (or right away, for the menu's
    /// "Check for Updates…").
    func check(force: Bool = false) async -> Outcome {
        guard force || isOn else { return .notDue }
        if !force, let last = defaults.object(forKey: Self.checkedKey) as? Date,
           now().timeIntervalSince(last) < 24 * 3600, now() >= last {
            return .notDue
        }
        var request = URLRequest(url: Self.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("PhoneMirror", forHTTPHeaderField: "User-Agent") // not even the version goes out
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        guard let data = await fetch(request), let newest = NewVersion.parse(data) else { return .couldNotCheck }
        defaults.set(now(), forKey: Self.checkedKey)
        return newest.build > installedBuild ? .newer(newest) : .upToDate
    }

    /// "Later": quiet for three days (one, for a security fix), for this version only.
    func snooze(_ version: NewVersion) {
        defaults.set(now().addingTimeInterval((version.important ? 1 : 3) * 24 * 3600), forKey: Self.snoozeKey)
        defaults.set(version.build, forKey: Self.snoozedBuildKey)
    }

    /// May the big window open by itself now? Never in the middle of something (mirroring, a
    /// connection being made), and not while "Later" is running for this version.
    func mayPresent(_ version: NewVersion, busy: Bool) -> Bool {
        guard !busy else { return false }
        if defaults.integer(forKey: Self.snoozedBuildKey) == version.build,
           let until = defaults.object(forKey: Self.snoozeKey) as? Date, now() < until {
            return false
        }
        return true
    }

    // MARK: Reading the file

    /// No cookies, no cache, nothing kept between requests, and redirects are not followed (the file
    /// must come straight from www.phonemirror.in).
    nonisolated private static let session = URLSession(configuration: .ephemeral)

    nonisolated static let fetchOverHTTPS: Fetcher = { request in
        guard let (bytes, response) = try? await session.bytes(for: request, delegate: NoRedirects()),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.host == UpdateCheck.endpoint.host else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { return nil }
            }
        } catch {
            return nil
        }
        return data
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            nil
        }
    }
}

// MARK: - The window

@MainActor
final class UpdateWindowController: NSObject, NSWindowDelegate {
    static let shared = UpdateWindowController()
    private var window: NSWindow?
    private let model = UpdateWindowModel()

    var isVisible: Bool { window?.isVisible ?? false }

    /// - byItself: nobody clicked for it, so somebody may be typing in another app: Return does nothing then.
    func show(_ version: NewVersion, installed: String, byItself: Bool = false) {
        guard !model.isUpdating else { return }
        model.cameByItself = byItself
        model.version = version
        model.installed = installed
        model.downloaded = false
        model.problem = nil
        if window == nil {
            let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 520),
                                     styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Update Phone Mirror"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: UpdateView().environmentObject(model))
            window.delegate = self
            self.window = window
        }
        window?.center()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    /// Closing the window calls the download off (it isn't possible any more once files are being swapped).
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if model.step == .installing { return false }
        model.cancel()
        return true
    }
}

/// What the window shows. `downloaded` switches it to the second step (quit and replace).
@MainActor
final class UpdateWindowModel: ObservableObject {
    @Published var version: NewVersion?
    @Published var installed = ""
    @Published var downloaded = false
    var cameByItself = false
    /// "Update Now" is running, and how far it is.
    @Published private(set) var step: Updater.Step?
    @Published var problem: String?
    private var task: Task<Void, Never>?
    let updater: Updater
    /// Starts the new version and quits this one.
    private let restart: () async -> Bool

    init(version: NewVersion? = nil, installed: String = "", downloaded: Bool = false, step: Updater.Step? = nil,
         updater: Updater = Updater(app: Bundle.main.bundleURL, isFree: { @MainActor in AppState.shared.isFreeToUpdate }),
         restart: @escaping () async -> Bool = { await AppState.shared.restartAfterUpdate() }) {
        self.version = version
        self.installed = installed
        self.downloaded = downloaded
        self.step = step
        self.updater = updater
        self.restart = restart
    }

    var isUpdating: Bool { step != nil }

    /// Is there a signed download, and can this copy of the app be replaced?
    var canUpdateItself: Bool {
        guard let version, let package = version.package else { return false }
        return package.isSigned(version: version.version, build: version.build, by: updater.key) && Updater.canReplace(updater.app)
    }

    func updateNow() {
        guard task == nil, let version else { return }
        problem = nil
        step = .downloading(0)
        // The model lives as long as the window (or the test), so the task may hold on to it.
        task = Task {
            do {
                try await self.updater.install(version) { step in
                    Task { @MainActor in if self.step != nil { self.step = step } }
                }
                self.step = .installing
                if await !self.restart() { self.finish("the new version is in place, but it didn’t start. Quit Phone Mirror and open it again") }
            } catch let problem as Updater.Problem {
                self.finish(problem.reason)
            } catch {
                self.finish(nil) // cancelled
            }
        }
    }

    private func finish(_ problem: String?) {
        task = nil
        step = nil
        self.problem = problem
    }

    func cancel() { if step != .installing { task?.cancel() } }
}

struct UpdateView: View {
    @EnvironmentObject private var model: UpdateWindowModel

    var body: some View {
        if let version = model.version {
            content(version)
                .padding(26)
                .frame(width: 520)
                .mirrorBackground()
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func content(_ version: NewVersion) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                PhonePortrait(height: 58)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "Phone Mirror \(version.version)").font(.title.bold())
                    Text(verbatim: version.headline).font(.title3).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if version.important {
                Label {
                    Text("This update fixes a security problem. Please install it soon.")
                        .fontWeight(.semibold)
                } icon: {
                    Image(systemName: "exclamationmark.shield.fill").foregroundStyle(Color.caution)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            }

            if let step = model.step {
                updating(version, step)
            } else if model.downloaded {
                steps(version)
            } else {
                news(version)
            }
        }
    }

    /// The first step: what's new, and the download.
    private func news(_ version: NewVersion) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 9) {
                Text(verbatim: "What’s new since \(model.installed)").font(.headline)
                ForEach(Array(version.news.enumerated()), id: \.offset) { _, line in
                    Label {
                        Text(verbatim: line).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16).mirrorGroup()
            if let problem = model.problem {
                Label("Phone Mirror couldn’t update itself: \(problem).", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.caution).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(model.canUpdateItself ? "Phone Mirror downloads the update, checks its signature and starts again. Your settings stay."
                                           : "Your settings carry over when you update.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(version.important ? "Remind Me Tomorrow" : "Later") {
                    AppState.shared.updateLater(version)
                    UpdateWindowController.shared.close()
                }
                .controlSize(.large)
                Spacer()
                if model.canUpdateItself {
                    Button("Download by Hand", action: openPage).controlSize(.large)
                    Button { AppState.shared.updateNow(model) } label: {
                        Label("Update Now", systemImage: "arrow.down.circle").padding(.horizontal, 8)
                    }
                    .controlSize(.large).buttonStyle(.borderedProminent).keyboardShortcut(model.cameByItself ? nil : .defaultAction)
                } else {
                    Button(action: openPage) {
                        Label("Download \(version.version)", systemImage: "arrow.down.circle").padding(.horizontal, 8)
                    }
                    .controlSize(.large).buttonStyle(.borderedProminent).keyboardShortcut(model.cameByItself ? nil : .defaultAction)
                }
            }
        }
    }

    private func openPage() {
        NSWorkspace.shared.open(AppState.downloadPage)
        model.downloaded = true
    }

    /// While "Update Now" runs.
    private func updating(_ version: NewVersion, _ step: Updater.Step) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Group {
                switch step {
                case .downloading(let done):
                    Text("Downloading…").font(.headline)
                    ProgressView(value: done)
                case .checking:
                    Text("Checking the signature…").font(.headline)
                    ProgressView().progressViewStyle(.linear)
                case .installing:
                    Text("Starting Phone Mirror \(version.version)…").font(.headline)
                    ProgressView().progressViewStyle(.linear)
                }
            }
            HStack {
                Text("Phone Mirror closes for a moment and opens again by itself.").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { model.cancel() }.controlSize(.large).disabled(step == .installing)
            }
        }.padding(16).mirrorGroup()
    }

    /// The second step, after "Download": how to put the new copy in place.
    private func steps(_ version: NewVersion) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Finish the update").font(.headline)
            VStack(alignment: .leading, spacing: 12) {
                GuideStep(1, "Click Download for Mac in your browser and open the downloaded file.")
                GuideStep(2, "Quit Phone Mirror using the button below.")
                GuideStep(3, "Drag the new app into Applications and click Replace.")
                GuideStep(4, "Open Phone Mirror. macOS may ask you to choose Open Anyway again.")
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16).mirrorGroup()
            HStack {
                Button("Back") { model.downloaded = false }
                    .controlSize(.large)
                Spacer()
                Button("Quit Phone Mirror") { NSApp.terminate(nil) }
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
