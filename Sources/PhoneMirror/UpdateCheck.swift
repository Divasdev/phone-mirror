import SwiftUI

/// "Tell me about new versions". The owner's decision of 2026-11-26, a third exception to the rule
/// "no update checks": at most once a day the app reads https://www.phonemirror.in/version.json, a
/// small public file that says which version is the newest and what is new in it.
///  - Nothing about the person or the Mac is sent: a plain GET with a fixed User-Agent, no cookies,
///    no cache, no redirects followed.
///  - It never downloads or installs anything. The window's button opens the download page in the
///    browser; the person replaces the app themselves, as before.
///  - The file is read strictly, its text is shown as plain text, and no address is ever taken from
///    it: the download page is fixed in the app.
///  - "Tell me about new versions" in the menu switches it off.

/// What version.json says about the newest version.
struct NewVersion: Equatable {
    let version: String     // "1.6"
    let build: Int          // 12: what is compared (it goes up with every release)
    let important: Bool     // a security fix: firmer words, a shorter "Later"
    let headline: String
    let news: [String]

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
                          headline: headline, news: news)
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

    func show(_ version: NewVersion, installed: String) {
        model.version = version
        model.installed = installed
        model.downloaded = false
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
}

/// What the window shows. `downloaded` switches it to the second step (quit and replace).
@MainActor
final class UpdateWindowModel: ObservableObject {
    @Published var version: NewVersion?
    @Published var installed = ""
    @Published var downloaded = false

    init(version: NewVersion? = nil, installed: String = "", downloaded: Bool = false) {
        self.version = version
        self.installed = installed
        self.downloaded = downloaded
    }
}

struct UpdateView: View {
    @EnvironmentObject private var model: UpdateWindowModel

    var body: some View {
        if let version = model.version {
            content(version)
                .padding(26)
                .frame(width: 520)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func content(_ version: NewVersion) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 72, height: 72)
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(.white, .green)
                        .offset(x: 4, y: 4)
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "Phone Mirror \(version.version) is here").font(.title.bold())
                    Text(verbatim: version.headline).font(.title3).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if version.important {
                Label {
                    Text("This update fixes a security problem. Please install it soon.")
                        .fontWeight(.semibold)
                } icon: {
                    Image(systemName: "exclamationmark.shield.fill").foregroundStyle(.orange)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            }

            if model.downloaded {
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
                Text(verbatim: "You have \(model.installed). New in \(version.version):").font(.headline)
                ForEach(Array(version.news.enumerated()), id: \.offset) { _, line in
                    Label {
                        Text(verbatim: line).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
            }
            Text("It takes about a minute, and your settings stay as they are.")
                .foregroundStyle(.secondary)
            HStack {
                Button(version.important ? "Remind Me Tomorrow" : "Later") {
                    AppState.shared.updateLater(version)
                    UpdateWindowController.shared.close()
                }
                .controlSize(.large)
                Spacer()
                Button {
                    NSWorkspace.shared.open(AppState.downloadPage)
                    model.downloaded = true
                } label: {
                    Label("Download \(version.version)", systemImage: "arrow.down.circle")
                        .padding(.horizontal, 8)
                }
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// The second step, after "Download": how to put the new copy in place.
    private func steps(_ version: NewVersion) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The download page is open in your browser. Then:").font(.headline)
            Text("1. Click “Download for Mac” and open the file once it has arrived.")
            Text("2. Quit Phone Mirror with the button below.")
            Text("3. Drag the new Phone Mirror into Applications and click Replace.")
            Text("4. Open it. macOS asks for “Open Anyway” once more, like the first time.")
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
