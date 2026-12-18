import AVFoundation
import Foundation
import ImageIO
import MobileControlKit
import MobileVision
import Network
import UniformTypeIdentifiers
import XCTest

@testable import MobileControlCore

final class CaptureTests: XCTestCase {
    /// The network splits frames anywhere. A decoder that lost its place at a
    /// boundary would drop or corrupt every later frame.
    func testFramesDecodeTheSameHoweverTheBytesAreSplit() throws {
        let frames = [Data(repeating: 7, count: 300), Data(), Data((0..<255).map { UInt8($0) })]
        var stream = Data()
        for (index, bytes) in frames.enumerated() {
            stream.append(try LineFraming.encode(FrameEvent(frame: header(index + 1, bytes.count, time: 0))))
            stream.append(bytes)
        }
        stream.append(try LineFraming.encode(FrameEvent(error: "gone")))

        var whole = FrameDecoder()
        let expected = try whole.feed(stream)
        var bytewise = FrameDecoder()
        let split = try stream.indices.flatMap { try bytewise.feed(stream[$0..<$0 + 1]) }

        XCTAssertEqual(expected.count, 4)
        XCTAssertEqual(split, expected)
        XCTAssertEqual(split.last, .failed("gone"))
        guard case .frame(let first, let bytes) = split[0] else { return XCTFail("no frame") }
        XCTAssertEqual(first.sequence, 1)
        XCTAssertEqual(bytes, frames[0])
    }

    /// A tag inserted into the bytes must make ImageIO turn the panel's
    /// pixels the way the interface is turned. The marker sits at the panel's
    /// top-left; landscapeLeft shows the panel's top-left at the top-right.
    func testTaggedCapturesDecodeUpright() throws {
        let png = try image(.png)
        let jpeg = try image(.jpeg)

        let pngUpright = try ScreenImage.upright(
            try OrientationTag.png(png, orientation: ScreenOrientation.landscapeLeft.exifOrientation))
        let jpegUpright = try ScreenImage.upright(
            try OrientationTag.jpeg(jpeg, orientation: ScreenOrientation.landscapeRight.exifOrientation))

        XCTAssertEqual([pngUpright.width, pngUpright.height], [Self.height, Self.width])
        XCTAssertTrue(isMarker(pixel(pngUpright, x: pngUpright.width - 4, y: 4)))
        XCTAssertFalse(isMarker(pixel(pngUpright, x: 4, y: 4)))
        // landscapeRight shows the panel's top-left at the bottom-left.
        XCTAssertTrue(isMarker(pixel(jpegUpright, x: 4, y: jpegUpright.height - 4)))
        XCTAssertEqual(try OrientationTag.png(png, orientation: 1), png)
    }

    /// Fails when the scaled-down model image skips the orientation tag or
    /// the long edge. The panel is 64 by 96, so upright it is 96 by 64.
    func testAModelImageOfATaggedScreenshotIsUprightAtItsLongEdge() throws {
        let png = try OrientationTag.png(
            try image(.png), orientation: ScreenOrientation.landscapeLeft.exifOrientation)

        let jpeg = try ScreenImage.upright(try ModelImage.jpeg(png: png, longEdge: 48))

        XCTAssertEqual([jpeg.width, jpeg.height], [48, 32])
        XCTAssertTrue(isMarker(pixel(jpeg, x: jpeg.width - 3, y: 3)))
        XCTAssertFalse(isMarker(pixel(jpeg, x: 3, y: 3)))
    }

    /// Through a real socket: every frame lands in the video at its device
    /// time, a landscape frame turns upright, and a frame of the other aspect
    /// is letterboxed into the first frame's size. The video ends when the
    /// stream ended, one frame after the last, not when stop is called.
    func testTheRecorderWritesEachFrameUprightAtItsDeviceTime() throws {
        let jpeg = try image(.jpeg)
        let script: [(ScreenOrientation, Double)] = [
            (.landscapeLeft, 100), (.landscapeLeft, 100.5), (.landscapeLeft, 101), (.portrait, 101.5),
        ]
        let server = try FakeFrameServer(
            frames: script.enumerated().map { index, item in
                (header(index + 1, jpeg.count, time: item.1, orientation: item.0), jpeg)
            })
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "recording.mp4")

        let recorder = try StreamRecorder(session: server.session(directory: root), file: file, request: FrameRequest())
        XCTAssertTrue(server.finished.wait(timeout: .now() + 5) == .success)
        let deadline = Date().addingTimeInterval(5)
        while !recorder.streamEnded, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        Thread.sleep(forTimeInterval: 0.3)
        let summary = try recorder.stop()

        XCTAssertEqual(summary.frames, 4)
        XCTAssertEqual(summary.dropped, 0)
        let asset = AVURLAsset(url: file)
        let track = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
        XCTAssertEqual(track.naturalSize, CGSize(width: Self.height, height: Self.width))
        XCTAssertEqual(CMTimeGetSeconds(asset.duration), 1.5 + 1 / 60, accuracy: 0.05)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        reader.startReading()
        var times: [Double] = []
        var first: CGImage?
        while let sample = output.copyNextSampleBuffer() {
            times.append(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)))
            if first == nil, let buffer = CMSampleBufferGetImageBuffer(sample) {
                first = CIContext().createCGImage(
                    CIImage(cvPixelBuffer: buffer),
                    from: CGRect(
                        x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)))
            }
        }
        XCTAssertEqual(times.count, 4)
        for (time, expected) in zip(times, [0, 0.5, 1, 1.5]) { XCTAssertEqual(time, expected, accuracy: 0.02) }
        let upright = try XCTUnwrap(first)
        XCTAssertTrue(isMarker(pixel(upright, x: upright.width - 6, y: 6)))
        XCTAssertFalse(isMarker(pixel(upright, x: 6, y: 6)))
    }

    // MARK: - Images

    static let width = 64
    static let height = 96

    /// A panel-shaped image, grey with a red marker at its top-left.
    private func image(_ type: UTType) throws -> Data {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: Self.width, height: Self.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        // CoreGraphics counts y from the bottom.
        context.fill(CGRect(x: 0, y: Self.height - 24, width: 24, height: 24))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// The RGB at a pixel, counting y from the top.
    private func pixel(_ image: CGImage, x: Int, y: Int) -> (Int, Int, Int) {
        var rgba = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return (Int(rgba[0]), Int(rgba[1]), Int(rgba[2]))
    }

    private func isMarker(_ rgb: (Int, Int, Int)) -> Bool { rgb.0 > 180 && rgb.1 < 90 && rgb.2 < 90 }

    private func header(
        _ sequence: Int, _ count: Int, time: Double, orientation: ScreenOrientation = .portrait
    ) -> FrameHeader {
        FrameHeader(
            sequence: sequence, capture: sequence, byteCount: count, time: time, captureSeconds: 0.01,
            orientation: orientation, scale: 2)
    }
}

/// Serves one frames request as the runner does: the scripted frames, then
/// the end of the stream.
private final class FakeFrameServer: @unchecked Sendable {
    static let token = "secret"
    private let listener: NWListener
    let port: UInt16
    let finished = DispatchSemaphore(value: 0)

    init(frames: [(FrameHeader, Data)]) throws {
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        let finished = finished
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in
                var buffer = data ?? Data()
                guard let line = LineFraming.takeLines(from: &buffer).first,
                    let request = try? JSONDecoder().decode(Request.self, from: line), request.token == Self.token,
                    case .frames = request.body
                else { return connection.cancel() }
                for (header, bytes) in frames {
                    connection.send(
                        content: try? LineFraming.encode(FrameEvent(frame: header)), completion: .idempotent)
                    connection.send(content: bytes, completion: .idempotent)
                }
                connection.send(
                    content: nil, contentContext: .finalMessage, isComplete: true,
                    completion: .contentProcessed { _ in finished.signal() })
            }
        }
        listener.start(queue: .global())
        ready.wait()
        port = listener.port!.rawValue
    }

    deinit { listener.cancel() }

    func session(directory: URL) -> SessionRecord {
        SessionRecord(
            device: DiscoveredDevice(
                name: "fake", identifier: "FAKE", kind: .simulator, available: true, operatingSystemVersion: "0"),
            host: "127.0.0.1", port: port, token: Self.token, pid: getpid(), directory: directory, started: Date())
    }
}
