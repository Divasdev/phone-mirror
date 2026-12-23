import Foundation
@testable import PhoneMirror

/// A pretend phone for the tests: a small script that answers the adb file commands
/// (`ls`, `push`, `pull`) from a folder on the Mac, and the few others the app uses (pairing,
/// screenshots, battery, opening an app). No real phone is touched.
struct FakePhone {
    let root: URL
    let serial = "FAKE123"

    var adb: ADB { ADB(executable: root.appendingPathComponent("adb")) }
    /// The folder that plays the phone's /sdcard.
    var storage: URL { root.appendingPathComponent("phone") }
    var device: Device { Device(serial: serial, state: "device", model: "Fake_Phone", connection: .usb) }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("phonemirror-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: storage.appendingPathComponent("Download"),
                                                withIntermediateDirectories: true)
        let script = root.appendingPathComponent("adb")
        try FakePhone.script.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }

    /// Puts a file on the pretend phone, e.g. add("Download/a.txt", "hello").
    func add(_ path: String, _ contents: String = "x") throws {
        let url = storage.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    func read(_ path: String) -> String? {
        try? String(contentsOf: storage.appendingPathComponent(path), encoding: .utf8)
    }

    func names(in folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: storage.appendingPathComponent(folder).path)) ?? []).sorted()
    }

    /// While this is on, every copy first writes a few bytes and then hangs.
    func setSlow(_ slow: Bool) {
        let flag = root.appendingPathComponent("slow")
        if slow { FileManager.default.createFile(atPath: flag.path, contents: nil) }
        else { try? FileManager.default.removeItem(at: flag) }
    }

    /// Writes a small file next to the script that tells it how to behave, e.g.
    /// set("mdns.txt", "…") for what `adb mdns services` lists, set("pair-secret.txt", "123456").
    func set(_ name: String, _ contents: String) throws {
        try contents.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func set(_ name: String, data: Data) throws {
        try data.write(to: root.appendingPathComponent(name))
    }

    func has(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path)
    }

    /// Every adb command the pretend phone received (its arguments without `-s <serial>`), one per line.
    var calls: [String] {
        ((try? String(contentsOf: root.appendingPathComponent("calls.txt"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    /// Every `adb shell …` command the pretend phone received, one per line.
    var shellLog: String {
        (try? String(contentsOf: root.appendingPathComponent("shell-log.txt"), encoding: .utf8)) ?? ""
    }

    /// A fresh empty folder on the Mac side.
    func macFolder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    private static let script = #"""
    #!/usr/bin/python3
    import os, shutil, sys, time

    here = os.path.dirname(os.path.abspath(__file__))
    root = os.path.join(here, "phone")
    slow = os.path.exists(os.path.join(here, "slow"))

    def fail(message):
        sys.stderr.write("adb: error: " + message + "\n")
        sys.exit(1)

    def flag(name):
        return os.path.exists(os.path.join(here, name))

    def touch(name):
        open(os.path.join(here, name), "w").close()

    def text(name):
        path = os.path.join(here, name)
        return open(path).read() if os.path.exists(path) else None

    def local(path):
        if path != "/sdcard" and not path.startswith("/sdcard/"):
            fail("bad path " + path)
        return root + path[len("/sdcard"):]

    args = sys.argv[1:]
    if args[:1] == ["-s"]:
        args = args[2:]
    command, rest = args[0], args[1:]
    with open(os.path.join(here, "calls.txt"), "a") as log:
        log.write(" ".join(args) + "\n")

    if command == "devices":
        print("List of devices attached")
        if not flag("no-usb"):
            print("FAKE123 device usb:1-1 product:fake model:Fake_Phone device:fake transport_id:1")
        if flag("connected"):
            print("adb-FAKE123-AbCdEf._adb-tls-connect._tcp device product:fake model:Fake_Phone device:fake transport_id:2")
    elif command == "start-server":
        touch("server-running")
    elif command == "kill-server":
        if flag("server-running"):
            os.remove(os.path.join(here, "server-running"))
    elif command == "server-status":
        if not flag("server-running"):
            sys.stderr.write("* daemon not running; starting now at tcp:5037\n* daemon started successfully\n")
            touch("server-running")
        print('version: "37.0.3"')
        print('executable_absolute_path: "%s"' % ((text("server-path.txt") or "/opt/homebrew/bin/adb").strip()))
    elif command == "mdns" and rest == ["services"]:
        print("List of discovered mdns services")
        sys.stdout.write(text("mdns.txt") or "")
    elif command == "pair":
        target, secret = rest[0], rest[1]
        if secret == (text("pair-secret.txt") or "").strip():
            touch("paired")
            print("Successfully paired to %s [guid=adb-FAKE123-AbCdEf]" % target)
        else:
            print("Failed: Wrong password or connection was dropped.")
            sys.exit(1)
    elif command == "connect":
        if flag("paired"):
            touch("connected")
            print("connected to " + rest[0])
        else:
            print("failed to connect to " + rest[0])
    elif command == "exec-out" and rest == ["screencap", "-p"]:
        sys.stdout.buffer.write(open(os.path.join(here, "screen.bin"), "rb").read())
    elif command == "shell":
        line = " ".join(rest)
        with open(os.path.join(here, "shell-log.txt"), "a") as log:
            log.write(line + "\n")
        if line == "dumpsys battery":
            print("Current Battery Service state:\n  AC powered: false\n  USB powered: true\n  status: 2\n"
                  "  level: 76\n  scale: 100\n  temperature: 312")
        elif line.startswith("cmd notification list; echo"):
            sys.stdout.write(text("notifications.txt") or "")
        elif rest[:2] == ["monkey", "-p"]:
            if rest[2] == "com.example.notes":
                print("  bash arg: -p\nEvents injected: 1\n## Network stats: elapsed time=12ms")
            else:
                print("** No activities found to run, monkey aborted.")
        elif rest[:2] == ["input", "keyevent"] and len(rest) == 3 and (rest[2].isdigit() or rest[2] == "KEYCODE_WAKEUP"):
            pass
        elif rest[:4] == ["cmd", "package", "resolve-activity", "--brief"]:
            print(text("camera.txt") or "No activity found")
        elif rest[:3] == ["am", "start", "-a"]:
            print("Starting: Intent { act=%s }" % rest[3])
        elif line == "dumpsys power | grep -m 1 mWakefulness=":
            print("  mWakefulness=" + (text("wakefulness.txt") or "Awake"))
        elif line == "settings put global adb_wifi_enabled 0":
            if flag("connected"):
                os.remove(os.path.join(here, "connected"))
        else:
            fail("unknown shell command")
    elif command == "ls":
        folder = local(rest[0])
        if os.path.isdir(folder):
            for name in [".", ".."] + sorted(os.listdir(folder)):
                info = os.lstat(os.path.join(folder, name))
                print("%08x %08x %08x %s" % (info.st_mode, info.st_size, int(info.st_mtime), name))
    elif command == "push":
        source, target = rest[0], local(rest[1])
        if os.path.isdir(target):
            target = os.path.join(target, os.path.basename(source))
        if slow:
            time.sleep(30)
        if os.path.isdir(source):
            shutil.copytree(source, target)
        else:
            os.makedirs(os.path.dirname(target), exist_ok=True)
            shutil.copy2(source, target)
        print("1 file pushed, 0 skipped.")
    elif command == "pull":
        rest = [a for a in rest if a != "-a"]
        source, target = local(rest[0]), rest[1]
        if not os.path.exists(source):
            fail("failed to stat remote object '%s': No such file or directory" % rest[0])
        if os.path.isdir(target):
            target = os.path.join(target, os.path.basename(source))
        if slow:
            with open(target, "wb") as partial:
                partial.write(b"half")
            time.sleep(30)
        if os.path.isdir(source):
            shutil.copytree(source, target)
        else:
            shutil.copy2(source, target)
        print("1 file pulled, 0 skipped.")
    else:
        fail("unknown command")
    """#
}
