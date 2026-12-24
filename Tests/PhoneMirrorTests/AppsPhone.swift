import AppKit
import Testing
@testable import PhoneMirror

/// A pretend phone with apps, and a pretend scrcpy that opens "windows" for them: two small scripts in a temporary
/// folder. For the tests of icons, app windows, workspaces and apps in the Dock. No real phone, adb or window.
///
/// Files next to the scripts say how they behave: "slow" (the phone takes long to answer), "gone" (no phone),
/// "unplugged" (the running windows lose it), "displays.txt" (which app is on which display),
/// "refuses-<package>" (Android won't start it on another display), "more-phones.txt" (more lines for the list of
/// phones), "same-phone.txt" (every phone in the list says this is its serial number).
struct AppsPhone {
    let root: URL
    let serial: String
    var adb: ADB { ADB(executable: root.appendingPathComponent("adb")) }
    var scrcpy: URL { root.appendingPathComponent("scrcpy") }
    var device: Device { Device(serial: serial, state: "device", model: "Apps_Phone", connection: .usb) }

    init(apps: [String], serial: String = "APPS1") throws {
        self.serial = serial
        root = FileManager.default.temporaryDirectory.appendingPathComponent("phonemirror-tests-apps-\(UUID().uuidString)")
        for app in apps { try install(app) }
        try set("version", "1")
        for (name, script) in [("adb", Self.adbScript), ("scrcpy", Self.scrcpyScript)] {
            let file = root.appendingPathComponent(name)
            try script.replacingOccurrences(of: "SERIAL", with: serial).write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
    }

    func install(_ app: String) throws {
        let folder = root.appendingPathComponent("apps/\(app)")
        for (name, data) in ApkMaker.modern {
            let file = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
    }

    func set(_ name: String, _ text: String = "") throws {
        try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    func unset(_ name: String) { try? FileManager.default.removeItem(at: root.appendingPathComponent(name)) }
    private func lines(_ name: String) -> [String] {
        ((try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    /// What the phone was asked.
    var calls: [String] { lines("calls.txt") }
    /// The windows that were opened, with all their options.
    var windows: [String] { lines("windows.txt") }

    func remove() { try? FileManager.default.removeItem(at: root) }

    /// The app with this phone, and what to do at the end. Nothing pops up: messages are kept in `said`.
    @MainActor
    func app(phoneIsKnown: Bool = true) throws -> (AppState, () -> Void) {
        let suite = "apps-tests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let state = AppState(defaults: defaults, shareOptions: { nil }, tools: (adb, scrcpy))
        if phoneIsKnown { state.devices = [device] }
        state.presentError = { _ in }
        return (state, {
            state.closeAllPhoneWindows()
            state.mac.quit(state)
            defaults.removePersistentDomain(forName: suite)
            remove()
        })
    }

    private static let adbScript = #"""
    #!/usr/bin/python3
    import gzip, os, re, sys, time
    here = os.path.dirname(os.path.abspath(__file__))
    def text(name):
        path = os.path.join(here, name)
        return open(path).read() if os.path.exists(path) else ""
    def has(name):
        return os.path.exists(os.path.join(here, name))
    args = sys.argv[1:]
    if args[0] == "devices":
        print("List of devices attached")
        if not has("gone"):
            print("SERIAL device usb:1-1 product:x model:Apps_Phone device:x transport_id:1")
        sys.stdout.write(text("more-phones.txt"))
        sys.exit(0)
    line = " ".join(args[3:]) if args[0] == "-s" else " ".join(args)
    with open(os.path.join(here, "calls.txt"), "a") as log:
        log.write(line + "\n")
    apps = sorted(os.listdir(os.path.join(here, "apps")))
    if line.startswith("pm list packages") and has("work-profile") and " --user 0" not in line:
        # Without a user Android goes through all of them, and adb may not look into a work profile.
        print("Exception occurred while executing 'list': java.lang.SecurityException: Shell does not have permission to access user 10")
        sys.exit(255)
    elif line.startswith("pm list packages -f"):
        for app in apps:
            print("package:/data/app/%s/base.apk=%s versionCode:%s" % (app, app, text("version")))
    elif line.startswith("pm list packages"):
        for app in apps:
            print("package:" + app)
    elif line.startswith("pm path"):
        print("package:/data/app/x/base.apk")
    elif line == "getprop ro.serialno":
        print(text("same-phone.txt") or args[1])
    elif line.startswith("dumpsys activity"):
        sys.stdout.write(text("displays.txt"))
    elif line.startswith("unzip"):
        if has("slow"):
            time.sleep(20)
        app, name = re.match(r"unzip -p '/data/app/([^/]+)/base.apk' '([^']+)'", line).groups()
        path = os.path.join(here, "apps", app, name)
        data = open(path, "rb").read() if os.path.exists(path) else b""
        sys.stdout.buffer.write(gzip.compress(data) if "| gzip" in line else data)
    elif not line.startswith("monkey"):
        sys.exit(1)
    """#

    static let scrcpyScript = #"""
    #!/usr/bin/python3
    import os, signal, sys, time
    here = os.path.dirname(os.path.abspath(__file__))
    signal.signal(signal.SIGINT, lambda *_: os._exit(0))
    app = next((a.split("=", 1)[1] for a in sys.argv if a.startswith("--start-app=")), "")
    def say(words):
        print(words, flush=True)
    with open(os.path.join(here, "windows.txt"), "a") as log:
        log.write(" ".join(sys.argv[1:]) + " ICON=" + os.environ.get("SCRCPY_ICON_DIR", "") + "\n")
    if os.path.exists(os.path.join(here, "takes-long")):
        time.sleep(1)
    say("[server] INFO: New display: 1080x2160/420 (id=5)")
    if os.path.exists(os.path.join(here, "refuses-" + app)):
        say("java.lang.SecurityException: Permission Denial: starting Intent { act=x } from null with launchDisplayId=5")
    end = time.time() + 60
    while time.time() < end:
        if os.path.exists(os.path.join(here, "blocks-clicks")):
            say("[server] ERROR: Injecting input events requires the caller (or the source of the instrumentation, if any) to have the INJECT_EVENTS permission.")
            say('[server] ERROR: Make sure you have enabled "USB debugging (Security Settings)" and then rebooted your device.')
        if os.path.exists(os.path.join(here, "unplugged")):
            say("WARN: Device disconnected")
            time.sleep(0.2)
            sys.exit(2)
        time.sleep(0.05)
    """#
}

@MainActor
func waitFor(_ seconds: Double = 30, _ done: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done() {
        if Date() > end { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}
