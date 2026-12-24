import AppKit
import CoreImage
import Foundation
import Testing
@testable import PhoneMirror

// "Pair Without Cable": the QR code, reading what adb finds on the network, and the whole
// pairing against the pretend phone.

@Test func theQRCodeHoldsWhatAndroidsWirelessDebuggingScreenReads() throws {
    let qr = PairingQRCode.random()
    #expect(qr.name.hasPrefix("phone-mirror-"))
    #expect(qr.name.count == "phone-mirror-".count + 8)
    #expect(qr.password.count == 12)
    #expect(Validation.isSafeServiceName(qr.name))
    #expect(Validation.isSafePairingSecret(qr.password))
    #expect(qr.text == "WIFI:T:ADB;S:\(qr.name);P:\(qr.password);;")
    #expect(PairingQRCode.random() != qr) // new every time

    // The picture really contains that text: read it back the way a camera would.
    let image = try #require(qr.image(size: 180))
    let picture = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil))
    let found = detector.features(in: CIImage(cgImage: picture)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    #expect(found == [qr.text])
}

@Test func adbsListOfPhonesOnTheNetworkIsRead() {
    let text = """
    List of discovered mdns services
    adb-R5CT123ABC-AbCdEf	_adb-tls-connect._tcp	192.168.1.23:37017
    phone-mirror-k3j9x2qa	_adb-tls-pairing._tcp.	192.168.1.23:41443
    adb-R5CT123ABC-Zz9	_adb-tls-pairing._tcp	10.0.0.7:39001
    adb-public	_adb-tls-connect._tcp	8.8.8.8:37017
    adb-badport	_adb-tls-connect._tcp	192.168.1.23:80
    -dash-name	_adb-tls-pairing._tcp	192.168.1.23:41000
    adb-ipv6	_adb-tls-connect._tcp	[fe80::1]:37017
    printer	_ipp._tcp	192.168.1.40:631
    """
    let services = ADB.parseMDNSServices(text)
    #expect(services == [
        MDNSService(name: "adb-R5CT123ABC-AbCdEf", kind: .connect, ip: "192.168.1.23", port: 37017),
        MDNSService(name: "phone-mirror-k3j9x2qa", kind: .pairing, ip: "192.168.1.23", port: 41443),
        MDNSService(name: "adb-R5CT123ABC-Zz9", kind: .pairing, ip: "10.0.0.7", port: 39001),
    ])
    #expect(ADB.parseMDNSServices("List of discovered mdns services\n").isEmpty)
}

@Test func adbsPairingAnswerIsRead() {
    let worked = "Successfully paired to 192.168.1.23:41443 [guid=adb-R5CT123ABC-AbCdEf]"
    #expect(ADB.pairingWorked(worked))
    #expect(ADB.pairedName(worked) == "adb-R5CT123ABC-AbCdEf")
    #expect(!ADB.pairingWorked("Failed: Wrong password or connection was dropped."))
    #expect(ADB.pairedName("Successfully paired to 192.168.1.23:41443") == nil)
    #expect(ADB.pairedName("[guid=bad name; rm]") == nil)
}

@Test func pairingCodesAndSecretsAreChecked() {
    #expect(Validation.isPairingCode("123456"))
    #expect(!Validation.isPairingCode("12345"))
    #expect(!Validation.isPairingCode("1234567"))
    #expect(!Validation.isPairingCode("12a456"))
    #expect(!Validation.isPairingCode("١٢٣٤٥٦")) // digits from another script
    #expect(Validation.isSafePairingSecret("Ab3dEf9hJk2m"))
    #expect(!Validation.isSafePairingSecret("-12345"))
    #expect(!Validation.isSafePairingSecret("12345 6"))
    #expect(!Validation.isSafePairingSecret("123;456"))
}

@Test func nothingIsSentToAnAddressOutsideTheHomeNetwork() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("pair-secret.txt", "123456")
    let publicAddress = await phone.adb.pair(ip: "8.8.8.8", port: 41443, secret: "123456")
    #expect(!publicAddress.ok && publicAddress.output.hasPrefix("Refused"))
    let systemPort = await phone.adb.pair(ip: "192.168.1.23", port: 80, secret: "123456")
    #expect(!systemPort.ok && systemPort.output.hasPrefix("Refused"))
    let oddSecret = await phone.adb.pair(ip: "192.168.1.23", port: 41443, secret: "--help")
    #expect(!oddSecret.ok && oddSecret.output.hasPrefix("Refused"))
    #expect(!phone.has("paired"))
}

@MainActor
@Test(.timeLimit(.minutes(1))) func scanningTheQRCodePairsAndConnects() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("no-usb", "")
    var connectedCalls = 0
    let pairing = WirelessPairing(adb: { phone.adb }, onConnected: { connectedCalls += 1 })
    pairing.lookInterval = .milliseconds(50)

    // Nothing scanned yet: it keeps looking.
    #expect(await pairing.lookOnce() == false)
    #expect(pairing.step == .looking)

    // The phone scanned the code: it announces itself under the code's name, and expects the
    // code's password. After pairing, the phone is ready to connect at another port.
    try phone.set("pair-secret.txt", pairing.qr.password)
    try phone.set("mdns.txt", """
    \(pairing.qr.name)	_adb-tls-pairing._tcp	192.168.1.23:41443
    adb-FAKE123-AbCdEf	_adb-tls-connect._tcp	192.168.1.23:37017

    """)
    #expect(await pairing.lookOnce() == true)
    #expect(phone.has("paired"))
    #expect(phone.has("connected")) // the app helped adb along with `adb connect`
    #expect(pairing.step == .connected("Fake Phone"))
    #expect(connectedCalls == 1)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func aWrongPairingCodeCanBeTypedAgain() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("no-usb", "")
    try phone.set("pair-secret.txt", "123456")
    let pairing = WirelessPairing(adb: { phone.adb })

    // The phone shows "Pair device with pairing code", and the person opened the code section:
    // the Mac finds that screen by itself.
    pairing.codeMode = true
    try phone.set("mdns.txt", "adb-FAKE123-Qq1\t_adb-tls-pairing._tcp\t192.168.1.23:39001\n")
    #expect(await pairing.lookOnce() == false)
    #expect(pairing.codeScreen?.ip == "192.168.1.23")

    pairing.typedCode = "111111"
    await pairing.pairWithCodeNow()
    #expect(pairing.step == .looking)       // still on the code screen…
    #expect(pairing.codeProblem != nil)     // …with a word about it
    #expect(!phone.has("paired"))

    // Typed with a space in the middle: only the digits count. adb connects by itself this time.
    try phone.set("mdns.txt", "adb-FAKE123-Qq1\t_adb-tls-pairing._tcp\t192.168.1.23:39001\n")
    pairing.typedCode = "123 456"
    try phone.set("connected", "") // as if adb's own automatic connection was quick
    await pairing.pairWithCodeNow()
    #expect(phone.has("paired"))
    #expect(pairing.step == .connected("Fake Phone"))
}

@MainActor
@Test(.timeLimit(.minutes(1))) func pairedButNotFoundAsksForTheAddress() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("no-usb", "")
    let pairing = WirelessPairing(adb: { phone.adb })
    pairing.connectRounds = 2

    // The phone scanned, but never announces that it is ready to connect.
    try phone.set("pair-secret.txt", pairing.qr.password)
    try phone.set("mdns.txt", "\(pairing.qr.name)\t_adb-tls-pairing._tcp\t192.168.1.23:41443\n")
    #expect(await pairing.lookOnce() == true)
    #expect(pairing.step == .pairedNotConnected)

    pairing.typedAddress = "8.8.8.8:37017" // not a home-network address: refused
    pairing.connectTyped()
    #expect(pairing.codeProblem != nil)
    #expect(!phone.has("connected"))
}

@Test func switchingWirelessOffReachesEveryKindOfConnection() {
    typealias Step = AppState.WirelessOffStep
    let paired = Device(serial: "adb-FAKE123-AbCdEf._adb-tls-connect._tcp", state: "device", model: "P", connection: .wifi)
    let pairedByAddress = Device(serial: "192.168.1.23:37017", state: "device", model: "P", connection: .wifi)
    let classic = Device(serial: "192.168.1.30:5555", state: "device", model: "Q", connection: .wifi)
    let classicOtherPort = Device(serial: "192.168.1.50:5556", state: "device", model: "R", connection: .wifi)
    let usb = Device(serial: "ABC123", state: "device", model: "Q", connection: .usb)
    let off = { (serial: String) in ADB.wirelessDebuggingOff(serial: serial) }

    // adb's list of announced phones says which ip:port is a paired phone.
    let all = AppState.wirelessOffPlan([paired, pairedByAddress, classic, classicOtherPort, usb],
                                       pairedAddresses: ["192.168.1.23:37017"], savedIP: "192.168.1.30", port: 5555)
    #expect(all.phone == [
        Step(arguments: off(paired.serial), counts: true),
        Step(arguments: off(pairedByAddress.serial), counts: true),
        Step(arguments: ["-s", classic.serial, "usb"], counts: true),
        // A port other than 5555 proves nothing (anyone can run `adb tcpip 5556`): both commands, and
        // only the one that ends the classic mode counts.
        Step(arguments: off(classicOtherPort.serial), counts: false),
        Step(arguments: ["-s", classicOtherPort.serial, "usb"], counts: true),
    ])
    // The USB phone is left alone: `adb usb` would restart adb on it and cut its mirror.
    #expect(!all.phone.contains { $0.arguments.contains(usb.serial) })
    #expect(all.disconnect == [["disconnect", paired.serial], ["disconnect", pairedByAddress.serial],
                               ["disconnect", classic.serial], ["disconnect", classicOtherPort.serial]])

    // Only a paired phone (and a USB phone being mirrored): only its Wireless debugging is switched off.
    let pairedAndUSB = AppState.wirelessOffPlan([paired, usb], pairedAddresses: [], savedIP: nil, port: 5555)
    #expect(pairedAndUSB.phone == [Step(arguments: ["-s", paired.serial, "shell", "settings", "put", "global",
                                                    "adb_wifi_enabled", "0"], counts: true)])

    // No Wi-Fi phone ready at all: the USB phone is told to stop listening, as before.
    let offline = Device(serial: "192.168.1.30:5555", state: "offline", model: nil, connection: .wifi)
    let onlyUSB = AppState.wirelessOffPlan([offline, usb], pairedAddresses: [], savedIP: nil, port: 5555)
    #expect(onlyUSB.phone == [Step(arguments: ["-s", usb.serial, "usb"], counts: true)])
    #expect(onlyUSB.disconnect == [["disconnect", offline.serial]])
}

@MainActor
@Test(.timeLimit(.minutes(1))) func aPhoneThatAnnouncesItsQRPairingUnderItsOwnNameStillPairs() async throws {
    // Seen on HyperOS: after scanning, the phone spins on "Pairing device" and announces itself as
    // "adb-<serial>-…" instead of the name in the QR code.
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("no-usb", "")
    let pairing = WirelessPairing(adb: { phone.adb })
    try phone.set("pair-secret.txt", pairing.qr.password)
    try phone.set("mdns.txt", """
    adb-FAKE123-Xy12Ab\t_adb-tls-pairing._tcp\t192.168.1.23:41443
    adb-FAKE123-Xy12Ab\t_adb-tls-connect._tcp\t192.168.1.23:37017

    """)
    #expect(await pairing.lookOnce() == true)
    #expect(pairing.step == .connected("Fake Phone"))
    #expect(phone.calls.contains("pair 192.168.1.23:41443 \(pairing.qr.password)"))
}

@MainActor
@Test(.timeLimit(.minutes(1))) func theQRPasswordIsTriedOnlyOnceOnAScreenThatIsNotOurs() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("no-usb", "")
    try phone.set("pair-secret.txt", "654321") // it really is the 6-digit screen
    let pairing = WirelessPairing(adb: { phone.adb })
    try phone.set("mdns.txt", "adb-FAKE123-Qq1\t_adb-tls-pairing._tcp\t192.168.1.23:39001\n")
    #expect(await pairing.lookOnce() == false)
    #expect(await pairing.lookOnce() == false)
    #expect(pairing.step == .looking)          // a failed guess changes nothing on screen
    #expect(pairing.codeProblem == nil)
    #expect(phone.calls.filter { $0.hasPrefix("pair ") }.count == 1)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func aPhoneThatIsAlreadyPairedAndConnectedIsReportedAtOnce() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("no-usb", "")
    try phone.set("connected", "") // adb reconnected a phone this Mac paired with before
    let pairing = WirelessPairing(adb: { phone.adb })
    #expect(await pairing.lookOnce() == true)
    #expect(pairing.step == .connected("Fake Phone"))
}

@MainActor
@Test(.timeLimit(.minutes(1))) func aPairedPhoneThatAnnouncedItselfTwiceIsStillFound() async throws {
    // Android can announce wireless debugging again before the last announcement is gone. The network then
    // gives the new one a number, and adb lists the phone under it, with the space (adb's own source says so
    // in KnownWifiHostsFile::IsKnownHost, and scrcpy reads such lines on purpose: its test_adb_parser.c).
    let text = """
    List of devices attached
    0123456789abcdef       device usb:1-1 product:p model:Cable_Phone device:d transport_id:1
    adb-0123456789AB-CDdefg (2)._adb-tls-connect._tcp device product:p model:Paired_Phone device:d transport_id:2
    adb-0123456789AB-CDdefg._adb-tls-connect._tcp offline transport_id:3
    192.168.1.23:5555\tunauthorized
    """
    #expect(ADB.parseDevices(text) == [
        Device(serial: "0123456789abcdef", state: "device", model: "Cable_Phone", connection: .usb),
        Device(serial: "adb-0123456789AB-CDdefg (2)._adb-tls-connect._tcp", state: "device", model: "Paired_Phone", connection: .wifi),
        Device(serial: "adb-0123456789AB-CDdefg._adb-tls-connect._tcp", state: "offline", model: nil, connection: .wifi),
        Device(serial: "192.168.1.23:5555", state: "unauthorized", model: nil, connection: .wifi),
    ])
    // Only that one form: no other name with a space, or with anything after it, is passed on to a program.
    for bad in ["adb-1 (2)", "adb-1 (x)._adb-tls-connect._tcp", "adb-1 (2) ._adb-tls-connect._tcp", "adb 1 (2)._adb-tls-connect._tcp",
                "-s (2)._adb-tls-connect._tcp", "adb-1 (2)._adb-tls-connect._tcp\n", "adb-1 (2)._adb-tls-connect._tcp -e", "a b"] {
        #expect(!Validation.isSafeSerial(bad), "\(bad)")
    }

    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("no-usb", "")
    try phone.set("connected", "")
    try phone.set("paired-name.txt", "adb-FAKE123-AbCdEf (2)")
    let found = try #require(AppState.readyDevice(in: await phone.adb.devices(), pinnedTo: nil))
    #expect(found.serial == "adb-FAKE123-AbCdEf (2)._adb-tls-connect._tcp" && ADB.isPairedWireless(found.serial))
    #expect(await phone.adb.battery(serial: found.serial) != nil) // and it is really asked
    let pairing = WirelessPairing(adb: { phone.adb })
    #expect(await pairing.lookOnce() == true)
    #expect(pairing.step == .connected("Fake Phone"))
}

@MainActor
@Test(.timeLimit(.minutes(1))) func anAdbServerThatFindsNothingIsRestartedOnceButNeverDuringAMirror() async throws {
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("no-usb", "")
    var mirroring = true
    let pairing = WirelessPairing(adb: { phone.adb }, mayRestartServer: { !mirroring })
    for _ in 0..<8 { await pairing.lookOnce() }
    #expect(!phone.calls.contains("kill-server")) // a mirror is running: left alone

    mirroring = false
    for _ in 0..<12 { await pairing.lookOnce() }
    #expect(phone.calls.filter { $0 == "kill-server" }.count == 1) // once, not again and again
    #expect(phone.calls.contains("start-server"))
}

@Test func aLeftoverOfPhoneMirrorsOwnAdbIsRestartedAtLaunch() async throws {
    // Another version's (or an earlier run's) server is still running: restart it.
    let phone = try FakePhone()
    defer { phone.remove() }
    try phone.set("server-running", "")
    try phone.set("server-path.txt", "/Applications/Phone Mirror.app/Contents/Helpers/adb")
    await phone.adb.ensureOwnServer()
    #expect(phone.calls == ["server-status", "kill-server", "start-server"])

    // Another program's adb is left alone.
    let other = try FakePhone()
    defer { other.remove() }
    try other.set("server-running", "")
    try other.set("server-path.txt", "/Users/someone/Library/Android/sdk/platform-tools/adb")
    await other.adb.ensureOwnServer()
    #expect(other.calls == ["server-status"])

    // No server at all: asking started one, from this app. Nothing more to do.
    let none = try FakePhone()
    defer { none.remove() }
    await none.adb.ensureOwnServer()
    #expect(none.calls == ["server-status"])
    #expect(none.has("server-running"))

    #expect(ADB.serverPath("version: \"37.0.3\"\nexecutable_absolute_path: \"/a/b/adb\"\n") == "/a/b/adb")
}
