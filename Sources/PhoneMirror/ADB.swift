import Foundation

/// One phone as reported by `adb devices -l`.
struct Device: Equatable {
    enum Connection { case usb, wifi }

    let serial: String       // e.g. "abc123" (USB) or "192.168.1.50:5555" (Wi-Fi)
    let state: String        // "device" = ready, or "unauthorized", "offline", ...
    let model: String?       // e.g. "2201116PI"
    let connection: Connection

    var isReady: Bool { state == "device" }
    /// Android Studio's pretend phone, "emulator-5554": a program on this Mac. adb lists it like a phone on the cable.
    var isEmulator: Bool { serial.hasPrefix("emulator-") }
    /// A real phone on the cable.
    var isOnCable: Bool { connection == .usb && !isEmulator }
}

/// One phone that adb found on the local network with mDNS (Android 11+ wireless debugging).
struct MDNSService: Equatable {
    enum Kind { case pairing, connect }

    let name: String   // e.g. "adb-R5CT123ABC-AbCdEf", or the name this app put in its QR code
    let kind: Kind     // .pairing: the phone shows a pairing screen; .connect: ready to connect
    let ip: String     // always a private home-network address (checked)
    let port: Int
}

/// The phone's battery, from `dumpsys battery`.
struct PhoneBattery: Equatable {
    var percent: Int
    var charging: Bool
    var full: Bool
    /// The battery's temperature in °C, if the phone said.
    var temperature: Double?

    /// From 40 °C a phone starts to slow itself down; worth knowing when it's in a bag.
    var isWarm: Bool { (temperature ?? 0) >= 40 }

    /// Reads lines like "  level: 76", "  scale: 100", "  status: 2", "  temperature: 312".
    init?(dumpsys text: String) {
        var values: [String: Int] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, let number = Int(parts[1]) { values[parts[0]] = number }
        }
        guard let level = values["level"] else { return nil }
        let scale = values["scale"].flatMap { $0 > 0 ? $0 : nil } ?? 100
        percent = Int(max(0, min(100, (Double(level) * 100 / Double(scale)).rounded())))
        // BatteryManager: 2 = charging, 5 = full.
        charging = values["status"] == 2
        full = values["status"] == 5
        temperature = values["temperature"].map { Double($0) / 10 } // tenths of a degree
    }

    init(percent: Int, charging: Bool, full: Bool = false, temperature: Double? = nil) {
        self.percent = percent
        self.charging = charging
        self.full = full
        self.temperature = temperature
    }

    /// e.g. "🔋 Phone battery: 76%, charging" or "🪫 Phone battery: 12% · 🌡 warm (43 °C)"
    var menuLine: String {
        var text = (percent <= 15 && !charging ? "🪫" : "🔋") + " Phone battery: \(percent)%"
        if full { text += ", full" } else if charging { text += ", charging" }
        if isWarm, let temperature {
            text += " · 🌡 warm (\(Int(temperature.rounded())) °C)"
        }
        return text
    }
}

/// Small, safe wrapper around the adb program.
/// Every call uses an arguments array — never a shell string.
struct ADB {
    let executable: URL

    var environment: [String: String] {
        ProcessRunner.safeEnvironment(adbPath: executable.path)
    }

    /// Run `adb <arguments>`.
    func run(_ arguments: [String], timeout: TimeInterval = 10) async -> ProcessResult {
        await ProcessRunner.run(executable, arguments, environment: environment, timeout: timeout)
    }

    /// Same, but blocking — only used while the app is quitting.
    func runBlocking(_ arguments: [String], timeout: TimeInterval = 4) -> ProcessResult {
        ProcessRunner.runBlocking(executable, arguments, environment: environment, timeout: timeout)
    }

    /// Start the adb background server once, with its output sent nowhere.
    func startServer() async {
        _ = await run(["start-server"], timeout: 10)
    }

    /// Makes sure the adb background server is one this app started, now. Called at launch.
    ///
    /// The server keeps running after the app that started it has quit, and also after that app was
    /// replaced by a new version. macOS only lets a server onto the local network on behalf of the app
    /// that started it, so such a leftover can't find or reach phones on the Wi-Fi any more: "Pair
    /// Without Cable" waits forever and Go Wireless says "No route to host" (seen 2026-11-26). So a
    /// leftover of Phone Mirror's own adb is restarted. Another program's adb (Android Studio,
    /// Homebrew) is left alone; Go Wireless and the pairing window restart it only if it fails.
    func ensureOwnServer() async {
        let status = await run(["server-status"], timeout: 10)
        // No server was running: this call just started one, from this app.
        if status.combinedOutput.contains("daemon started successfully") { return }
        guard status.succeeded else { return await startServer() } // an adb too old to say: as before
        guard let path = ADB.serverPath(status.stdout), ADB.isPhoneMirrorHelper(path, ours: executable.path) else { return }
        _ = await run(["kill-server"], timeout: 10)
        await startServer()
    }

    /// `executable_absolute_path: "/Applications/Phone Mirror.app/Contents/Helpers/adb"` from
    /// `adb server-status`.
    static func serverPath(_ text: String) -> String? {
        for line in text.split(separator: "\n") where line.hasPrefix("executable_absolute_path:") {
            let value = line.dropFirst("executable_absolute_path:".count).trimmingCharacters(in: .whitespaces)
            return value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return nil
    }

    /// Is this server program Phone Mirror's own adb (this copy, or another version of the app)?
    static func isPhoneMirrorHelper(_ path: String, ours: String) -> Bool {
        path == ours || path.hasSuffix("/Phone Mirror.app/Contents/Helpers/adb")
    }

    // MARK: Devices

    func devices() async -> [Device] {
        ADB.parseDevices(await run(["devices", "-l"], timeout: 5).stdout)
    }

    func devicesBlocking() -> [Device] {
        ADB.parseDevices(runBlocking(["devices", "-l"], timeout: 3).stdout)
    }

    /// Turns the text output of `adb devices -l` into Device values.
    static func parseDevices(_ text: String) -> [Device] {
        var result: [Device] = []
        for line in text.split(separator: "\n") {
            // Skip the header and adb's "* daemon started *" messages.
            guard !line.hasPrefix("List of"), !line.hasPrefix("*") else { continue }
            // The name ends at the first space. Only a phone paired without a cable can have one inside its name:
            // "adb-R5CT123ABC-AbCdEf (2)._adb-tls-connect._tcp" (see Validation.isSafeSerial).
            let nameEnd = line.range(of: Validation.pairedPhoneEnding)?.upperBound
                ?? line.firstIndex(where: { $0 == " " || $0 == "\t" }) ?? line.endIndex
            let serial = String(line[..<nameEnd])
            let fields = line[nameEnd...].split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let state = fields.first, Validation.isSafeSerial(serial) else { continue }

            let model = fields.first(where: { $0.hasPrefix("model:") }).map { String($0.dropFirst(6)) }
            result.append(Device(serial: serial, state: state, model: model,
                                 connection: connectionType(for: serial)))
        }
        return result
    }

    /// The IP part of a Wi-Fi serial like "192.168.0.10:5555" (nil for USB / mDNS names).
    static func ipAddress(ofSerial serial: String) -> String? {
        Validation.privateHostPort(serial)?.ip
    }

    /// Wi-Fi devices show up as "ip:port" or as an mDNS name (Android 11+ wireless debugging).
    static func connectionType(for serial: String) -> Device.Connection {
        if serial.contains("._adb-tls-connect._tcp") { return .wifi }
        let pieces = serial.split(separator: ":")
        if pieces.count == 2, Validation.parseIPv4(String(pieces[0])) != nil { return .wifi }
        return .usb
    }

    // MARK: Awake or asleep

    /// Is the phone awake? false after its power button was pressed (Android calls that "Asleep"
    /// or "Dozing"); nil if the phone gave no answer. Read-only. The question is one fixed line
    /// that the phone's own shell runs: the full report is about 200 KB, the answer is one word.
    func isAwake(serial: String) async -> Bool? {
        guard Validation.isSafeSerial(serial) else { return nil }
        let result = await run(["-s", serial, "shell", "dumpsys power | grep -m 1 mWakefulness="], timeout: 6)
        return ADB.parseAwake(result.stdout)
    }

    /// Reads "  mWakefulness=Awake" (or Asleep, Dozing, Dreaming).
    static func parseAwake(_ text: String) -> Bool? {
        guard let range = text.range(of: "mWakefulness=") else { return nil }
        let word = text[range.upperBound...].prefix { $0.isLetter }
        switch word {
        case "Awake", "Dreaming": return true      // "Dreaming" is the screen saver: still on
        case "Asleep", "Dozing":  return false
        default:                   return nil
        }
    }

    // MARK: Screenshot

    /// Saves a full-size picture of the phone's screen into `file` (which must already be open
    /// and empty). `adb exec-out screencap -p` sends the PNG straight to the Mac; nothing is
    /// saved on the phone. Returns nil when it worked, otherwise what went wrong.
    /// The command is one fixed line for the phone's shell: a phone with two screens also prints a warning
    /// (Android 14 and newer), and `exec-out` would put that into the picture.
    func screenshot(serial: String, into file: FileHandle) async -> String? {
        guard Validation.isSafeSerial(serial) else { return "Refused: that phone name doesn’t look right." }
        let result = await ProcessRunner.run(executable, ["-s", serial, "exec-out", "screencap -p 2>/dev/null"],
                                             environment: environment, timeout: 30, standardOutput: file)
        if result.timedOut { return "The phone took too long to send the picture." }
        return result.succeeded ? nil : (result.stderr.isEmpty ? "adb stopped with code \(result.exitCode)." : result.stderr)
    }

    /// The first eight bytes of every PNG picture.
    static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    /// The picture in what the phone sent. A phone with two screens (one that folds) puts a warning in front of it:
    /// "Multiple displays were found…" (Android's screencap.cpp), and `exec-out` has only one stream for both.
    static func picture(in sent: Data) -> Data? {
        guard let start = sent.prefix(4096).range(of: pngSignature)?.lowerBound else { return nil }
        return start == sent.startIndex ? sent : Data(sent[start...])
    }

    // MARK: Battery

    /// The phone's battery (read-only: `dumpsys battery`). nil if the phone gave no answer.
    func battery(serial: String) async -> PhoneBattery? {
        guard Validation.isSafeSerial(serial) else { return nil }
        return PhoneBattery(dumpsys: await run(["-s", serial, "shell", "dumpsys", "battery"], timeout: 5).stdout)
    }

    // MARK: Apps

    /// Opens an app on the phone, the way its icon on the home screen would. The package name
    /// is checked first, because the phone's shell reads this command.
    /// Returns nil when it worked, otherwise what the phone said.
    func openApp(_ package: String, serial: String) async -> String? {
        guard Validation.isSafeSerial(serial), Validation.isSafePackageName(package) else {
            return "Refused: that app name doesn’t look right."
        }
        // Not `monkey`, the short way to do this: it always switches the phone's auto-rotate on when it ends.
        let icon = ["-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER"]
        let answer = await run(["-s", serial, "shell", "cmd", "package", "query-activities", "--brief"] + icon + [package], timeout: 8)
        guard let screen = ADB.mainScreen(of: package, in: answer.stdout) else { return answer.combinedOutput }
        // The flags a home screen uses: a new task, or the app as it was left.
        let result = await run(["-s", serial, "shell", "am", "start"] + icon + ["-f", "0x10200000", "-n", "'\(screen)'"], timeout: 10)
        return result.succeeded && ADB.wasStarted(result.combinedOutput) ? nil : result.combinedOutput
    }

    /// The first screen of this app in the answer of `cmd package query-activities --brief`, e.g.
    /// "com.whatsapp/.Main" or "com.example/.Outer$Inner". The phone's shell reads it next (inside single
    /// quotes), so only plain letters, digits, "_", "." and "$" get through.
    static func mainScreen(of package: String, in output: String) -> String? {
        output.split(separator: "\n").lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { line in
            let start = package + "/", name = line.utf8.dropFirst(start.utf8.count)
            return line.utf8.starts(with: start.utf8) && !name.isEmpty && name.count <= 255 && name.allSatisfy {
                (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || [0x5F, 0x2E, 0x24].contains($0)
            }
        }
    }

    /// `am start` prints "Starting: Intent { … }" first, whatever happens. A problem is on a line of its own; old
    /// Android versions report it only there.
    static func wasStarted(_ output: String) -> Bool {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.contains { $0.hasPrefix("Starting: ") }
            && !lines.contains { $0.hasPrefix("Error") || !$0.hasPrefix("Starting: ") && $0.contains("Exception") }
    }

    // MARK: Wireless debugging (Android 11+, no cable)

    /// True for a phone connected through Android 11's "Wireless debugging" (paired, encrypted):
    /// it shows up by name ("adb-…._adb-tls-connect._tcp") or at a port other than 5555. Go
    /// Wireless and Hotspot Mode always use 5555.
    static func isPairedWireless(_ serial: String) -> Bool {
        if serial.contains("._adb-tls-connect._tcp") { return true }
        if let hostPort = Validation.privateHostPort(serial) { return hostPort.port != 5555 }
        return false
    }

    /// What adb has found on the local network: phones that are showing a pairing screen, and
    /// phones that have wireless debugging on. adb looks for them by itself (mDNS).
    func mdnsServices() async -> [MDNSService] {
        ADB.parseMDNSServices(await run(["mdns", "services"], timeout: 5).stdout)
    }

    /// Reads `adb mdns services`:
    ///   List of discovered mdns services
    ///   adb-R5CT123ABC-AbCdEf	_adb-tls-connect._tcp	192.168.1.23:37017
    ///   phone-mirror-k3j9x2qa	_adb-tls-pairing._tcp	192.168.1.23:41443
    /// Lines with anything unexpected (a public address, an odd name) are left out.
    static func parseMDNSServices(_ text: String) -> [MDNSService] {
        var result: [MDNSService] = []
        for line in text.split(separator: "\n") {
            let fields = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
            guard fields.count >= 3, let type = fields.first(where: { $0.hasPrefix("_adb-tls-") }) else { continue }
            let kind: MDNSService.Kind
            if type.hasPrefix("_adb-tls-pairing._tcp") { kind = .pairing }
            else if type.hasPrefix("_adb-tls-connect._tcp") { kind = .connect }
            else { continue }
            let name = fields[0]
            guard name != type, Validation.isSafeServiceName(name),
                  let address = fields.last.flatMap(Validation.privateHostPort) else { continue }
            result.append(MDNSService(name: name, kind: kind, ip: address.ip, port: address.port))
        }
        return result
    }

    /// `adb pair ip:port secret`: the secret is the phone's 6-digit code, or the password this app
    /// put into its QR code. Everything is checked before adb sees it.
    func pair(ip: String, port: Int, secret: String) async -> (ok: Bool, output: String) {
        guard Validation.isPrivateLANIPv4(ip), Validation.isValidPort(port) else {
            return (false, "Refused: \(ip):\(port) is not a private home-network address.")
        }
        guard Validation.isSafePairingSecret(secret) else { return (false, "Refused: that code doesn’t look right.") }
        let result = await run(["pair", "\(ip):\(port)", secret], timeout: 25)
        return (ADB.pairingWorked(result.combinedOutput), result.combinedOutput)
    }

    /// "Successfully paired to 192.168.1.23:41443 [guid=adb-R5CT123ABC-AbCdEf]"
    static func pairingWorked(_ output: String) -> Bool {
        output.contains("Successfully paired")
    }

    /// The phone's name from adb's pairing message: "adb-R5CT123ABC-AbCdEf" (nil if missing).
    static func pairedName(_ output: String) -> String? {
        guard let start = output.range(of: "[guid=") else { return nil }
        let name = String(output[start.upperBound...].prefix { $0 != "]" })
        return Validation.isSafeServiceName(name) ? name : nil
    }

    /// The arguments that switch the phone's own "Wireless debugging" setting off (it's the
    /// same switch the person turned on to pair). Sent over that wireless connection, so the
    /// connection ends with it.
    static func wirelessDebuggingOff(serial: String) -> [String] {
        ["-s", serial, "shell", "settings", "put", "global", "adb_wifi_enabled", "0"]
    }

    // MARK: Wireless

    /// `adb connect ip:port` — only after the IP and port pass validation.
    func connect(ip: String, port: Int) async -> (ok: Bool, output: String) {
        guard Validation.isPrivateLANIPv4(ip), Validation.isValidPort(port) else {
            return (false, "Refused: \(ip):\(port) is not a private home-network address.")
        }
        let result = await run(["connect", "\(ip):\(port)"], timeout: 8)
        let text = result.combinedOutput.lowercased()
        let ok = text.contains("connected to") && !text.contains("failed") && !text.contains("unable")
            && !text.contains("cannot")
        return (ok, result.combinedOutput)
    }

    /// The phone's Wi-Fi band and signal (read-only: `cmd wifi status`).
    func wifiBand(serial: String) async -> WiFiBand? {
        let status = await run(["-s", serial, "shell", "cmd", "wifi", "status"], timeout: 5).stdout
        return ADB.parseWifiFrequency(status).flatMap(WiFiBand.init(frequencyMHz:))
    }

    /// Picks "Frequency: 2412MHz" out of `cmd wifi status`. Only this number is read;
    /// the rest of the output (which includes the network name) is ignored and not kept.
    static func parseWifiFrequency(_ text: String) -> Int? {
        guard text.contains("Wifi is connected") else { return nil }
        for field in text.split(whereSeparator: { $0 == "," || $0 == "\n" }) {
            let trimmed = field.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Frequency:") {
                let digits = trimmed.dropFirst("Frequency:".count).drop { $0 == " " }.prefix { $0.isNumber }
                return Int(digits)
            }
        }
        return nil
    }

    /// Reads the phone's Wi-Fi IP address over USB.
    /// Tries `ip route` first, then `ip addr show wlan0`.
    func wifiIP(serial: String) async -> String? {
        let route = await run(["-s", serial, "shell", "ip", "route"], timeout: 5).stdout
        if let ip = ADB.parseIPFromRoute(route) { return ip }

        let addr = await run(["-s", serial, "shell", "ip", "-f", "inet", "addr", "show", "wlan0"], timeout: 5).stdout
        return ADB.parseIPFromAddr(addr)
    }

    /// Example line: "192.168.1.0/24 dev wlan0 proto kernel scope link src 192.168.1.50"
    static func parseIPFromRoute(_ text: String) -> String? {
        for line in text.split(separator: "\n") where line.contains("wlan") {
            let words = line.split(separator: " ").map(String.init)
            if let i = words.firstIndex(of: "src"), i + 1 < words.count,
               Validation.parseIPv4(words[i + 1]) != nil {
                return words[i + 1]
            }
        }
        return nil
    }

    /// Example line: "inet 192.168.1.50/24 brd 192.168.1.255 scope global wlan0"
    static func parseIPFromAddr(_ text: String) -> String? {
        for line in text.split(separator: "\n") {
            let words = line.split(separator: " ").map(String.init)
            if let i = words.firstIndex(of: "inet"), i + 1 < words.count {
                let ip = String(words[i + 1].prefix { $0 != "/" })
                if Validation.parseIPv4(ip) != nil { return ip }
            }
        }
        return nil
    }
}
