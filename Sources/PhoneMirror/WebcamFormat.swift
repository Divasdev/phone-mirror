import CoreMedia
import CoreVideo
import Foundation

/// What the app and its camera extension have to agree on. This file is compiled into both
/// (Scripts/build_camera_extension.sh).
enum WebcamFormat {
    /// Only the app itself may hand pictures to the extension.
    static let appID = "in.phonemirror.app"
    /// Has to start with the app's own ID.
    static let extensionID = "in.phonemirror.app.camera"
    /// What Zoom, FaceTime and the others show in their list of cameras.
    static let name = "Phone Mirror Camera"

    // Made up once for this app, and never changed: apps remember a camera by them.
    static let device = UUID(uuidString: "6E0C1B52-6C0E-4B59-9B7E-3D1C5E7A9F21")!
    static let source = UUID(uuidString: "A3B6F1D4-2F0A-4C35-8E64-71D90B5C2E12")!
    static let sink = UUID(uuidString: "C94E27AB-58D3-4F7C-A1B0-0E6F3A8D4B77")!

    static let sizes = [CGSize(width: 1280, height: 720), CGSize(width: 1920, height: 1080)]
    static let rates = [30, 60]
    /// How the phone's pictures come out of the decoder, so nothing has to be converted on the way.
    static let pixels = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange

    /// How many apps are using the camera, as the extension tells it (a text with a number). The name is Core
    /// Media I/O's way of writing "the property 'view', global, element 0".
    static let viewers = "4cc_view_glob_0000"
    static let viewersCode: UInt32 = 0x7669_6577 // "view"

    static func description(_ size: CGSize) -> CMFormatDescription? {
        var description: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: pixels, width: Int32(size.width), height: Int32(size.height), extensions: nil,
                                       formatDescriptionOut: &description)
        return description
    }

    /// A picture with the time it is shown at: now.
    static func sample(_ picture: CVPixelBuffer, at time: CMTime = CMClockGetTime(CMClockGetHostTimeClock()), rate: Int = 30) -> CMSampleBuffer? {
        var description: CMFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: picture, formatDescriptionOut: &description)
        guard let description else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(rate)), presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: picture, formatDescription: description, sampleTiming: &timing, sampleBufferOut: &sample)
        return sample
    }
}
