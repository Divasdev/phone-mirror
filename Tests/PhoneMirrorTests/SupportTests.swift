import AppKit
import SwiftUI
import Testing

@testable @preconcurrency import PhoneMirror

/// Settings of their own for one test, and a clock that can be moved to another day.
@MainActor
private final class Setting {
    let suite = "phonemirror-tests-\(UUID().uuidString)"
    let defaults: UserDefaults
    var today = Date(timeIntervalSince1970: 1_798_000_000)
    var opened: [String] = []

    init() throws { defaults = try #require(UserDefaults(suiteName: suite)) }

    func ask() -> SupportAsk {
        SupportAsk(defaults: defaults, now: { self.today }, open: { self.opened.append($0.absoluteString) })
    }
    func nextDay() { today.addTimeInterval(24 * 3600) }
    func nextWeek() { today.addTimeInterval(7 * 24 * 3600) }
    func remove() { defaults.removePersistentDomain(forName: suite) }
}

@MainActor
@Test func supportIsAskedForOnceAWeekAtMostAndNotRightAfterTheThankYou() throws {
    let setting = try Setting()
    defer { setting.remove() }
    let support = setting.ask()

    // Somebody new: no button and no card before the app has worked for them.
    #expect(!support.isOffered && !support.isDue)
    ThankYouNote.markShown(defaults: setting.defaults, now: setting.today)
    #expect(support.isOffered)
    for _ in 0..<7 { // thanked today, so not asked for a week
        #expect(!support.isDue)
        setting.nextDay()
    }
    #expect(support.isDue)
    support.begin()
    #expect(support.step == .ask)
    for _ in 0..<7 { // that was this week's
        #expect(!support.isDue)
        #expect(!setting.ask().isDue) // also after the app was started again
        setting.nextDay()
    }
    #expect(support.isDue)

    // Version 1.7 as it was tried on 23 December saved the same kind of day: it simply counts from there.
    setting.defaults.set(UsageCount.day(setting.today), forKey: SupportAsk.askedKey)
    #expect(!support.isDue)
}

@MainActor
@Test func dontShowAgainIsForGoodButTheButtonStays() throws {
    let setting = try Setting()
    defer { setting.remove() }
    let support = setting.ask()
    ThankYouNote.markShown(defaults: setting.defaults, now: setting.today)
    setting.nextWeek()
    #expect(support.isDue)
    support.neverAgain()
    setting.today.addTimeInterval(400 * 24 * 3600)
    #expect(!support.isDue && !setting.ask().isDue)
    #expect(support.isOffered && !support.isSupporter)
}

@MainActor
@Test func afterThePageWasOpenedTheCardAsksHowItWentAndThenStops() throws {
    let setting = try Setting()
    defer { setting.remove() }
    let support = setting.ask()
    ThankYouNote.markShown(defaults: setting.defaults, now: setting.today)

    setting.nextWeek()
    support.begin()
    support.openPage(amount: 199)
    #expect(setting.opened == ["https://pages.razorpay.com/phonemirror?amount=199"])
    #expect(!support.isSupporter) // opening the page isn't paying

    // It didn't work out: back to the amounts, and an ordinary card a week later.
    setting.nextWeek()
    support.begin()
    #expect(support.step == .check)
    support.notYet()
    #expect(support.step == .ask)
    setting.nextWeek()
    support.begin()
    #expect(support.step == .ask)

    // The button in the panel counts as opening the page, too. This time it worked.
    support.openPage()
    #expect(setting.opened.last == "https://pages.razorpay.com/phonemirror?amount=99")
    setting.nextWeek()
    support.begin()
    #expect(support.step == .check)
    support.hasSupported()
    #expect(support.step == .thanks && support.isSupporter)

    // Never asked again, not next year and not after a restart. The button stays, and says thank you.
    setting.today.addTimeInterval(400 * 24 * 3600)
    #expect(!support.isDue && support.isOffered)
    let restarted = setting.ask()
    #expect(restarted.isSupporter && !restarted.isDue)
    // Supporting once more doesn't start the question again.
    restarted.openPage()
    #expect(!setting.defaults.bool(forKey: SupportAsk.openedKey))
}

@Test func onlyTheOnePaymentPageIsEverOpened() throws {
    for amount in SupportAsk.amounts + [0, -1, 5, 100, 1_000_000, .max, .min] {
        let parts = try #require(URLComponents(url: SupportAsk.address(for: amount), resolvingAgainstBaseURL: false))
        #expect(parts.scheme == "https" && parts.host == "pages.razorpay.com" && parts.path == "/phonemirror")
        #expect(parts.queryItems?.count == 1 && parts.queryItems?.first?.name == "amount")
        let value = try #require(parts.queryItems?.first?.value.flatMap(Int.init))
        #expect(SupportAsk.amounts.contains(value))
        #expect((29...5000).contains(value)) // what the page accepts
    }
}

@Test func theCardIsPlacedInsideEveryScreen() {
    let card = NSSize(width: 340, height: 420)
    for screen in [NSRect(x: 0, y: 0, width: 1440, height: 875), NSRect(x: -1920, y: 200, width: 1920, height: 1055),
                   NSRect(x: 1440, y: -300, width: 1024, height: 640)] {
        let frame = NSRect(origin: SupportCard.origin(for: card, in: screen), size: card)
        #expect(screen.contains(frame))
        #expect(abs(frame.midX - screen.midX) <= 1)
    }
}

/// The card has to be in front of everything without taking the keyboard, and its buttons have to
/// work with the first click although another app is the active one.
@MainActor
@Test(.timeLimit(.minutes(1))) func theCardStaysInFrontAndTakesClicksWithoutTheKeyboard() async throws {
    _ = NSApplication.shared
    let setting = try Setting()
    defer { setting.remove() }
    let support = setting.ask()
    var closed = 0
    let panel = SupportCard.makePanel(support) { closed += 1 }
    defer { panel.close() }
    #expect(panel.level == .floating)
    #expect(panel.styleMask.contains(.nonactivatingPanel) && panel.becomesKeyOnlyIfNeeded && !panel.hidesOnDeactivate)
    #expect(panel.collectionBehavior.contains(.canJoinAllSpaces) && panel.collectionBehavior.contains(.fullScreenAuxiliary))
    panel.orderBack(nil)
    try await Task.sleep(for: .milliseconds(200))
    #expect(!panel.isKeyWindow)

    func click(_ x: CGFloat, _ yFromBottom: CGFloat) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: yFromBottom), modifierFlags: [],
                                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
            try await Task.sleep(for: .milliseconds(40))
        }
    }
    try await Pointer.take() // no other test clicks meanwhile
    defer { Pointer.giveBack() }
    let middle = panel.frame.width / 2
    try await click(middle, 70) // Remind Me Later
    #expect(closed == 1 && setting.opened.isEmpty)
    try await click(panel.frame.width - 60, 167) // the right amount, 199
    #expect(support.amount == 199)
    try await click(middle, 115) // Support Now
    #expect(closed == 2)
    #expect(setting.opened == ["https://pages.razorpay.com/phonemirror?amount=199"])
    try await click(middle + 65, 31) // Don't Show Again
    #expect(closed == 3 && setting.defaults.bool(forKey: SupportAsk.neverKey))
    #expect(!panel.isKeyWindow)
}

/// When it comes up by itself: after something worked, and only while nothing else is going on.
@MainActor
@Test(.timeLimit(.minutes(1))) func theCardWaitsForACalmMoment() async throws {
    let suite = "phonemirror-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(defaults: defaults, shareOptions: { nil })
    var shown = 0
    state.showSupportCard = { support in
        support.begin()
        shown += 1
    }
    func somethingWorks() async throws {
        state.somethingWorked()
        try await Task.sleep(for: .milliseconds(1300))
    }

    try await somethingWorks()
    #expect(shown == 0) // somebody new, who hasn't been thanked yet
    defaults.set(true, forKey: ThankYouNote.shownKey)

    state.isMirroring = true // the next mirror has started already
    try await somethingWorks()
    state.isMirroring = false
    state.busyMessage = "Connecting…"
    try await somethingWorks()
    state.busyMessage = nil
    state.lastError = FriendlyError(title: "Something", advice: "went wrong.")
    try await somethingWorks()
    #expect(shown == 0)

    state.lastError = nil
    try await somethingWorks()
    #expect(shown == 1)
    try await somethingWorks()
    #expect(shown == 1) // not twice in a week
}
