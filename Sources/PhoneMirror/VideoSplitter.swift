@preconcurrency import AVFoundation

/// A phone that was turned while it was being recorded.
///
/// scrcpy then goes on in the same file with another picture size, and writes the new size only in front of the next
/// picture (recorder.c and packet_merger.c in 5.0.1). Apple's players don't look there: from the turn on the picture
/// stands still until the phone is turned back. So such a file becomes one video for each way the phone was held.
/// Nothing is encoded again; the pictures and the sound are only copied.
enum VideoSplitter {
    /// The videos in place of `file`, in their order: the first one under its name, the others beside it. Only `file` itself
    /// when the phone wasn't turned, or when anything isn't as it should be: then it stays untouched.
    /// - scratch: a hidden name in the same folder that isn't in use. Unfinished videos have names that begin like it.
    static func separate(_ file: URL, scratch: URL) async -> [URL] {
        guard let made = try? await split(file, scratch: scratch), made.count > 1 else { return [file] }
        let folder = file.deletingLastPathComponent(), name = file.deletingPathExtension().lastPathComponent
        var placed = [file], number = 2
        do {
            for piece in made.dropFirst() {
                var place = folder.appendingPathComponent("\(name) (\(number)).mp4")
                while FileManager.default.fileExists(atPath: place.path) {
                    number += 1
                    place = folder.appendingPathComponent("\(name) (\(number)).mp4")
                }
                try FileManager.default.moveItem(at: piece, to: place)
                placed.append(place)
            }
            _ = try FileManager.default.replaceItemAt(file, withItemAt: made[0]) // last: until here nothing is lost
            return placed
        } catch {
            for piece in made + placed.dropFirst() { try? FileManager.default.removeItem(at: piece) }
            return [file]
        }
    }

    /// From one turn to the next.
    private struct Stretch {
        let sets: [Data]
        let range: CMTimeRange
    }

    private static func split(_ file: URL, scratch: URL) async throws -> [URL] {
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let video = try await asset.loadTracks(withMediaType: .video).first,
              let format = try await video.load(.formatDescriptions).first, CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_H264 else { return [] }
        let audio = try await asset.loadTracks(withMediaType: .audio).first, length = try await asset.load(.duration)
        let stretches = try stretches(of: video, format, until: length, in: file)
        guard stretches.count > 1 else { return [] }

        let base = scratch.deletingPathExtension().path
        var made: [URL] = [], count = 0
        do {
            for (index, stretch) in stretches.enumerated() {
                let target = URL(fileURLWithPath: "\(base)-\(index + 1).mp4")
                made.append(target)
                let look = try index == 0 ? format : self.format(stretch.sets)
                let written = try await VideoJoiner.inBackground { stop in
                    try write(stretch, look, video, audio, of: asset, to: target, until: stop)
                }
                // Every picture must have arrived unchanged before the long file may go.
                let copy = AVURLAsset(url: target)
                guard let track = try await copy.loadTracks(withMediaType: .video).first,
                      try await VideoJoiner.pieces(of: track, in: copy, offset: .zero).map(\.mark) == written,
                      await VideoJoiner.isComplete(target) else { throw VideoJoiner.Problem.failed("split") }
                count += written.count
            }
            guard try await VideoJoiner.pieces(of: video, in: asset, offset: .zero).count == count else { throw VideoJoiner.Problem.failed("split") }
            return made
        } catch {
            for file in made { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }

    // MARK: Finding the turns

    /// Looks at the start of every whole picture (one every ten seconds, and one after each turn), so this takes a moment
    /// even for a long video.
    private static func stretches(of track: AVAssetTrack, _ format: CMFormatDescription, until end: CMTime, in file: URL) throws -> [Stretch] {
        guard track.canProvideSampleCursors, let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder() else { return [] }
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        var found: [(sets: [Data], start: CMTime)] = [(parameterSets(format), .zero)]
        repeat {
            guard cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue else { continue }
            let place = cursor.currentSampleStorageRange
            try reader.seek(toOffset: UInt64(max(0, place.offset)))
            let sets = front(try reader.read(upToCount: Int(min(place.length, 8192))) ?? Data()).sets
            if !sets.isEmpty, sets != found.last!.sets { found.append((sets, cursor.presentationTimeStamp)) }
        } while cursor.stepInDecodeOrder(byCount: 1) == 1
        return found.indices.map { index in
            Stretch(sets: found[index].sets, range: CMTimeRange(start: found[index].start, end: index + 1 < found.count ? found[index + 1].start : end))
        }.filter { $0.range.duration > .zero }
    }

    private static func parameterSets(_ format: CMFormatDescription) -> [Data] {
        var count = 0
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                                                           parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
        return (0..<count).compactMap { index in
            var bytes: UnsafePointer<UInt8>?, size = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &bytes, parameterSetSizeOut: &size,
                                                               parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
            return bytes.map { Data(bytes: $0, count: size) }
        }
    }

    private static func format(_ sets: [Data]) throws -> CMFormatDescription {
        var made: CMFormatDescription?
        let all = sets.map { [UInt8]($0) }, joined = all.flatMap { $0 }
        joined.withUnsafeBufferPointer { bytes in
            var at = bytes.baseAddress!, pointers: [UnsafePointer<UInt8>] = []
            for set in all { pointers.append(at); at += set.count }
            CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: all.count, parameterSetPointers: pointers,
                                                                parameterSetSizes: all.map(\.count), nalUnitHeaderLength: 4, formatDescriptionOut: &made)
        }
        guard let made else { throw VideoJoiner.Problem.unreadable }
        return made
    }

    /// The sizes (H.264's parameter sets, kinds 7 and 8) in front of a picture, and where they lie. In an mp4 file each
    /// unit has its length before it, in four bytes.
    static func front(_ picture: Data) -> (sets: [Data], places: [Range<Int>]) {
        let bytes = [UInt8](picture)
        var sets: [Data] = [], places: [Range<Int>] = [], at = 0
        while at + 5 <= bytes.count {
            let length = bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }, end = at + 4 + length, kind = bytes[at + 4] & 31
            guard length > 0, end <= bytes.count, !(1...5).contains(kind) else { break } // the picture itself begins
            if kind == 7 || kind == 8 {
                sets.append(Data(bytes[at + 4..<end]))
                places.append(at..<end)
            }
            at = end
        }
        return (sets, places)
    }

    // MARK: Writing

    private final class Lane {
        let output: AVAssetReaderTrackOutput, input: AVAssetWriterInput
        var next: CMSampleBuffer?
        init(_ track: AVAssetTrack, _ hint: CMFormatDescription?) {
            output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: hint)
            input.expectsMediaDataInRealTime = false
        }
        var time: CMTime { next.map(CMSampleBufferGetPresentationTimeStamp) ?? .positiveInfinity }
    }

    /// Copies one stretch into a file of its own and returns the marks of its pictures.
    private static func write(_ stretch: Stretch, _ look: CMFormatDescription, _ video: AVAssetTrack, _ audio: AVAssetTrack?, of asset: AVAsset,
                              to target: URL, until stop: VideoJoiner.Stop) throws -> [UInt64] {
        let reader = try AVAssetReader(asset: asset), writer = try AVAssetWriter(outputURL: target, fileType: .mp4)
        reader.timeRange = stretch.range
        let pictures = Lane(video, look), lanes = [pictures] + (audio.map { [Lane($0, ($0.formatDescriptions as! [CMFormatDescription]).first)] } ?? [])
        for lane in lanes {
            guard reader.canAdd(lane.output), writer.canAdd(lane.input) else { throw VideoJoiner.Problem.unreadable }
            reader.add(lane.output)
            writer.add(lane.input)
        }
        guard reader.startReading(), writer.startWriting() else { throw reader.error ?? writer.error ?? VideoJoiner.Problem.unreadable }
        writer.startSession(atSourceTime: stretch.range.start)
        var marks: [UInt64] = []

        /// The next piece that belongs to this stretch. The reader may give a little more at both ends.
        func advance(_ lane: Lane) throws {
            lane.next = nil
            while let sample = lane.output.copyNextSampleBuffer() {
                let count = CMSampleBufferGetNumSamples(sample)
                guard count > 0, CMSampleBufferGetDataBuffer(sample) != nil else { continue }
                let inside = (0..<count).filter { index in
                    var timing = CMSampleTimingInfo()
                    CMSampleBufferGetSampleTimingInfo(sample, at: index, timingInfoOut: &timing)
                    return stretch.range.containsTime(timing.presentationTimeStamp)
                }
                guard let first = inside.first, let last = inside.last else { continue }
                var part: CMSampleBuffer? = sample
                if inside.count < count {
                    part = nil
                    CMSampleBufferCopySampleBufferForRange(allocator: nil, sampleBuffer: sample, sampleRange: CFRange(location: first, length: last - first + 1), sampleBufferOut: &part)
                }
                guard let part else { throw VideoJoiner.Problem.unreadable }
                lane.next = part
                return
            }
            lane.input.markAsFinished()
        }
        defer {
            if writer.status == .writing { writer.cancelWriting() }
            reader.cancelReading()
        }
        for lane in lanes { try advance(lane) }
        while lanes.contains(where: { $0.next != nil }) {
            guard !stop.isWanted else { throw CancellationError() }
            guard writer.status == .writing else { throw writer.error ?? VideoJoiner.Problem.failed("write") }
            // In the order of time. A writer that waits for the other kind first says so by not being ready.
            guard let lane = lanes.filter({ $0.next != nil && $0.input.isReadyForMoreMediaData }).min(by: { $0.time < $1.time }), let sample = lane.next else {
                usleep(1000)
                continue
            }
            if lane === pictures {
                for index in 0..<CMSampleBufferGetNumSamples(sample) {
                    let (picture, mark) = try self.picture(index, of: sample, look)
                    while !lane.input.isReadyForMoreMediaData, writer.status == .writing, !stop.isWanted { usleep(1000) }
                    guard lane.input.append(picture) else { throw writer.error ?? VideoJoiner.Problem.failed("write") }
                    marks.append(mark)
                }
            } else {
                guard lane.input.append(sample) else { throw writer.error ?? VideoJoiner.Problem.failed("write") }
            }
            try advance(lane)
        }
        guard reader.status == .completed else { throw reader.error ?? VideoJoiner.Problem.unreadable }
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? VideoJoiner.Problem.failed("write") }
        return marks
    }

    /// One compressed picture with its real size said where players look for it, and no longer in front of it.
    private static func picture(_ index: Int, of sample: CMSampleBuffer, _ look: CMFormatDescription) throws -> (CMSampleBuffer, UInt64) {
        var one: CMSampleBuffer?
        CMSampleBufferCopySampleBufferForRange(allocator: nil, sampleBuffer: sample, sampleRange: CFRange(location: index, length: 1), sampleBufferOut: &one)
        guard let one, let block = CMSampleBufferGetDataBuffer(one) else { throw VideoJoiner.Problem.unreadable }
        var bytes = Data(count: CMBlockBufferGetDataLength(block))
        guard bytes.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }) == noErr
        else { throw VideoJoiner.Problem.unreadable }
        for place in front(bytes).places.reversed() { bytes.removeSubrange(place) }

        var copy: CMBlockBuffer?, made: CMSampleBuffer?, timing = CMSampleTimingInfo(), size = bytes.count
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                           dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &copy)
        guard let copy, bytes.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: copy, offsetIntoDestination: 0, dataLength: size) }) == noErr
        else { throw VideoJoiner.Problem.unreadable }
        CMSampleBufferGetSampleTimingInfo(one, at: 0, timingInfoOut: &timing)
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: copy, formatDescription: look, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                  sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &made)
        guard let made else { throw VideoJoiner.Problem.unreadable }
        // Whether it is a whole picture or only what changed since the one before.
        if let old = (CMSampleBufferGetSampleAttachmentsArray(one, createIfNecessary: false) as? [[CFString: Any]])?.first,
           let new = CMSampleBufferGetSampleAttachmentsArray(made, createIfNecessary: true), CFArrayGetCount(new) > 0 {
            let entry = unsafeBitCast(CFArrayGetValueAtIndex(new, 0), to: CFMutableDictionary.self)
            for (key, value) in old {
                CFDictionarySetValue(entry, Unmanaged.passUnretained(key).toOpaque(), Unmanaged.passUnretained(value as AnyObject).toOpaque())
            }
        }
        return (made, VideoJoiner.mark(bytes))
    }
}
