import AVFoundation
import VideoToolbox

/// Converts any video into a file macOS accepts in place of an Apple aerial.
///
/// The wallpaper extension slows the aerial down to a still frame after unlock.
/// That ramp needs what Apple's own files carry: HEVC Main 10 at 240 fps with
/// temporal layers (the `tscl`/`tsas` sample groups and `sdtp`). ffmpeg can't write
/// those layers, so this drives VideoToolbox directly and passes its samples
/// through AVAssetWriter. Each output frame shows the latest source frame at that
/// time, so any source frame rate works. The source is encoded once, and its samples
/// are repeated a whole number of times to get close to `duration`.
public enum AerialEncoder {
    /// 240 fps for aerials in the user folder (checked on macOS 27), 239.76 fps for macOS 15's.
    public static var frameDuration: CMTime {
        CMTime(value: AerialStore.usesUserFolder ? 1000 : 1001, timescale: 240_000)
    }

    public struct Options: Sendable {
        /// Approximate output length in seconds: whole loops of the source, or its
        /// beginning if it's longer. Matches Apple's own aerials by default.
        public var duration: Double
        public var bitrate: Int
        /// Frame rate of the lowest temporal layer.
        public var baseLayerFPS: Double

        public init(duration: Double = AerialStore.usesUserFolder ? 300 : 221.758333, bitrate: Int = 12_000_000, baseLayerFPS: Double = 15) {
            self.duration = duration
            self.bitrate = bitrate
            self.baseLayerFPS = baseLayerFPS
        }
    }

    public enum EncodeError: LocalizedError {
        case noVideoTrack
        case sessionCreate(OSStatus)
        case encodeFrame(OSStatus)
        case reader(String)
        case writer(String)
        case cancelled

        public var errorDescription: String? {
            switch self {
            case .noVideoTrack: "The file has no video track."
            case .sessionCreate(let s): "Couldn't start the HEVC encoder (\(s))."
            case .encodeFrame(let s): "The HEVC encoder failed (\(s))."
            case .reader(let m): "Couldn't read the video: \(m)"
            case .writer(let m): "Couldn't write the converted video: \(m)"
            case .cancelled: "Conversion was cancelled."
            }
        }
    }

    /// Encodes synchronously. Call it off the main thread.
    public static func encode(
        input: URL,
        output: URL,
        options: Options = Options(),
        progress: ((Double) -> Void)? = nil,
        isCancelled: (() -> Bool)? = nil
    ) throws {
        let asset = AVURLAsset(url: input)
        let info = try runBlocking { () -> TrackInfo in
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw EncodeError.noVideoTrack
            }
            let (size, range) = try await track.load(.naturalSize, .timeRange)
            return TrackInfo(track: track, size: size, range: range)
        }
        let width = Int(info.size.width) & ~1
        let height = Int(info.size.height) & ~1
        let loopSeconds = max(info.range.duration.seconds, 1.0 / 60)
        let start = info.range.start
        let frameDuration = Self.frameDuration
        let loops = max(1, Int((options.duration / loopSeconds).rounded()))
        let loopFrames = max(1, Int((min(loopSeconds, options.duration) / frameDuration.seconds).rounded()))
        let loopDuration = CMTimeMultiply(frameDuration, multiplier: Int32(loopFrames))

        try? FileManager.default.removeItem(at: output)

        // Encoder
        var sessionOut: VTCompressionSession?
        var status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height),
            codecType: kCMVideoCodecType_HEVC, encoderSpecification: nil,
            imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &sessionOut)
        guard status == noErr, let session = sessionOut else { throw EncodeError.sessionCreate(status) }
        defer { VTCompressionSessionInvalidate(session) }

        func set(_ key: CFString, _ value: CFTypeRef) {
            VTSessionSetProperty(session, key: key, value: value)
        }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_HEVC_Main10_AutoLevel)
        set(kVTCompressionPropertyKey_AverageBitRate, options.bitrate as CFNumber)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, 240 as CFNumber)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 240 as CFNumber)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_BaseLayerFrameRate, options.baseLayerFPS as CFNumber)
        set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2)
        set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2)
        set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        VTCompressionSessionPrepareToEncodeFrames(session)

        // Writer: passes the encoded samples through untouched.
        let sink = SampleSink()
        let writer = try AVAssetWriter(outputURL: output, fileType: .mov)
        var writerInput: AVAssetWriterInput?
        /// The encoded loop, kept only when it's repeated.
        var loopSamples: [CMSampleBuffer] = []

        func drain() throws {
            if let error = sink.error { throw EncodeError.encodeFrame(error) }
            for sample in sink.take() {
                if loops > 1 { loopSamples.append(sample) }
                if writerInput == nil {
                    let input = AVAssetWriterInput(
                        mediaType: .video, outputSettings: nil,
                        sourceFormatHint: CMSampleBufferGetFormatDescription(sample))
                    input.expectsMediaDataInRealTime = false
                    // Otherwise the writer rounds frame times to 1/600 s.
                    input.mediaTimeScale = frameDuration.timescale
                    writer.add(input)
                    guard writer.startWriting() else {
                        throw EncodeError.writer(writer.error?.localizedDescription ?? "unknown error")
                    }
                    writer.startSession(atSourceTime: .zero)
                    writerInput = input
                }
                try append(sample)
            }
        }

        func append(_ sample: CMSampleBuffer) throws {
            guard let writerInput else { return }
            while !writerInput.isReadyForMoreMediaData {
                guard writer.status == .writing else { break }
                usleep(500)
            }
            guard writerInput.append(sample) else {
                throw EncodeError.writer(writer.error?.localizedDescription ?? "append failed")
            }
        }

        func fail(_ error: Error) -> Error {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: output)
            return error
        }

        // Reader
        var reader: AVAssetReader?
        var trackOutput: AVAssetReaderTrackOutput?
        func startReader() throws {
            let r = try AVAssetReader(asset: asset)
            let o = AVAssetReaderTrackOutput(track: info.track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ])
            o.alwaysCopiesSampleData = false
            r.add(o)
            guard r.startReading() else {
                throw EncodeError.reader(r.error?.localizedDescription ?? "unknown error")
            }
            reader = r
            trackOutput = o
        }
        func nextFrame() throws -> Frame? {
            while let sb = trackOutput?.copyNextSampleBuffer() {
                if let pb = CMSampleBufferGetImageBuffer(sb) {
                    return Frame(buffer: pb, time: (CMSampleBufferGetPresentationTimeStamp(sb) - start).seconds)
                }
            }
            if reader?.status == .failed {
                throw EncodeError.reader(reader?.error?.localizedDescription ?? "unknown error")
            }
            return nil
        }

        do {
            try startReader()
            guard var current = try nextFrame() else { throw EncodeError.reader("no frames") }
            var upcoming = try nextFrame()

            for n in 0..<loopFrames {
                if isCancelled?() == true { throw EncodeError.cancelled }
                let t = Double(n) * frameDuration.seconds
                // Advance to the latest source frame at time t.
                while let next = upcoming, next.time <= t {
                    current = next
                    upcoming = try nextFrame()
                }

                let pts = CMTimeMultiply(frameDuration, multiplier: Int32(n))
                status = VTCompressionSessionEncodeFrame(
                    session, imageBuffer: current.buffer, presentationTimeStamp: pts,
                    duration: frameDuration, frameProperties: nil, infoFlagsOut: nil
                ) { status, _, sample in
                    sink.add(status: status, sample: sample)
                }
                guard status == noErr else { throw EncodeError.encodeFrame(status) }
                try drain()
                if n % 240 == 0 { progress?(Double(n) / Double(loopFrames)) }
            }

            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            try drain()
            reader?.cancelReading()

            // The loop starts on a keyframe and nothing in it refers outside it, so its
            // samples can follow themselves as they are, only later.
            for loop in 1..<loops {
                let offset = CMTimeMultiply(loopDuration, multiplier: Int32(loop))
                for sample in loopSamples {
                    if isCancelled?() == true { throw EncodeError.cancelled }
                    try append(try shifted(sample, by: offset))
                }
            }
        } catch {
            reader?.cancelReading()
            throw fail(error)
        }

        guard let writerInput else { throw fail(EncodeError.writer("no frames were encoded")) }
        writerInput.markAsFinished()
        writer.endSession(atSourceTime: CMTimeMultiply(loopDuration, multiplier: Int32(loops)))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else {
            throw fail(EncodeError.writer(writer.error?.localizedDescription ?? "unknown error"))
        }
        progress?(1)
    }
}

/// A copy of an encoded sample that plays `offset` later. It shares the data and keeps the
/// attachments, which hold the temporal layer and frame dependencies.
private func shifted(_ sample: CMSampleBuffer, by offset: CMTime) throws -> CMSampleBuffer {
    var timing = CMSampleTimingInfo()
    var status = CMSampleBufferGetSampleTimingInfo(sample, at: 0, timingInfoOut: &timing)
    guard status == noErr else { throw AerialEncoder.EncodeError.encodeFrame(status) }
    timing.presentationTimeStamp = timing.presentationTimeStamp + offset
    if timing.decodeTimeStamp.isValid { timing.decodeTimeStamp = timing.decodeTimeStamp + offset }
    var copy: CMSampleBuffer?
    status = CMSampleBufferCreateCopyWithNewTiming(
        allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1,
        sampleTimingArray: &timing, sampleBufferOut: &copy)
    guard status == noErr, let copy else { throw AerialEncoder.EncodeError.encodeFrame(status) }
    return copy
}

private struct TrackInfo: @unchecked Sendable {
    let track: AVAssetTrack
    let size: CGSize
    let range: CMTimeRange
}

private struct Frame {
    let buffer: CVPixelBuffer
    let time: Double
}

/// Collects encoded samples from VideoToolbox's callback thread.
private final class SampleSink: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [CMSampleBuffer] = []
    private(set) var error: OSStatus?

    func add(status: OSStatus, sample: CMSampleBuffer?) {
        lock.lock(); defer { lock.unlock() }
        if status != noErr { error = status; return }
        if let sample { samples.append(sample) }
    }

    func take() -> [CMSampleBuffer] {
        lock.lock(); defer { lock.unlock() }
        let out = samples
        samples.removeAll()
        return out
    }
}

private final class ResultBox<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}

/// Runs async AVFoundation loading from synchronous code on a background thread.
func runBlocking<T>(_ operation: @escaping @Sendable () async throws -> T) throws -> T {
    let box = ResultBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do { box.result = .success(try await operation()) } catch { box.result = .failure(error) }
        done.signal()
    }
    done.wait()
    return try box.result!.get()
}
