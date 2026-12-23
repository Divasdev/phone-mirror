import AVFoundation
import CoreMediaIO
import Foundation
import Security
import SystemExtensions

/// Can this copy of the app have a camera extension? Only when it lies inside the app and both carry the same
/// developer's signature, with Apple's permission to install extensions. Nothing is asked of macOS for this.
enum WebcamBuild {
    static let isPossible = check(Bundle.main.bundleURL)

    static func extensionURL(in app: URL) -> URL {
        app.appendingPathComponent("Contents/Library/SystemExtensions/\(WebcamFormat.extensionID).systemextension")
    }

    static func check(_ app: URL) -> Bool {
        let inside = extensionURL(in: app)
        guard FileManager.default.fileExists(atPath: inside.path), let ours = Signature(app), let theirs = Signature(inside) else { return false }
        return allows(app: ours, camera: theirs)
    }

    static func allows(app: Signature, camera: Signature) -> Bool {
        guard let team = app.team, !team.isEmpty, team == camera.team else { return false } // an ad-hoc signature has no team
        return app.id == WebcamFormat.appID && camera.id == WebcamFormat.extensionID && app.mayInstallExtensions
    }

    struct Signature: Equatable {
        var id: String?, team: String?
        var mayInstallExtensions = false

        init(id: String?, team: String?, mayInstallExtensions: Bool) {
            (self.id, self.team, self.mayInstallExtensions) = (id, team, mayInstallExtensions)
        }

        init?(_ bundle: URL) {
            var code: SecStaticCode?
            var found: CFDictionary?
            guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
                  SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &found) == errSecSuccess,
                  let info = found as? [String: Any] else { return nil }
            id = info[kSecCodeInfoIdentifier as String] as? String
            team = info[kSecCodeInfoTeamIdentifier as String] as? String
            let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
            mayInstallExtensions = entitlements?["com.apple.developer.system-extension.install"] as? Bool ?? false
        }
    }
}

/// Adds the camera extension to this Mac and takes it away again, the official way: macOS asks the person, who
/// allows it in System Settings. Only used by a build that can have one.
@MainActor
final class SystemExtensionInstaller: NSObject, WebcamInstaller, OSSystemExtensionRequestDelegate {
    var onChange: (WebcamSetup) -> Void = { _ in }
    private var looking: OSSystemExtensionRequest?, installing: OSSystemExtensionRequest?, removing: OSSystemExtensionRequest?

    private var isInPlace: Bool { Bundle.main.bundleURL.path.hasPrefix("/Applications/") }

    private func submit(_ request: OSSystemExtensionRequest) -> OSSystemExtensionRequest {
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
        return request
    }

    func look() {
        guard WebcamBuild.isPossible else { return onChange(.unavailable) }
        guard isInPlace else { return onChange(.wrongPlace) }
        guard installing == nil, removing == nil, looking == nil else { return }
        looking = submit(.propertiesRequest(forExtensionWithIdentifier: WebcamFormat.extensionID, queue: .main))
    }

    func install() {
        guard WebcamBuild.isPossible, isInPlace, installing == nil, removing == nil else { return look() }
        onChange(.checking)
        installing = submit(.activationRequest(forExtensionWithIdentifier: WebcamFormat.extensionID, queue: .main))
    }

    func remove() {
        guard WebcamBuild.isPossible, removing == nil else { return }
        onChange(.removing)
        removing = submit(.deactivationRequest(forExtensionWithIdentifier: WebcamFormat.extensionID, queue: .main))
    }

    /// What macOS says about the installed extension, in the window's words. An older one is replaced.
    nonisolated static func setup(_ found: [(version: String, isEnabled: Bool, isWaiting: Bool, isLeaving: Bool)], ours: String) -> (setup: WebcamSetup, needsUpdate: Bool) {
        if let on = found.first(where: { $0.isEnabled && !$0.isLeaving }) { return (.ready, on.version != ours) }
        if found.contains(where: { $0.isWaiting && !$0.isLeaving }) { return (.waitingForApproval, false) }
        // "Leaving" means: gone after the next restart. Until then it can't be added again.
        if found.contains(where: \.isLeaving) { return (.restartNeeded, false) }
        return (.missing, false)
    }

    nonisolated static func words(for error: Error) -> String {
        guard let code = (error as? OSSystemExtensionError)?.code else { return error.localizedDescription }
        switch code {
        case .unsupportedParentBundleLocation: return "Move Phone Mirror to the Applications folder first."
        case .authorizationRequired, .requestCanceled: return "It wasn’t allowed. Only someone who may manage this Mac can add a camera."
        case .forbiddenBySystemPolicy: return "The rules on this Mac don’t allow new cameras. Ask whoever manages it."
        case .codeSignatureInvalid, .validationFailed, .missingEntitlement, .extensionNotFound:
            return "This copy of Phone Mirror is damaged or incomplete. Download it again."
        default: return "macOS couldn’t add the camera (\(code.rawValue)). Restart the Mac and try again."
        }
    }

    // MARK: macOS answers (on the main queue)

    nonisolated func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                             withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction { .replace }

    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        MainActor.assumeIsolated { if request === installing { onChange(.waitingForApproval) } }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        let found = properties.map { (version: $0.bundleVersion, isEnabled: $0.isEnabled, isWaiting: $0.isAwaitingUserApproval, isLeaving: $0.isUninstalling) }
        MainActor.assumeIsolated {
            guard request === looking else { return }
            looking = nil
            let ours = Bundle(url: WebcamBuild.extensionURL(in: Bundle.main.bundleURL))?.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
            let (setup, needsUpdate) = Self.setup(found, ours: ours)
            if needsUpdate { install() } else { onChange(setup) }
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        MainActor.assumeIsolated {
            let wasInstalling = request === installing, wasRemoving = request === removing
            forget(request)
            if result == .willCompleteAfterReboot { return onChange(.restartNeeded) }
            if wasInstalling { onChange(.ready) } else if wasRemoving { onChange(.missing) }
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            let wasLooking = request === looking
            forget(request)
            if (error as? OSSystemExtensionError)?.code == .requestSuperseded { return }
            // "Not found" when only looking means: it isn't installed yet.
            if wasLooking, (error as? OSSystemExtensionError)?.code == .extensionNotFound { return onChange(.missing) }
            onChange(.failed(Self.words(for: error)))
        }
    }

    private func forget(_ request: OSSystemExtensionRequest) {
        if request === looking { looking = nil }
        if request === installing { installing = nil }
        if request === removing { removing = nil }
    }
}

/// Hands pictures to the running extension, through the hidden stream it has for that. Core Media I/O has no
/// other way in: an extension can't be spoken to directly.
final class WebcamFeed: WebcamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var device: CMIODeviceID = 0, stream: CMIOStreamID = 0
    private var queue: CMSimpleQueue?

    func open() async throws {
        // Right after it was allowed, the camera takes a moment to appear.
        for _ in 0..<20 where Self.find() == nil { try await Task.sleep(for: .milliseconds(250)) }
        guard let (device, stream) = Self.find() else {
            throw WebcamProblem(words: "“\(WebcamFormat.name)” isn’t there yet. Quit and open Phone Mirror, then try again.")
        }
        if start(device, stream) { return }
        // Whether macOS wants the camera permission for this isn't written down anywhere, so it is only asked for
        // when it didn't work without.
        if Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil {
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .video) }
            if AVCaptureDevice.authorizationStatus(for: .video) == .authorized, start(device, stream) { return }
        }
        throw WebcamProblem(words: "macOS didn’t let Phone Mirror use its camera. Allow it in System Settings → Privacy & Security → Camera.")
    }

    private func start(_ device: CMIODeviceID, _ stream: CMIOStreamID) -> Bool {
        var made: Unmanaged<CMSimpleQueue>?
        guard CMIOStreamCopyBufferQueue(stream, { _, _, _ in }, nil, &made) == kCMIOHardwareNoError, let queue = made?.takeRetainedValue(),
              CMIODeviceStartStream(device, stream) == kCMIOHardwareNoError else { return false }
        lock.withLock { (self.device, self.stream, self.queue) = (device, stream, queue) }
        return true
    }

    func send(_ picture: CVPixelBuffer) {
        guard let sample = WebcamFormat.sample(picture) else { return }
        lock.withLock {
            // Full: the extension is behind, and the next picture is worth more than this one.
            guard let queue, CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue) else { return }
            let kept = Unmanaged.passRetained(sample)
            if CMSimpleQueueEnqueue(queue, element: kept.toOpaque()) != noErr { kept.release() }
        }
    }

    func close() {
        lock.withLock {
            guard queue != nil else { return }
            queue = nil
            CMIODeviceStopStream(device, stream)
        }
    }

    var viewers: Int? {
        let device = lock.withLock { queue == nil ? 0 : self.device }
        guard device != 0, let text = Self.text(device, WebcamFormat.viewersCode) else { return nil }
        return Int(text)
    }

    // MARK: Core Media I/O's C interface

    /// The extension's device and the stream that takes pictures.
    static func find() -> (CMIODeviceID, CMIOStreamID)? {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        guard let device = numbers(system, UInt32(kCMIOHardwarePropertyDevices))
            .first(where: { text($0, UInt32(kCMIODevicePropertyDeviceUID)) == WebcamFormat.device.uuidString }) else { return nil }
        let streams = numbers(device, UInt32(kCMIODevicePropertyStreams))
        // 0 stands for a stream that goes from the app to the device.
        guard let stream = streams.first(where: { numbers($0, UInt32(kCMIOStreamPropertyDirection)).first == 0 }) else { return nil }
        return (device, stream)
    }

    private static func address(_ selector: UInt32) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: selector, mScope: UInt32(kCMIOObjectPropertyScopeGlobal), mElement: UInt32(kCMIOObjectPropertyElementMain))
    }

    private static func numbers(_ object: CMIOObjectID, _ selector: UInt32) -> [UInt32] {
        var address = address(selector), size: UInt32 = 0
        guard CMIOObjectHasProperty(object, &address), CMIOObjectGetPropertyDataSize(object, &address, 0, nil, &size) == kCMIOHardwareNoError, size >= 4 else { return [] }
        var values = [UInt32](repeating: 0, count: Int(size) / 4), used: UInt32 = 0
        guard CMIOObjectGetPropertyData(object, &address, 0, nil, size, &used, &values) == kCMIOHardwareNoError else { return [] }
        return Array(values.prefix(Int(used) / 4))
    }

    private static func text(_ object: CMIOObjectID, _ selector: UInt32) -> String? {
        var address = address(selector), used: UInt32 = 0
        guard CMIOObjectHasProperty(object, &address) else { return nil }
        var value: Unmanaged<CFString>?
        let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard CMIOObjectGetPropertyData(object, &address, 0, nil, size, &used, &value) == kCMIOHardwareNoError else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
