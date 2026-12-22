import AppKit
import Testing
@testable import PhoneMirror

@MainActor
@Test func theToolbarSitsBesideTheMirrorAndStaysOnTheScreen() {
    let screen = NSRect(x: 0, y: 0, width: 1440, height: 870), size = NSSize(width: 44, height: 320)
    let middle = NSRect(x: 500, y: 100, width: 380, height: 700)
    #expect(MirrorToolbar.origin(for: size, beside: middle, on: screen) == NSPoint(x: 890, y: 290))
    let right = NSRect(x: 1055, y: 100, width: 380, height: 700)   // no room on the right: left side
    #expect(MirrorToolbar.origin(for: size, beside: right, on: screen).x == CGFloat(1001))
    let full = MirrorToolbar.origin(for: size, beside: screen, on: screen) // fills the screen: inside
    #expect(full.x == CGFloat(1386))
    let low = NSRect(x: 500, y: -650, width: 380, height: 700)     // dragged mostly off the bottom
    #expect(MirrorToolbar.origin(for: size, beside: low, on: screen).y == 10)
}

@MainActor
@Test func onlyTheMirrorsOwnWindowIsFollowed() {
    func window(_ pid: Int, _ number: Int, _ width: Double) -> [String: Any] {
        [kCGWindowOwnerPID as String: pid, kCGWindowNumber as String: number, kCGWindowLayer as String: 3,
         kCGWindowBounds as String: ["X": 10.0, "Y": 20.0, "Width": width, "Height": 700.0] as NSDictionary]
    }
    let found = MirrorToolbar.window(of: 7, in: [window(9, 1, 900), window(7, 2, 40), window(7, 3, 380)])
    #expect(found?.number == 3 && found?.layer == 3 && found?.frame.minY == 20)
    #expect(MirrorToolbar.window(of: 8, in: [window(9, 1, 900)]) == nil)
}

@Test func toolbarButtonsPressThePhonesOwnButtons() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    for key in PhoneKey.allCases { #expect(await phone.adb.press(key, serial: phone.serial)) }
    #expect(phone.shellLog.split(separator: "\n").map(String.init) ==
            ["input keyevent 3", "input keyevent 4", "input keyevent 24", "input keyevent 25", "input keyevent 187"])
    #expect(await !phone.adb.press(.home, serial: "bad;serial"))
}
