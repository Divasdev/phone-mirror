import Foundation

/// Quality presets shown as radio choices in the menu.
///
/// The numbers come from measurements on a POCO X4 Pro (Snapdragon 695), mostly over a 2.4 GHz home
/// network (Tools/latency_bench.py; the tables are in README.md):
///  - The picture's size decides how sharp it is, much more than the bitrate does: at the same
///    4 Mbps, 1280 px keeps far more detail than 800 px, for about 8 ms (2026-12-22).
///  - Constant bitrate ("CBR") matters most: in variable-bitrate mode the encoder
///    overshoots (6 Mbps asked → ~9.7 Mbps sent while scrolling) and causes lag spikes.
///  - The 60 fps cap must stay: without it the phone tries ~100 fps, the encoder falls
///    behind and latency jumps by ~130 ms.
enum QualityPreset: String, CaseIterable, Identifiable {
    case auto, lowLatency, smooth, sharp, lowLag, best
    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto:       return "Auto"
        case .lowLatency: return "Low latency (Wi-Fi)"
        case .smooth:     return "Smooth (Wi-Fi)"
        case .sharp:      return "Sharp (fast Wi-Fi)"
        case .lowLag:     return "Data saver"   // stored as "lowLag" for older settings
        case .best:       return "Best (USB)"
        }
    }
}

/// Everything needed to launch scrcpy for one mirroring session.
struct StreamSettings {
    /// Shown in the menu while mirroring, e.g. "Low latency (Wi-Fi)".
    var label: String
    /// Plain scrcpy options for this preset.
    var arguments: [String]
    /// Encoder hints (`--video-codec-options`). Dropped automatically if the phone's
    /// encoder rejects them.
    var codecOptions: String?
    /// Ask for the phone's hardware H.264 encoder by name (if one was detected).
    var wantsHardwareEncoder = false

    /// Constant bitrate: steady network traffic instead of bursts.
    static let cbr = "bitrate-mode:int=2"
    /// CBR + Android's standard real-time hints. The hints made no measurable difference on
    /// the Snapdragon 695 (its encoder already outputs each frame immediately) but they are
    /// the documented way to ask other phones for low latency. latency=1 means "hold at most
    /// one frame", the smallest meaningful value.
    static let lowLatencyOptions = "bitrate-mode:int=2,priority:int=0,latency:int=1"

    /// For the cable. The size is always given: many phones can't encode their full screen (this one
    /// stops at 1920x1088), and scrcpy's own way out of that is a picture of only 488x1088. 1920 px is
    /// also more than a mirror window is high on a MacBook's screen.
    /// 60 fps: the phone's screen runs faster than that, and feeding its encoder ~100 fps made it fall
    /// behind by ~130 ms when measured; the Mac can't show more than 60 anyway.
    static let best = StreamSettings(label: "Best (USB)",
                                     arguments: ["--max-size=1920", "--video-bit-rate=16M", "--max-fps=60"])

    /// A Wi-Fi picture: H.264 from the hardware encoder at a constant bitrate.
    private static func wifi(_ label: String, size: Int, bitRate: String) -> StreamSettings {
        StreamSettings(label: label,
                       arguments: ["--video-codec=h264", "--max-size=\(size)",
                                   "--video-bit-rate=\(bitRate)", "--max-fps=60"],
                       codecOptions: lowLatencyOptions,
                       wantsHardwareEncoder: true)
    }

    static let lowLatency = wifi("Low latency (Wi-Fi)", size: 800, bitRate: "4M")
    static let smooth = wifi("Smooth (Wi-Fi)", size: 1280, bitRate: "4M")
    static let sharp = wifi("Sharp (fast Wi-Fi)", size: 1600, bitRate: "8M")
    /// Only chosen by Auto.
    static let weak = wifi("weak Wi-Fi", size: 1024, bitRate: "2M")

    static let dataSaver = StreamSettings(label: "Data saver",
                                          arguments: ["--max-size=1024", "--video-bit-rate=2M", "--max-fps=30"],
                                          codecOptions: cbr)

    /// What "Auto" picks for this connection. `quality` is nil when it couldn't be measured.
    static func auto(usb: Bool, quality: ConnectionQuality?) -> StreamSettings {
        var settings: StreamSettings
        if usb { settings = .best }
        else if quality?.rating == .poor { settings = .weak }
        else if quality?.isFastWiFi == true { settings = .sharp }
        else { settings = .smooth }
        settings.label = "Auto → " + settings.label
        return settings
    }

    /// The final scrcpy arguments for this preset.
    /// - Parameters:
    ///   - hardwareEncoder: detected encoder name, used only if the preset wants it.
    ///   - safeMode: true after the phone rejected our encoder options: use plain settings.
    func scrcpyArguments(hardwareEncoder: String?, safeMode: Bool) -> [String] {
        var result = arguments
        if !safeMode {
            if let codecOptions { result.append("--video-codec-options=\(codecOptions)") }
            if wantsHardwareEncoder, let hardwareEncoder, Validation.isSafeEncoderName(hardwareEncoder) {
                result.append("--video-encoder=\(hardwareEncoder)")
            }
        }
        return result
    }

    /// True if this launch includes anything the phone's encoder could reject.
    func usesEncoderTweaks(hardwareEncoder: String?) -> Bool {
        codecOptions != nil || (wantsHardwareEncoder && hardwareEncoder != nil)
    }
}

/// The on/off choices from the menu, turned into scrcpy options.
struct MirrorOptions: Equatable {
    /// What every mirror is started with, whatever the preset.
    ///  - `-s <serial>` picks exactly one phone.
    ///  - `--window-title=Phone Mirror` names the window.
    ///  - `--no-terminal-title` stops scrcpy from writing terminal-title codes into its log (the
    ///    log is read live for the FPS line).
    ///  - `--force-adb-forward` makes the Mac connect to the phone instead of the other way round.
    ///    Measured on 2026-10-13 (POCO X4 Pro, scrcpy 5.0): scrcpy's default direction failed with
    ///    "Server connection failed" in 7 of 10 starts over the cable while wireless debugging was
    ///    also on (the state right after "Go Wireless", before the cable is unplugged). With this
    ///    option every start worked: cable, Wi-Fi, and both together.
    ///  - `--no-clipboard-autosync` stops scrcpy from copying the clipboard back and forth all the time, in
    ///    both directions, without anybody having asked for it: passwords, too. Syncing is a switch now
    ///    (SmartClipboard.swift). Command-C and Command-V inside the mirror work without it (read in
    ///    scrcpy 5.0.1's input_manager.c); what no longer comes by itself is a text copied with the phone's own menu.
    static func basics(serial: String) -> [String] {
        connection(serial: serial) + ["--window-title=Phone Mirror"]
    }

    /// The same, without a window title: for the extra windows, which have their own.
    ///  - `--shortcut-mod=lsuper,rsuper` leaves scrcpy's own shortcuts to the ⌘ keys. Without it the left ⌥ is one
    ///    of them too, and scrcpy drops every character typed with it: @ [ ] { } | on a German or French keyboard.
    static func connection(serial: String) -> [String] {
        ["-s", serial, "--no-terminal-title", "--force-adb-forward", "--no-clipboard-autosync", "--shortcut-mod=lsuper,rsuper"]
    }

    var stayAwake = true
    var realKeyboard = false
    /// Pass on game controllers that are connected to the Mac (the phone sees them as its own).
    var gamepad = false
    var audio = false
    var showFPS = false
    var overWiFi = false
    /// The mirror window stays above other windows.
    var alwaysOnTop = false
    /// Record the mirror into this file (an .mp4 the app named, in the Movies folder).
    var recordTo: String?
    /// Open this app on the phone when the mirror starts (a checked package name).
    var startApp: String?

    var arguments: [String] {
        var result: [String] = []
        if stayAwake    { result.append("--stay-awake") } // only has an effect while charging
        if realKeyboard { result.append("--keyboard=uhid") }
        if gamepad      { result.append("--gamepad=uhid") }
        if !audio       { result.append("--no-audio") }
        if showFPS      { result.append("--print-fps") }
        // Over Wi-Fi, don't send a message to the phone for every small mouse movement
        // above the window: it only competes with the video for air time. Clicks, drags
        // and scrolling still work as before.
        if overWiFi     { result.append("--no-mouse-hover") }
        if alwaysOnTop  { result.append("--always-on-top") }
        // One argument each, never through a shell: a space in the path is just a space.
        if let recordTo, recordTo.hasPrefix("/"), recordTo.hasSuffix(".mp4") { result.append("--record=\(recordTo)") }
        if let startApp, Validation.isSafePackageName(startApp) { result.append("--start-app=\(startApp)") }
        return result
    }
}

/// One app on the phone, from `scrcpy --list-apps`.
struct PhoneApp: Equatable, Identifiable {
    let name: String      // what the phone's home screen calls it, e.g. "WhatsApp"
    let package: String   // e.g. "com.whatsapp" (checked)
    /// Came with the phone (Camera, Settings, …) rather than installed by the person.
    let builtIn: Bool
    var id: String { package }
}

/// Reading scrcpy's output.
enum ScrcpyOutput {

    /// Finds the first *hardware* H.264 encoder in `scrcpy --list-encoders` output, e.g.
    ///   --video-codec=h264 --video-encoder=c2.qti.avc.encoder   (hw) [vendor]
    /// Software encoders are marked "(sw)" and aliases "(alias for …)"; both are skipped.
    static func hardwareH264Encoder(in text: String) -> String? {
        for line in text.split(separator: "\n") {
            guard line.contains("--video-codec=h264"), line.contains("(hw)"),
                  !line.contains("(alias"),
                  let range = line.range(of: "--video-encoder=") else { continue }
            let name = String(line[range.upperBound...].prefix { !$0.isWhitespace })
            if Validation.isSafeEncoderName(name) { return name }
        }
        return nil
    }

    /// scrcpy's FPS counter prints lines like "INFO: 60 fps" or
    /// "INFO: 57 fps (+3 frames skipped)". Returns (fps, skipped) or nil.
    static func fps(in line: String) -> (fps: Int, skipped: Int)? {
        guard let marker = line.range(of: " fps") else { return nil }
        let digits = line[..<marker.lowerBound].reversed().prefix { $0.isNumber }
        guard !digits.isEmpty, let fps = Int(String(digits.reversed())) else { return nil }

        var skipped = 0
        if let open = line.range(of: "(+"),
           let close = line.range(of: " frames skipped", range: open.upperBound..<line.endIndex) {
            skipped = Int(line[open.upperBound..<close.lowerBound]) ?? 0
        }
        return (fps, skipped)
    }

    /// Reads the list that `scrcpy --list-apps` prints:
    ///   [server] INFO: List of apps:
    ///    * Camera                         com.android.camera
    ///    - WhatsApp                       com.whatsapp
    ///    - A name of thirty letters or more
    ///                                     com.example.longname
    /// "*" marks apps that came with the phone. A name of 30 or more characters puts the package
    /// on the next line. Sorted by name, apps the person installed first.
    static func apps(in text: String) -> [PhoneApp] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
        guard let start = lines.firstIndex(where: { $0.contains("List of apps:") }) else { return [] }

        var apps: [PhoneApp] = []
        var waiting: (name: String, builtIn: Bool)? // a long name whose package is on the next line
        for line in lines[(start + 1)...] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix(" * ") || line.hasPrefix(" - ") {
                let builtIn = line.hasPrefix(" * ")
                let rest = String(line.dropFirst(3))
                // Short names: the name, at least two spaces, the package at the end of the line.
                if let gap = rest.range(of: "  ", options: .backwards) {
                    let package = rest[gap.upperBound...].trimmingCharacters(in: .whitespaces)
                    let name = rest[..<gap.lowerBound].trimmingCharacters(in: .whitespaces)
                    if Validation.isSafePackageName(package), !name.isEmpty {
                        apps.append(PhoneApp(name: name, package: package, builtIn: builtIn))
                        waiting = nil
                        continue
                    }
                }
                waiting = (rest.trimmingCharacters(in: .whitespaces), builtIn)
            } else if let pending = waiting, line.hasPrefix("   "), Validation.isSafePackageName(trimmed) {
                apps.append(PhoneApp(name: pending.name.isEmpty ? trimmed : pending.name,
                                     package: trimmed, builtIn: pending.builtIn))
                waiting = nil
            } else if !trimmed.isEmpty {
                break // the list has ended (scrcpy's next log line)
            }
        }
        var seen = Set<String>()
        return apps
            .filter { seen.insert($0.package).inserted }
            .sorted { ($0.builtIn ? 1 : 0, $0.name.lowercased()) < ($1.builtIn ? 1 : 0, $1.name.lowercased()) }
    }

    /// The phone shows its picture but refuses every click and key. scrcpy only writes this down and carries on.
    static func saysControlIsBlocked(_ line: String) -> Bool { line.contains("INJECT_EVENTS permission") }

    /// Did the connection to the phone break? Mostly scrcpy ends with code 2 then. But when it breaks in the middle
    /// of a picture (on Wi-Fi that is likely while something moves), scrcpy calls that a "Demuxer error" and ends with 1,
    /// and when it was just sending a click or a key, macOS ends it with the signal for a broken pipe.
    static func lostConnection(exitCode: Int32, output: String) -> Bool {
        switch exitCode {
        case 2, SIGPIPE: return true
        // The same words can mean that the video couldn't be used or saved. Then nothing was lost.
        case 1: return output.contains("Demuxer error") && !["configuration error on the device", "unsupported codec", "could not send video packet",
                                                             "could not receive video frame", "Recording failed to"].contains { output.contains($0) }
        default: return false
        }
    }

    /// Does this output look like the phone's video encoder refused our settings?
    static func looksLikeEncoderError(_ text: String) -> Bool {
        let markers = ["Could not create video encoder", "Could not create default video encoder",
                       "Capture/encoding error", "MediaCodec", "IllegalArgumentException",
                       "IllegalStateException", "CodecException"]
        return markers.contains { text.contains($0) }
    }
}
