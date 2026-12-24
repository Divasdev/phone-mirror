import Foundation
import Testing
@testable import PhoneMirror

/// Every mix of presets and switches a person can choose has to get past the scrcpy inside the app: it refuses some
/// options next to each other, and then no window opens at all. `--version` makes it read and check all options and
/// stop there, without looking for a phone (needs ./release.sh).
@Test(.timeLimit(.minutes(3))) func theBuiltInScrcpyAcceptsEveryMixOfOptions() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let scrcpy = root.appendingPathComponent("Vendor/engine/scrcpy")
    guard FileManager.default.isExecutableFile(atPath: scrcpy.path) else { return }

    var mixes: [[String]] = []
    let presets: [StreamSettings] = [.best, .lowLatency, .smooth, .sharp, .weak, .dataSaver]
    for preset in presets {
        for (encoder, safe) in [(nil, false), ("c2.qti.avc.encoder", false), ("OMX.Exynos.AVC.Encoder", false), (nil, true)] as [(String?, Bool)] {
            mixes.append(MirrorOptions.basics(serial: "192.168.1.50:5555") + preset.scrcpyArguments(hardwareEncoder: encoder, safeMode: safe))
        }
    }
    for bits in 0..<256 {
        func on(_ bit: Int) -> Bool { bits & (1 << bit) != 0 }
        let options = MirrorOptions(stayAwake: on(7), realKeyboard: on(0), gamepad: on(1), audio: on(2), showFPS: on(7), overWiFi: on(3),
                                    alwaysOnTop: on(4), recordTo: on(5) ? "/tmp/Phone Recording.mp4" : nil, startApp: on(6) ? "com.example.chat" : nil)
        mixes.append(MirrorOptions.basics(serial: "adb-X (2)._adb-tls-connect._tcp") + StreamSettings.smooth.scrcpyArguments(hardwareEncoder: nil, safeMode: false) + options.arguments)
    }
    let app = PhoneApp(name: "Chat", package: "com.example.chat", builtIn: false)
    for bits in 0..<32 {
        func on(_ bit: Int) -> Bool { bits & (1 << bit) != 0 }
        mixes.append(MirrorOptions.connection(serial: "X") + [PhoneWindowOptions.title(app.name)]
            + PhoneWindowOptions.app(app, shape: bits % 2 == 0 ? .phone : .tablet, realKeyboard: on(0), gamepad: on(1), audio: on(2), overWiFi: on(3), alwaysOnTop: on(4)))
        mixes.append(MirrorOptions.connection(serial: "X") + [PhoneWindowOptions.title("Camera")]
            + CameraShot(facing: on(0) ? .front : .back, recordTo: on(1) ? URL(fileURLWithPath: "/a.mp4") : nil, rate: on(2) ? 60 : nil,
                         position: on(3) ? .upright : .sideways, mirrored: on(4)).arguments(alwaysOnTop: on(2)))
    }
    for mix in Set(mixes) {
        let result = await ProcessRunner.run(scrcpy, mix + ["--version"], environment: [:], timeout: 30)
        #expect(result.succeeded && result.stdout.hasPrefix("scrcpy "), "\(mix.joined(separator: " ")): \(result.combinedOutput)")
    }
    // The check itself works: a mix that scrcpy doesn't allow is noticed.
    #expect(await !ProcessRunner.run(scrcpy, ["--no-control", "--stay-awake", "--version"], environment: [:]).succeeded)
}
