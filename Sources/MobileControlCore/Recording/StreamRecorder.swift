import AVFoundation
import CoreMedia
import Foundation
import MobileControlKit
import VideoToolbox

/// Records a session's frames into an H.264 .mp4, each frame at the time
/// the device captured it. A still screen sends no frames, so the video
/// holds its last frame until the screen changes.
///
/// The Mac decodes each JPEG in hardware into 4:2:0 buffers, which the
/// encoder takes as they are. A frame turns upright only when the interface
/// is not portrait. The first frame sets the video's size; a later frame of
/// the other aspect is letterboxed into it.
public final class StreamRecorder: @unchecked Sendable {
    /// Frames waiting for the encoder beyond this are dropped: the Mac fell
    /// behind, and a later frame replaces them.
    static let backlogLimit = 4
    /// How long a start waits for its first frame. Longer than the runner's
    /// 10 s screenshot timeout, so the runner's capture error arrives first.
    public static let firstFrameTimeout: TimeInterval = 15

    public let file: URL
    /// The Mac's time at the video's start: when its first frame arrived.
    public private(set) var started = Date()
    private var stream: FrameStream?
    private let queue = DispatchQueue(label: "mobile-control.recorder")
    private let backlog = Locked(0)
    private let state = Locked(Progress())
    private let firstFrame = DispatchSemaphore(value: 0)
    private var pipeline: Pipeline?
    private let framesPerSecond: Double
    /// Seconds since the Mac started, when the start gives up.
    private let startDeadline: TimeInterval

    struct Progress {
        var received = 0
        var written = 0
        var dropped = 0
        var failure: String?
        var lastTime: Double?
        var lastArrival: TimeInterval?
        var firstArrival: TimeInterval?
    }

    public struct Summary: Codable, Sendable {
        public let file: String
        public let frames: Int
        public let dropped: Int
        public let seconds: Double
    }

    /// Starts streaming the session's frames into file. Returns once the
    /// first frame is written, or throws when none is within timeout.
    public init(
        session: SessionRecord, file: URL, request: FrameRequest, timeout: TimeInterval = firstFrameTimeout
    ) throws {
        self.file = file
        framesPerSecond = request.framesPerSecond
        startDeadline = ProcessInfo.processInfo.systemUptime + timeout
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: file)
        stream = try FrameStream(session: session, request: request) { [weak self] frame in self?.enqueue(frame) }
        guard firstFrame.wait(timeout: .now() + timeout) == .success else {
            stream?.stop()
            let progress = state.get()
            let frames = progress.received == 1 ? "1 frame arrived" : "\(progress.received) frames arrived"
            throw MobileControlError.message(
                "no frame was written within \(Int(timeout)) s to start the recording: \(frames), "
                    + "\(progress.dropped) dropped" + (stream?.failure.map { "; \($0)" } ?? ""))
        }
        if let failure = state.get().failure {
            stream?.stop()
            throw MobileControlError.message("cannot record: \(failure)")
        }
        if let arrival = state.get().firstArrival {
            started = Date(timeIntervalSinceNow: arrival - ProcessInfo.processInfo.systemUptime)
        }
    }

    /// Whether the stream ended on its own, as when the session stops.
    public var streamEnded: Bool { stream?.ended ?? true }

    /// Ends the stream, writes the frames still queued and finishes the file.
    public func stop() throws -> Summary {
        stream?.stop()
        queue.sync {}
        let progress = state.get()
        guard let pipeline else { throw MobileControlError.message(progress.failure ?? "the recording has no frame") }
        // The last frame shows until the stream ended, which is before stop
        // when the session ended it, and not while stop drains the queue. It
        // shows for at least one frame at the stream's rate, or the video
        // would end at its time and leave it out.
        let ended = stream?.endedAt ?? ProcessInfo.processInfo.systemUptime
        let held = max(progress.lastArrival.map { ended - $0 } ?? 0, 1 / framesPerSecond)
        let end = (progress.lastTime ?? pipeline.firstTime) - pipeline.firstTime + held
        try pipeline.finish(at: end, frameDuration: 1 / framesPerSecond)
        if let failure = progress.failure { throw MobileControlError.message("the recording failed: \(failure)") }
        return Summary(file: file.path, frames: progress.written, dropped: progress.dropped, seconds: end)
    }

    private func enqueue(_ frame: FrameStream.Frame) {
        state.modify { $0.received += 1 }
        let accepted = backlog.modify { count -> Bool in
            guard count < Self.backlogLimit else { return false }
            count += 1
            return true
        }
        guard accepted else {
            state.modify { $0.dropped += 1 }
            return
        }
        queue.async { [self] in
            defer { backlog.modify { $0 -= 1 } }
            guard state.get().failure == nil else { return }
            do {
                if pipeline == nil {
                    pipeline = try Pipeline(file: file, first: frame)
                    state.modify { $0.firstArrival = frame.arrival }
                }
                // A still screen sends no next frame, so the first one waits
                // for the encoder as long as the start does.
                let wait =
                    state.get().written == 0
                    ? max(startDeadline - ProcessInfo.processInfo.systemUptime, Pipeline.encoderWait)
                    : Pipeline.encoderWait
                if try pipeline?.append(frame, wait: wait) == true {
                    state.modify {
                        $0.written += 1
                        $0.lastTime = frame.header.time
                        $0.lastArrival = frame.arrival
                    }
                } else {
                    state.modify { $0.dropped += 1 }
                }
            } catch {
                state.modify { $0.failure = $0.failure ?? error.localizedDescription }
            }
            if state.get().written == 1 || state.get().failure != nil { firstFrame.signal() }
        }
    }
}

/// JPEG to upright 4:2:0 buffers to the writer. It runs on the recorder's queue.
private final class Pipeline {
    let firstTime: Double
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let canvas: CGSize
    private let decoder: JPEGDecoder
    private var rotation: VTPixelRotationSession?
    private var transfer: VTPixelTransferSession?
    private var rotatedPools: [String: CVPixelBufferPool] = [:]
    /// The last frame written and its time in the video.
    private var last: (buffer: CVPixelBuffer, seconds: Double)?

    /// Bits per pixel per frame at 60 fps, about 10 Mbit/s for an 11-inch iPad
    /// Pro. Screen content holds text at this rate; the encoder's default
    /// for the size is 2.5 times more.
    static let bitsPerPixel = 0.04

    init(file: URL, first: FrameStream.Frame) throws {
        decoder = try JPEGDecoder(first.jpeg)
        let size = decoder.size
        canvas = first.header.orientation.isLandscape ? CGSize(width: size.height, height: size.width) : size
        firstTime = first.header.time
        writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(canvas.width),
                AVVideoHeightKey: Int(canvas.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoExpectedSourceFrameRateKey: 60,
                    AVVideoAverageBitRateKey: Int(canvas.width * canvas.height * 60 * Self.bitsPerPixel),
                ],
            ])
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: Int(canvas.width),
                kCVPixelBufferHeightKey as String: Int(canvas.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            ])
        guard writer.canAdd(input) else { throw MobileControlError.message("cannot write H.264 at \(canvas)") }
        writer.add(input)
        guard writer.startWriting() else {
            throw MobileControlError.message("cannot start the video: \(writer.error?.localizedDescription ?? "")")
        }
        writer.startSession(atSourceTime: .zero)
    }

    deinit {
        if let rotation { VTPixelRotationSessionInvalidate(rotation) }
        if let transfer { VTPixelTransferSessionInvalidate(transfer) }
    }

    /// The longest a frame after the first waits for the encoder to take it.
    /// The encoder works in bursts, so a frame that arrives during one waits.
    /// Past this the Mac is behind, and the frame is dropped.
    static let encoderWait: TimeInterval = 0.25

    /// False when the encoder could not take the frame within wait seconds.
    func append(_ frame: FrameStream.Frame, wait: TimeInterval) throws -> Bool {
        guard waitUntilReady(wait) else { return false }
        var buffer = try decoder.decode(frame.jpeg)
        if frame.header.orientation != .portrait { buffer = try rotate(buffer, frame.header.orientation) }
        if CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)) != canvas {
            buffer = try letterbox(buffer)
        }
        try write(buffer, at: frame.header.time - firstTime)
        return true
    }

    /// How long the end waits for the encoder to take the last frame again.
    /// No frame follows, so only a stalled encoder takes longer.
    static let finishWait: TimeInterval = 2

    /// Ends the video at seconds. A track ends at its last sample, so the
    /// last frame is written again one frame before the end, to hold it
    /// until then.
    func finish(at seconds: Double, frameDuration: Double) throws {
        if let last, seconds - frameDuration > last.seconds {
            guard waitUntilReady(Self.finishWait) else {
                throw MobileControlError.message(
                    "the encoder did not take the last frame within \(Int(Self.finishWait)) s")
            }
            try write(last.buffer, at: seconds - frameDuration)
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: seconds, preferredTimescale: 600))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else {
            throw MobileControlError.message("cannot finish the video: \(writer.error?.localizedDescription ?? "")")
        }
    }

    private func waitUntilReady(_ wait: TimeInterval) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + wait
        while !input.isReadyForMoreMediaData {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.002)
        }
        return true
    }

    private func write(_ buffer: CVPixelBuffer, at seconds: Double) throws {
        guard adaptor.append(buffer, withPresentationTime: CMTime(seconds: seconds, preferredTimescale: 600)) else {
            throw MobileControlError.message("the encoder refused a frame: \(writer.error?.localizedDescription ?? "")")
        }
        last = (buffer, seconds)
    }

    private func rotate(_ buffer: CVPixelBuffer, _ orientation: ScreenOrientation) throws -> CVPixelBuffer {
        if rotation == nil {
            var session: VTPixelRotationSession?
            try check(VTPixelRotationSessionCreate(nil, &session), "rotation")
            rotation = session
        }
        guard let rotation else { throw MobileControlError.message("no rotation session") }
        let angle: CFString =
            switch orientation {
            case .portrait: kVTRotation_0
            case .portraitUpsideDown: kVTRotation_180
            case .landscapeLeft: kVTRotation_CW90
            case .landscapeRight: kVTRotation_CCW90
            }
        VTSessionSetProperty(rotation, key: kVTPixelRotationPropertyKey_Rotation, value: angle)
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let size = orientation.isLandscape ? (height, width) : (width, height)
        let output = try pooled(width: size.0, height: size.1)
        try check(VTPixelRotationSessionRotateImage(rotation, buffer, output), "rotating a frame")
        return output
    }

    private func letterbox(_ buffer: CVPixelBuffer) throws -> CVPixelBuffer {
        if transfer == nil {
            var session: VTPixelTransferSession?
            try check(VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session), "scaling")
            if let session {
                VTSessionSetProperty(
                    session, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Letterbox)
            }
            transfer = session
        }
        guard let transfer, let pool = adaptor.pixelBufferPool else {
            throw MobileControlError.message("no buffer pool for the video")
        }
        var output: CVPixelBuffer?
        try check(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output), "allocating a frame")
        guard let output else { throw MobileControlError.message("cannot allocate a frame") }
        try check(VTPixelTransferSessionTransferImage(transfer, from: buffer, to: output), "letterboxing a frame")
        return output
    }

    private func pooled(width: Int, height: Int) throws -> CVPixelBuffer {
        let key = "\(width)x\(height)"
        if rotatedPools[key] == nil {
            var pool: CVPixelBufferPool?
            try check(
                CVPixelBufferPoolCreate(
                    nil, nil,
                    [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                        kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                    ] as CFDictionary, &pool), "creating a buffer pool")
            rotatedPools[key] = pool
        }
        var output: CVPixelBuffer?
        guard let pool = rotatedPools[key] else { throw MobileControlError.message("no buffer pool") }
        try check(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output), "allocating a frame")
        guard let output else { throw MobileControlError.message("cannot allocate a frame") }
        return output
    }
}

/// VideoToolbox's JPEG decoder, in hardware on Apple silicon. Every frame of
/// a stream has the panel's size, so one session serves the recording.
private final class JPEGDecoder {
    let size: CGSize
    private let format: CMVideoFormatDescription
    private let session: VTDecompressionSession

    init(_ first: Data) throws {
        guard let source = CGImageSourceCreateWithData(first as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.int32Value,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.int32Value
        else { throw MobileControlError.message("the first frame is not a JPEG") }
        size = CGSize(width: Int(width), height: Int(height))
        var format: CMVideoFormatDescription?
        try check(
            CMVideoFormatDescriptionCreate(
                allocator: nil, codecType: kCMVideoCodecType_JPEG, width: width, height: height, extensions: nil,
                formatDescriptionOut: &format), "describing the frames")
        guard let format else { throw MobileControlError.message("cannot describe the frames") }
        self.format = format
        var session: VTDecompressionSession?
        try check(
            VTDecompressionSessionCreate(
                allocator: nil, formatDescription: format, decoderSpecification: nil,
                imageBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                ] as CFDictionary, outputCallback: nil, decompressionSessionOut: &session), "creating a JPEG decoder")
        guard let session else { throw MobileControlError.message("cannot create a JPEG decoder") }
        self.session = session
    }

    deinit { VTDecompressionSessionInvalidate(session) }

    func decode(_ jpeg: Data) throws -> CVPixelBuffer {
        var block: CMBlockBuffer?
        try check(
            CMBlockBufferCreateWithMemoryBlock(
                allocator: nil, memoryBlock: nil, blockLength: jpeg.count, blockAllocator: nil,
                customBlockSource: nil, offsetToData: 0, dataLength: jpeg.count,
                flags: kCMBlockBufferAssureMemoryNowFlag,
                blockBufferOut: &block), "wrapping a frame")
        guard let block else { throw MobileControlError.message("cannot wrap a frame") }
        try jpeg.withUnsafeBytes { bytes in
            try check(
                CMBlockBufferReplaceDataBytes(
                    with: bytes.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: jpeg.count),
                "copying a frame")
        }
        var sample: CMSampleBuffer?
        var length = jpeg.count
        try check(
            CMSampleBufferCreateReady(
                allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
                sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &length, sampleBufferOut: &sample),
            "describing a frame")
        guard let sample else { throw MobileControlError.message("cannot describe a frame") }
        // Without the asynchronous flag, the handler runs before the call returns.
        let output = DecodedFrame()
        let status = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sample, flags: [], infoFlagsOut: nil
        ) { status, _, image, _, _ in
            output.status = status
            output.image = image
        }
        try check(status, "decoding a frame")
        try check(output.status, "decoding a frame")
        guard let image = output.image else { throw MobileControlError.message("the decoder returned no frame") }
        return image
    }
}

private final class DecodedFrame: @unchecked Sendable {
    var status: OSStatus = noErr
    var image: CVPixelBuffer?
}

private func check(_ status: OSStatus, _ what: String) throws {
    guard status == noErr else { throw MobileControlError.message("\(what) failed: OSStatus \(status)") }
}
