import AVFoundation
import VideoToolbox

/// Converts any video into a file macOS accepts in place of an Apple aerial.
///
/// The wallpaper extension slows the aerial down to a still frame after unlock.
/// That ramp needs what Apple's own files carry: HEVC Main 10 at 239.76 fps with
/// temporal layers (the `tscl`/`tsas` sample groups and `sdtp`). ffmpeg can't write
/// those layers, so this drives VideoToolbox directly and passes its samples
/// through AVAssetWriter. The source is looped to `duration` and each output frame
/// shows the latest source frame at that time, so any source frame rate works.
public enum AerialEncoder {
    /// 239.76 fps, the rate of the 4KSDR240FPS aerials.
    public static let frameDuration = CMTime(value: 1001, timescale: 240_000)

    public struct Options: Sendable {
        /// Output length in seconds. Matches Apple's Los Angeles aerial by default.
        public var duration: Double
        public var bitrate: Int
        /// Frame rate of the lowest temporal layer.
        public var baseLayerFPS: Double

        public init(duration: Double = 221.758333, bitrate: Int = 12_000_000, baseLayerFPS: Double = 15) {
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
        let totalFrames = Int((options.duration / frameDuration.seconds).rounded())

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

        func drain() throws {
            if let error = sink.error { throw EncodeError.encodeFrame(error) }
            for sample in sink.take() {
                if writerInput == nil {
                    let input = AVAssetWriterInput(
                        mediaType: .video, outputSettings: nil,
                        sourceFormatHint: CMSampleBufferGetFormatDescription(sample))
                    input.expectsMediaDataInRealTime = false
                    writer.add(input)
                    guard writer.startWriting() else {
                        throw EncodeError.writer(writer.error?.localizedDescription ?? "unknown error")
                    }
                    writer.startSession(atSourceTime: .zero)
                    writerInput = input
                }
                while !writerInput!.isReadyForMoreMediaData { usleep(500) }
                guard writerInput!.append(sample) else {
                    throw EncodeError.writer(writer.error?.localizedDescription ?? "append failed")
                }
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
            reader?.cancelReading()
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
            var loopOffset = 0.0

            for n in 0..<totalFrames {
                if isCancelled?() == true { throw EncodeError.cancelled }
                let t = Double(n) * frameDuration.seconds
                // Advance to the latest source frame at time t, looping the source.
                while true {
                    if let next = upcoming {
                        guard next.time + loopOffset <= t else { break }
                        current = next
                        upcoming = try nextFrame()
                    } else {
                        guard t >= loopOffset + loopSeconds else { break }
                        loopOffset += loopSeconds
                        try startReader()
                        guard let first = try nextFrame() else { throw EncodeError.reader("no frames") }
                        current = first
                        upcoming = try nextFrame()
                    }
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
                if n % 240 == 0 { progress?(Double(n) / Double(totalFrames)) }
            }

            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            try drain()
            reader?.cancelReading()
        } catch {
            reader?.cancelReading()
            throw fail(error)
        }

        guard let writerInput else { throw fail(EncodeError.writer("no frames were encoded")) }
        writerInput.markAsFinished()
        writer.endSession(atSourceTime: CMTimeMultiply(frameDuration, multiplier: Int32(totalFrames)))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else {
            throw fail(EncodeError.writer(writer.error?.localizedDescription ?? "unknown error"))
        }
        progress?(1)
    }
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
