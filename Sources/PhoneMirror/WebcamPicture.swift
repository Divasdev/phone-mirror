import CoreVideo
import VideoToolbox

/// Turns, flips and fits pictures, on the graphics chip. Not for several threads at once.
/// This file is compiled into the app and its camera extension.
final class WebcamPicture {
    struct Look: Equatable {
        /// Degrees clockwise: 0, 90, 180 or 270.
        var angle = 0
        /// Left and right swapped, after turning.
        var mirrored = false
        /// Fill the whole frame and cut off what stands out. Off: everything is visible, with black beside it.
        var fills = true
    }

    private var rotation: VTPixelRotationSession?
    /// One for each way of fitting: a session that has worked keeps its first way, whatever it is told later.
    private var transfers: [Bool: VTPixelTransferSession] = [:]
    private var pools: [String: CVPixelBufferPool] = [:]

    deinit {
        if let rotation { VTPixelRotationSessionInvalidate(rotation) }
        transfers.values.forEach { VTPixelTransferSessionInvalidate($0) }
    }

    /// nil when the graphics chip refused; the next picture may work again.
    func convert(_ picture: CVPixelBuffer, _ look: Look, to size: CGSize) -> CVPixelBuffer? {
        var picture = picture
        if look.angle % 360 != 0 || look.mirrored {
            guard let turned = turn(picture, look) else { return nil }
            picture = turned
        }
        if CVPixelBufferGetWidth(picture) == Int(size.width), CVPixelBufferGetHeight(picture) == Int(size.height),
           CVPixelBufferGetPixelFormatType(picture) == WebcamFormat.pixels { return picture }
        guard let transfer = transfer(fills: look.fills), let result = buffer(Int(size.width), Int(size.height)) else { return nil }
        return VTPixelTransferSessionTransferImage(transfer, from: picture, to: result) == noErr ? result : nil
    }

    private func transfer(fills: Bool) -> VTPixelTransferSession? {
        if let ready = transfers[fills] { return ready }
        var made: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &made)
        if let made { VTSessionSetProperty(made, key: kVTPixelTransferPropertyKey_ScalingMode, value: fills ? kVTScalingMode_Trim : kVTScalingMode_Letterbox) }
        transfers[fills] = made
        return made
    }

    private func turn(_ picture: CVPixelBuffer, _ look: Look) -> CVPixelBuffer? {
        if rotation == nil { VTPixelRotationSessionCreate(nil, &rotation) }
        let sideways = look.angle % 180 != 0
        let width = CVPixelBufferGetWidth(picture), height = CVPixelBufferGetHeight(picture)
        guard let rotation, let result = buffer(sideways ? height : width, sideways ? width : height) else { return nil }
        let turn = [90: kVTRotation_CW90, 180: kVTRotation_180, 270: kVTRotation_CCW90][look.angle % 360] ?? kVTRotation_0
        VTSessionSetProperty(rotation, key: kVTPixelRotationPropertyKey_Rotation, value: turn)
        VTSessionSetProperty(rotation, key: kVTPixelRotationPropertyKey_FlipHorizontalOrientation, value: look.mirrored ? kCFBooleanTrue : kCFBooleanFalse)
        return VTPixelRotationSessionRotateImage(rotation, picture, result) == noErr ? result : nil
    }

    private func buffer(_ width: Int, _ height: Int) -> CVPixelBuffer? {
        let key = "\(width)x\(height)"
        if pools[key] == nil {
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: WebcamFormat.pixels, kCVPixelBufferWidthKey: width,
                                               kCVPixelBufferHeightKey: height, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &pool)
            pools[key] = pool
        }
        var result: CVPixelBuffer?
        if let pool = pools[key] { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &result) }
        return result
    }
}
