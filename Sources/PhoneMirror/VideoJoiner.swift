@preconcurrency import AVFoundation
import CryptoKit

/// Puts the parts of a paused recording together to one video, without encoding anything again.
///
/// scrcpy, which records, has no pause. So a pause ends the file, and going on starts another one. Here the
/// compressed pictures and the sound of all parts are copied one after the other into a new file. The new
/// file is then compared with the parts, picture by picture: only when every one of them arrived
/// unchanged and at the right moment does the caller let go of the parts.
enum VideoJoiner {
    enum Problem: Error, Equatable {
        /// The parts have different sizes or formats: the phone was turned, or another setting was used.
        case differentPictures
        /// A part isn't there any more, or can't be read.
        case unreadable
        case failed(String)
    }

    /// Joins the parts into `target`, which must not exist yet. Throws when anything isn't as it should be;
    /// `target` is then removed again. The parts are never touched.
    static func join(_ parts: [URL], into target: URL) async throws {
        guard parts.count > 1, !FileManager.default.fileExists(atPath: target.path) else { throw Problem.unreadable }
        do {
            let pieces = try await layOut(parts)
            try await export(pieces.composition, to: target)
            try Task.checkCancellation()
            try await compare(pieces.placed, with: target)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error is Problem || error is CancellationError ? error : Problem.failed(error.localizedDescription)
        }
    }

    /// Can macOS play this from start to end? A recording that was cut off (the power went, the disk was full)
    /// has no table of contents, and nothing can play it.
    static func isComplete(_ file: URL) async -> Bool {
        let asset = AVURLAsset(url: file)
        guard (try? await asset.load(.isPlayable)) == true, let length = try? await asset.load(.duration) else { return false }
        return length.seconds > 0
    }

    private struct Placed {
        let asset: AVAsset // a track doesn't keep its file open by itself
        let track: AVAssetTrack
        let kind: AVMediaType
        /// By how much its pictures or sounds move in the joined video.
        let offset: CMTime
    }

    private static func layOut(_ parts: [URL]) async throws -> (composition: AVMutableComposition, placed: [Placed]) {
        let composition = AVMutableComposition()
        var tracks: [AVMediaType: (track: AVMutableCompositionTrack, look: String)] = [:]
        var placed: [Placed] = []
        var end = CMTime.zero
        for part in parts {
            let asset = AVURLAsset(url: part, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let length = try? await asset.load(.duration), length.isNumeric, length > .zero,
                  let video = try? await asset.loadTracks(withMediaType: .video), video.count == 1,
                  let audio = try? await asset.loadTracks(withMediaType: .audio), audio.count <= 1 else { throw Problem.unreadable }
            for track in video + audio {
                let kind = track.mediaType, look = try await look(of: track)
                let range = try await track.load(.timeRange)
                if let known = tracks[kind] {
                    guard known.look == look else { throw Problem.differentPictures }
                } else {
                    guard let made = composition.addMutableTrack(withMediaType: kind, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                        throw Problem.failed("no track")
                    }
                    if kind == .video { made.preferredTransform = try await track.load(.preferredTransform) }
                    tracks[kind] = (made, look)
                }
                // Where this part has nothing (sound that began a little later), AVFoundation leaves a gap.
                try tracks[kind]?.track.insertTimeRange(range, of: track, at: end + range.start)
                placed.append(Placed(asset: asset, track: track, kind: kind, offset: end))
            }
            end = end + length
        }
        return (composition, placed)
    }

    /// What has to be the same for all parts.
    private static func look(of track: AVAssetTrack) async throws -> String {
        guard let format = try await track.load(.formatDescriptions).first else { throw Problem.unreadable }
        let type = CMFormatDescriptionGetMediaSubType(format)
        if track.mediaType == .video {
            let size = CMVideoFormatDescriptionGetDimensions(format)
            return "\(type) \(size.width)x\(size.height) \(try await track.load(.preferredTransform))"
        }
        let sound = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
        return "\(type) \(sound?.mSampleRate ?? 0) \(sound?.mChannelsPerFrame ?? 0)"
    }

    private static func export(_ composition: AVComposition, to target: URL) async throws {
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw Problem.failed("no export")
        }
        if #available(macOS 15, *) { return try await session.export(to: target, as: .mp4) }
        session.outputURL = target
        session.outputFileType = .mp4
        await withTaskCancellationHandler { await session.export() } onCancel: { session.cancelExport() }
        guard session.status == .completed else {
            throw Task.isCancelled ? CancellationError() : Problem.failed(session.error?.localizedDescription ?? "export")
        }
    }

    // MARK: The check

    /// One compressed picture or piece of sound: a fingerprint of its bytes, and when it is due.
    private struct Piece {
        let mark: UInt64
        let time: CMTime
    }

    private static func compare(_ placed: [Placed], with joined: URL) async throws {
        let asset = AVURLAsset(url: joined, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        for kind in [AVMediaType.video, .audio] {
            let parts = placed.filter { $0.kind == kind }
            guard !parts.isEmpty else { continue }
            guard let track = try await asset.loadTracks(withMediaType: kind).first else { throw different }
            var expected: [Piece] = []
            for part in parts { expected += try await pieces(of: part.track, in: part.asset, offset: part.offset) }
            let found = try await pieces(of: track, in: asset, offset: .zero)
            if kind == .video {
                guard expected.map(\.mark) == found.map(\.mark),
                      zip(expected, found).allSatisfy({ abs(($0.time - $1.time).seconds) < 0.02 }) else { throw different }
            } else {
                // Where two parts meet, a piece of sound (20 ms) more or less is normal: a sound decoder needs a
                // little run-up, and the file says what of it is to be heard.
                let change = found.map(\.mark).difference(from: expected.map(\.mark))
                guard change.removals.count <= 3 * parts.count, change.insertions.count <= 4 * parts.count else { throw different }
                let starts = try await track.load(.segments).filter { !$0.isEmpty }.map(\.timeMapping.target.start)
                for part in parts {
                    let due = part.offset + (try await part.track.load(.timeRange)).start
                    guard starts.contains(where: { abs(($0 - due).seconds) < 0.1 }) else { throw different }
                }
            }
        }
    }

    private static let different = Problem.failed("The joined video isn’t the same as its parts.")

    /// Reads the compressed pictures or sounds as they are in the file. Not on one of the few threads Swift has for
    /// tasks: every read waits for AVFoundation, which needs such a thread itself. With all of them waiting here,
    /// none would ever go on.
    private static func pieces(of track: AVAssetTrack, in asset: AVAsset, offset: CMTime) async throws -> [Piece] {
        let stop = Stop()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async {
                    done.resume(with: Result { try read(track, in: asset, offset: offset, until: stop) })
                }
            }
        } onCancel: { stop.isWanted = true }
    }

    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = false
        var isWanted: Bool {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    private static func read(_ track: AVAssetTrack, in asset: AVAsset, offset: CMTime, until stop: Stop) throws -> [Piece] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Problem.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Problem.unreadable }
        var result: [Piece] = []
        while let sample = output.copyNextSampleBuffer() {
            if stop.isWanted { throw CancellationError() }
            let count = CMSampleBufferGetNumSamples(sample)
            guard count > 0, let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            var bytes = Data(count: CMBlockBufferGetDataLength(block))
            guard bytes.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }) == noErr
            else { throw Problem.unreadable }
            var at = 0
            for index in 0..<count {
                var timing = CMSampleTimingInfo()
                CMSampleBufferGetSampleTimingInfo(sample, at: index, timingInfoOut: &timing)
                let end = min(at + CMSampleBufferGetSampleSize(sample, at: index), bytes.count)
                let mark = SHA256.hash(data: bytes[at..<end]).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
                result.append(Piece(mark: mark, time: timing.presentationTimeStamp + offset))
                at = end
            }
        }
        guard reader.status == .completed else { throw reader.error ?? Problem.unreadable }
        return result
    }
}
