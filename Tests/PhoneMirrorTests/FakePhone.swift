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

    func add(_ path: String, data: Data, modified: Date? = nil) throws {
        let url = storage.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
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

    /// While this is on, nothing that is copied from the phone arrives completely.
    func setCableLoose(_ loose: Bool) throws {
        if loose { try set("cable-loose", "") } else { try FileManager.default.removeItem(at: root.appendingPathComponent("cable-loose")) }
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

    /// What happened to its screen, in order: armed, dark, lit, asleep, woken, kept, locked.
    var events: [String] {
        ((try? String(contentsOf: root.appendingPathComponent("events.txt"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    /// What its gallery was told about, in order: as on a real phone, a file that was only pushed isn't there.
    var gallery: [String] {
        ((try? String(contentsOf: root.appendingPathComponent("gallery.txt"), encoding: .utf8)) ?? "")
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

    def write(name, contents):
        with open(os.path.join(here, name), "w") as f:
            f.write(contents)

    def event(name):
        with open(os.path.join(here, "events.txt"), "a") as f:
            f.write(name + "\n")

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
            # paired-name.txt: the phone's name when it announced itself twice, "adb-FAKE123-AbCdEf (2)".
            print((text("paired-name.txt") or "adb-FAKE123-AbCdEf") + "._adb-tls-connect._tcp device product:fake model:Fake_Phone device:fake transport_id:2")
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
    elif command == "exec-out" and rest and rest[0].split()[0] == "screencap":
        line = " ".join(rest)
        if not line.startswith("screencap -p"):
            fail("unknown screencap")
        # Like Android 14 on a phone with two screens: a warning on the error output, which exec-out mixes in.
        if flag("two-screens") and not line.endswith(" 2>/dev/null"):
            print("[Warning] Multiple displays were found, but no display id was specified! Defaulting to the first display found, "
                  "however this default is not guaranteed to be consistent across captures.", flush=True)
        sys.stdout.buffer.write(open(os.path.join(here, "screen.bin"), "rb").read())
    elif command == "exec-out" and rest[0].startswith("dd if='"):
        # The first part of a file, for a small picture of it.
        import re
        asked = re.fullmatch(r"dd if='([^']+)' bs=(\d+) count=(\d+) 2>/dev/null", rest[0])
        if len(rest) != 1 or not asked:
            fail("unknown dd")
        if os.path.exists(local(asked[1])):
            # adb says nothing when the link breaks off in the middle: there is only less of the file.
            sys.stdout.buffer.write(open(local(asked[1]), "rb").read(700 if flag("cable-loose") else int(asked[2]) * int(asked[3])))
    elif command == "forward":
        if rest[0] == "--remove":
            touch("forward-removed")
        else:
            import socket
            probe = socket.socket()
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
            probe.close()
            with open(os.path.join(here, rest[1].split(":")[1]), "w") as f:
                f.write(str(port))
            print(port)
    elif command == "shell" and rest[0].startswith("CLASSPATH="):
        # The phone-side part of scrcpy. It sends what is in link-video.bin (scrcpy's own format, made by
        # the test) and writes down what the Mac sends (link-control.bin). Its clipboard is clipboard.txt.
        import socket, struct, threading
        options = dict(a.split("=", 1) for a in rest[4:] if "=" in a)
        with open(os.path.join(here, "link-options.txt"), "w") as f:
            f.write(" ".join(rest))
        if flag("link-refuses"):
            print("[server] ERROR: Could not open the camera")
            sys.exit(1)
        door = socket.socket()
        door.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        door.bind(("127.0.0.1", int(text("scrcpy_" + options["scid"]))))
        door.listen(2)
        with_video, with_control = options.get("video") != "false", options.get("control") != "false"
        connections = []
        for _ in range(with_video + with_control):
            connection = door.accept()[0]
            if not connections:
                connection.sendall(b"\0")
            connections.append(connection)
        door.close()
        if with_video:
            if flag("link-no-picture"):
                # No encoder left: the real one names its codec, and then the connection ends.
                connections[0].sendall(b"h264")
                os._exit(1)
            connections[0].sendall(open(os.path.join(here, "link-video.bin"), "rb").read())
        dark = False
        if with_control and options.get("power_on") != "false" and text("wakefulness.txt") == "Asleep":
            write("wakefulness.txt", "Awake")
            event("woken")
        def take(connection, count):
            data = b""
            while len(data) < count:
                more = connection.recv(count - len(data))
                if not more:
                    # scrcpy's clean-up: a dark screen is lit again, unless the phone sleeps.
                    if dark and text("wakefulness.txt") != "Asleep":
                        event("lit")
                    os._exit(0)
                data += more
            return data
        if with_control:
            connection = connections[-1]
            sizes = {0: 13, 2: 31, 3: 20, 4: 1, 5: 0, 6: 0, 7: 0, 8: 1, 10: 1, 11: 0, 17: 0, 18: 1}
            while True:
                kind = take(connection, 1)
                if kind[0] == 1:
                    head = take(connection, 4)
                    body = head + take(connection, struct.unpack(">I", head)[0])
                elif kind[0] == 9:
                    head = take(connection, 13)
                    words = take(connection, struct.unpack(">I", head[9:])[0])
                    body = head + words
                    with open(os.path.join(here, "clipboard.txt"), "wb") as f:
                        f.write(words)
                    if not flag("link-silent"):
                        connection.sendall(b"\1" + head[:8])
                else:
                    body = take(connection, sizes[kind[0]])
                    if kind[0] == 10:
                        dark = body[0] == 0
                        event("dark" if dark else "lit")
                        print("[server] INFO: Device display turned " + ("off" if dark else "on"), flush=True)
                    if kind[0] == 0 and body[0] == 0 and body[1:5] in (b"\0\0\0\xdf", b"\0\0\0\xe0"):
                        sleeps = body[4] == 0xdf
                        if not flag("deaf"):
                            write("wakefulness.txt", "Asleep" if sleeps else "Awake")
                            event("asleep" if sleeps else "woken")
                    if kind[0] == 4 and body[0] == 0 and text("wakefulness.txt") == "Asleep":
                        write("wakefulness.txt", "Awake")
                        event("woken")
                    if kind[0] == 8 and flag("clipboard.txt") and not flag("link-silent"):
                        words = open(os.path.join(here, "clipboard.txt"), "rb").read()
                        connection.sendall(b"\0" + struct.pack(">I", len(words)) + words)
                with open(os.path.join(here, "link-control.bin"), "ab") as f:
                    f.write(kind + body)
                if flag("link-breaks"):
                    os.remove(os.path.join(here, "link-breaks"))
                    os._exit(1)
        else:
            take(connections[0], 1)
    elif command == "shell":
        line = " ".join(rest)
        with open(os.path.join(here, "shell-log.txt"), "a") as log:
            log.write(line + "\n")
        if line.startswith("trap '' HUP; echo ready; read -r answer;"):
            # Pocket mode's lock: waits for one line and locks the phone unless it is "keep".
            if flag("no-lock"):
                fail("closed")
            print("ready", flush=True)
            event("armed")
            answer = sys.stdin.readline().strip()
            event("kept" if answer == "keep" else "locked")
            if answer != "keep":
                write("wakefulness.txt", "Asleep")
        elif line == "dumpsys battery":
            print("Current Battery Service state:\n  AC powered: false\n  USB powered: true\n  status: 2\n"
                  "  level: 76\n  scale: 100\n  temperature: 312")
        elif line.startswith("getprop ro.serialno; echo '--- names'; cmd notification list"):
            sys.stdout.write(text("notifications.txt") or "")
        elif rest[:-1] == "cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER".split():
            screens = {"com.example.notes": "com.example.notes/.Main$Start", "com.example.shy": "com.example.shy/com.example.other.Main"}
            if rest[-1] in screens:
                print("1 activities found:\n  Activity #0:\n    priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=false\n    "
                      + screens[rest[-1]])
            else:
                print("No activities found")
        elif line.startswith("am start -a android.intent.action.MAIN ") and rest[-2] == "-n":
            print("Starting: Intent { act=android.intent.action.MAIN cat=[android.intent.category.LAUNCHER] flg=0x10200000 cmp=%s }" % rest[-1].strip("'"))
            if "com.example.shy" in rest[-1]:
                fail("java.lang.SecurityException: Permission Denial: starting Intent")
        elif rest[:2] == ["input", "keyevent"] and len(rest) == 3 and (rest[2].isdigit() or rest[2] == "KEYCODE_WAKEUP"):
            pass
        elif rest[:4] == ["cmd", "package", "resolve-activity", "--brief"]:
            print(text("camera.txt") or "No activity found")
        elif rest[:3] == ["am", "start", "-a"]:
            print("Starting: Intent { act=%s }" % rest[3])
        elif line.startswith("am broadcast "):
            import re, urllib.parse
            for one in line.split("; "):
                asked = re.fullmatch(r"am broadcast --user 0 -f 0x01000000 -a android\.intent\.action\.MEDIA_SCANNER_SCAN_FILE"
                                     r" -d file://(/[A-Za-z0-9/._%-]+)", one)
                if not asked or len(line) > 3000:
                    fail("unknown broadcast")
                path = urllib.parse.unquote(asked[1])
                if os.path.exists(local(path)):
                    with open(os.path.join(here, "gallery.txt"), "a") as f:
                        f.write(path + "\n")
                print("Broadcasting: Intent { act=android.intent.action.MEDIA_SCANNER_SCAN_FILE dat=file:///... flg=0x1000000 }")
                print("Broadcast completed: result=0")
        elif line == "dumpsys power | grep -m 1 mWakefulness=":
            print("  mWakefulness=" + (text("wakefulness.txt") or "Awake"))
        elif rest[:3] == ["stat", "-c", "%s"] and len(rest) == 4 and rest[3][0] == rest[3][-1] == "'" and "'" not in rest[3][1:-1]:
            if not os.path.exists(local(rest[3][1:-1])):
                fail("No such file or directory")
            print(os.path.getsize(local(rest[3][1:-1])))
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
        if rest[1].startswith("/data/local/tmp/phone-mirror-"):
            print("1 file pushed, 0 skipped.")
            sys.exit(0)
        source, target = rest[0], local(rest[1])
        waited = 0
        while flag("hold") and waited < 40:
            time.sleep(0.02)
            waited += 0.02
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
        if flag("cable-loose"):
            sys.exit(1) # and nothing here either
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
