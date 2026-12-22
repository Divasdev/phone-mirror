import CryptoKit
import SwiftUI

/// More than one phone: choosing which one to use, and settings that each phone keeps for itself.
///
/// Settings are kept per phone model. Its name is never written down: the key is a hash of the model
/// with a random number from this Mac, which is enough to recognise the phone again and nothing else.
/// (The model, not the serial number, so that a phone has the same settings by cable and over Wi-Fi.)
struct PhoneProfiles {
    struct Profile: Equatable {
        var preset: QualityPreset
        var audio, pocketMode, alwaysOnTop: Bool
    }

    static let key = "phoneProfiles", saltKey = "phoneProfileSalt"
    static let most = 12
    let defaults: UserDefaults

    func id(for model: String) -> String {
        let salt: String
        if let saved = defaults.string(forKey: Self.saltKey) { salt = saved } else {
            salt = UUID().uuidString
            defaults.set(salt, forKey: Self.saltKey)
        }
        return SHA256.hash(data: Data((salt + model).utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    subscript(model: String) -> Profile? {
        guard let saved = (defaults.dictionary(forKey: Self.key) as? [String: [String: String]])?[id(for: model)],
              let preset = saved["preset"].flatMap(QualityPreset.init(rawValue:)) else { return nil }
        return Profile(preset: preset, audio: saved["audio"] == "1", pocketMode: saved["pocket"] == "1",
                       alwaysOnTop: saved["top"] == "1")
    }

    func save(_ profile: Profile, for model: String) {
        var all = defaults.dictionary(forKey: Self.key) as? [String: [String: String]] ?? [:]
        let id = id(for: model)
        if all[id] == nil, all.count >= Self.most, let any = all.keys.sorted().first { all[any] = nil }
        all[id] = ["preset": profile.preset.rawValue, "audio": profile.audio ? "1" : "0",
                   "pocket": profile.pocketMode ? "1" : "0", "top": profile.alwaysOnTop ? "1" : "0"]
        defaults.set(all, forKey: Self.key)
    }
}

extension AppState {
    var readyPhones: [Device] { devices.filter(\.isReady) }
    /// Not in the middle of something that belongs to one phone.
    var canChoosePhone: Bool { !isMirroring && !isBusy && reconnecting == nil }

    func choosePhone(_ phone: Device) {
        guard canChoosePhone, phone.isReady else { return }
        chosenSerial = phone.serial
        quality = nil
        battery = nil
        usePhoneSettings()
        checkQualityIfNeeded()
        Task { await readBatteryIfNeeded() }
    }

    /// When another phone becomes the current one, bring back the settings it was last used with.
    /// Never during a mirror: that would restart it.
    func usePhoneSettings() {
        guard !isMirroring, !recordingActive, let model = currentPhone?.model, model != settingsModel else { return }
        settingsModel = model
        guard let profile = PhoneProfiles(defaults: defaults)[model], profile != currentProfile else { return }
        applyingProfile = true
        defer { applyingProfile = false }
        preset = profile.preset
        audio = profile.audio
        pocketMode = profile.pocketMode
        alwaysOnTop = profile.alwaysOnTop
    }

    var currentProfile: PhoneProfiles.Profile {
        .init(preset: preset, audio: audio, pocketMode: pocketMode, alwaysOnTop: alwaysOnTop)
    }

    /// Called whenever one of those four settings changes.
    func rememberPhoneSettings() {
        guard !applyingProfile, let model = settingsModel else { return }
        PhoneProfiles(defaults: defaults).save(currentProfile, for: model)
    }
}

/// One pill per connected phone, shown only when there is something to choose.
struct PhonePicker: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        if state.readyPhones.count > 1 {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(state.readyPhones, id: \.serial) { phone in pill(phone) }
                }
            }
            .scrollIndicators(.never)
            .disabled(!state.canChoosePhone)
            .help(state.canChoosePhone ? "Choose the phone to use" : "Stop mirroring to use another phone")
            .padding(.bottom, 12)
        }
    }

    private func pill(_ phone: Device) -> some View {
        let selected = state.currentPhone?.serial == phone.serial
        let link = phone.connection == .usb ? "USB" : state.isHotspot(phone) ? "Hotspot" : "Wi-Fi"
        return Button { state.choosePhone(phone) } label: {
            HStack(spacing: 5) {
                Image(systemName: phone.connection == .usb ? "cable.connector" : "wifi").font(.system(size: 10, weight: .semibold))
                Text(phone.model ?? "Phone").lineLimit(1).frame(maxWidth: 120)
                    .fixedSize(horizontal: true, vertical: false)
                Text(link).foregroundStyle(selected ? .white.opacity(0.8) : .secondary)
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(selected ? .white : .primary)
            .padding(.horizontal, 10).frame(height: 26)
            .background(selected ? AnyShapeStyle(Color(red: 0.015, green: 0.42, blue: 0.93)) : AnyShapeStyle(.primary.opacity(0.09)),
                        in: Capsule())
            .contentShape(Capsule())
        }
        .accessibilityLabel("\(phone.model ?? "Phone"), \(link)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
