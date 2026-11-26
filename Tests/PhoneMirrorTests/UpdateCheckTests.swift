import Foundation
import Testing
@testable import PhoneMirror

// "Tell me about new versions": what version.json may contain, how often it is read, and when the
// window may open by itself. A pretend website answers; nothing goes online.

private func file(version: String = "1.6", build: Int = 12, important: Bool = false,
                  headline: String = "Faster and safer.", news: [String] = ["One", "Two"]) -> Data {
    try! JSONSerialization.data(withJSONObject: ["version": version, "build": build, "important": important,
                                                 "headline": headline, "news": news])
}

/// A pretend phonemirror.in that counts how often it is asked.
private final class PretendSite: @unchecked Sendable {
    var answer: Data?
    private(set) var requests: [URLRequest] = []
    private let lock = NSLock()
    init(_ answer: Data?) { self.answer = answer }
    var fetch: UpdateCheck.Fetcher {
        { request in
            self.lock.lock(); defer { self.lock.unlock() }
            self.requests.append(request)
            return self.answer
        }
    }
    var count: Int { lock.lock(); defer { lock.unlock() }; return requests.count }
}

@MainActor
private func makeCheck(_ site: PretendSite, build: Int = 11, at clock: @escaping () -> Date) throws
    -> (UpdateCheck, UserDefaults) {
    let suite = "phonemirror-update-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    return (UpdateCheck(defaults: defaults, installedBuild: build, installedVersion: "1.5", fetch: site.fetch, now: clock),
            defaults)
}

@Test func theFileIsReadStrictly() {
    let good = NewVersion.parse(file())
    #expect(good == NewVersion(version: "1.6", build: 12, important: false, headline: "Faster and safer.", news: ["One", "Two"]))

    // Anything odd: nothing to report.
    #expect(NewVersion.parse(file(version: "1.6; rm")) == nil)
    #expect(NewVersion.parse(file(version: "")) == nil)
    #expect(NewVersion.parse(file(version: "1.2.3.4.5")) == nil)
    #expect(NewVersion.parse(file(build: 0)) == nil)
    #expect(NewVersion.parse(file(headline: String(repeating: "x", count: 101))) == nil)
    #expect(NewVersion.parse(file(news: [])) == nil)
    #expect(NewVersion.parse(file(news: Array(repeating: "x", count: 9))) == nil)
    #expect(NewVersion.parse(file(news: [String(repeating: "x", count: 141)])) == nil)
    #expect(NewVersion.parse(Data("not json".utf8)) == nil)
    #expect(NewVersion.parse(Data(repeating: 0x20, count: UpdateCheck.maxBytes + 1)) == nil)

    // Text is shown as plain text: line breaks and direction-flipping characters are taken out.
    let tricky = NewVersion.parse(file(headline: "Update\nnow \u{202E}gpj.exe", news: ["\u{0}Clean\u{2066}"]))
    #expect(tricky?.headline == "Updatenow gpj.exe")
    #expect(tricky?.news == ["Clean"])
    // Extra fields (like a download address) are ignored: the app never takes an address from the file.
    var extra = try! JSONSerialization.jsonObject(with: file()) as! [String: Any]
    extra["url"] = "https://evil.example/Phone-Mirror.dmg"
    #expect(NewVersion.parse(try! JSONSerialization.data(withJSONObject: extra)) == good)
}

@MainActor
@Test func theWebsiteIsAskedAtMostOnceADayAndOnlyForTheFile() async throws {
    let site = PretendSite(file())
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    let (check, _) = try makeCheck(site, at: { now })

    #expect(await check.check() == .newer(NewVersion.parse(file())!))
    #expect(site.count == 1)
    now += 3600
    #expect(await check.check() == .notDue)          // an hour later: not again
    #expect(await check.check(force: true) != .notDue) // "Check for Updates…" asks right away
    #expect(site.count == 2)
    now += 25 * 3600
    _ = await check.check()
    #expect(site.count == 3)                         // a day later: once more

    // What is sent: a plain GET for that one file, with nothing about this Mac in it.
    let request = try #require(site.requests.first)
    #expect(request.url == URL(string: "https://www.phonemirror.in/version.json"))
    #expect(request.httpMethod == "GET")
    #expect(request.httpBody == nil)
    #expect(request.value(forHTTPHeaderField: "User-Agent") == "PhoneMirror")
    #expect(!request.httpShouldHandleCookies)
}

@MainActor
@Test func sameOrOlderIsNotAnUpdateAndSwitchedOffAsksNothing() async throws {
    let site = PretendSite(file(build: 11))
    let (check, _) = try makeCheck(site, build: 11, at: Date.init)
    #expect(await check.check() == .upToDate)

    let site2 = PretendSite(file())
    let (check2, _) = try makeCheck(site2, at: Date.init)
    check2.isOn = false
    #expect(await check2.check() == .notDue)
    #expect(site2.count == 0)

    let offline = PretendSite(nil)
    let (check3, _) = try makeCheck(offline, at: Date.init)
    #expect(await check3.check() == .couldNotCheck)
}

@MainActor
@Test func laterMeansQuietForAFewDaysButNotForTheNextVersion() async throws {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    let (check, _) = try makeCheck(PretendSite(file()), at: { now })
    let v16 = try #require(NewVersion.parse(file()))

    #expect(check.mayPresent(v16, busy: false))
    #expect(!check.mayPresent(v16, busy: true))     // never in the middle of mirroring
    check.snooze(v16)
    #expect(!check.mayPresent(v16, busy: false))
    now += 2 * 24 * 3600
    #expect(!check.mayPresent(v16, busy: false))
    now += 1.5 * 24 * 3600
    #expect(check.mayPresent(v16, busy: false))     // three days later it may come back

    // "Later" was for 1.6: a 1.7 is news again at once.
    check.snooze(v16)
    let v17 = try #require(NewVersion.parse(file(version: "1.7", build: 13)))
    #expect(check.mayPresent(v17, busy: false))

    // A security fix: "Remind Me Tomorrow" really means tomorrow.
    let fix = try #require(NewVersion.parse(file(version: "1.7.1", build: 14, important: true)))
    check.snooze(fix)
    now += 25 * 3600
    #expect(check.mayPresent(fix, busy: false))
}
