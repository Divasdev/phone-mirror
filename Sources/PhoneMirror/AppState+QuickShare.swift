import AppKit

enum ShareVisibility: String, CaseIterable, Identifiable {
    case off = "Off"
    case tenMinutes = "10 minutes"
    case hour = "1 hour"
    case session = "Until quit"
    case always = "Always"

    var id: Self { self }
    func deadline(from now: Date) -> Date? {
        switch self {
        case .tenMinutes: return now.addingTimeInterval(600)
        case .hour: return now.addingTimeInterval(3600)
        default: return nil
        }
    }
}

/// "Receive with Quick Share": the switch in the menu, and what happens when a phone sends
/// something. The listening itself is in QuickShareReceiver.swift.
extension AppState {

    /// Hooks the receiver up to the menu and the cards. Called once at launch.
    func connectQuickShare() {
        quickShare.onStatus = { status in
            MainActor.assumeIsolated { AppState.shared.quickShareStatus = status }
        }
        quickShare.onRequest = { share in
            MainActor.assumeIsolated {
                let receiver = AppState.shared.quickShare
                QuickSharePrompts.shared.ask(share,
                                             answer: { receiver.answer(share.id, accept: $0) },
                                             stop: { receiver.stopTransfer(share.id) })
            }
        }
        QuickSharePrompts.shared.onWorked = { AppState.shared.somethingWorked() }
        quickShare.onProgress = { id, bytes in
            MainActor.assumeIsolated { QuickSharePrompts.shared.progress(id, bytes: bytes) }
        }
        quickShare.onFinished = { id, result in
            MainActor.assumeIsolated {
                QuickSharePrompts.shared.finished(id, result)
                switch result {
                case .saved, .text, .link: AppState.shared.usage.record(.quickShareReceived)
                default: break
                }
            }
        }
    }

    /// Starts or stops listening so that it matches the switch.
    func applyQuickShare() {
        guard visibility != .off else { return quickShare.stop() }
        guard let options = shareOptions() else {
            quickShareStatus = .failed("the Downloads folder wasn’t found")
            return
        }
        quickShare.start(options)
    }

    /// The line under the switch (nil while it is off).
    var quickShareLine: String? {
        switch quickShareStatus {
        case .off:
            return visibility != .off ? "Quick Share: starting…" : nil
        case .starting:
            return "Quick Share: starting…"
        case .on(let name):
            return "Visible on this Wi-Fi as “\(name)”"
        case .failed(let reason):
            return "Quick Share isn’t working. \(reason)"
        }
    }
}
