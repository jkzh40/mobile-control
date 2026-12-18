import Foundation

/// How the interface sits on the screen while a capture is taken. A capture
/// holds the panel's pixels as the panel is laid out, portrait on every
/// iPhone and iPad. The orientation says how to turn them upright.
public enum ScreenOrientation: String, Codable, Sendable, CaseIterable {
    case portrait, portraitUpsideDown, landscapeLeft, landscapeRight

    /// UIInterfaceOrientation's raw value, which XCTest reports. Throws for unknown.
    public init(reported interfaceOrientation: Int) throws {
        switch interfaceOrientation {
        case 1: self = .portrait
        case 2: self = .portraitUpsideDown
        case 3: self = .landscapeRight
        case 4: self = .landscapeLeft
        default: throw CommandError("XCTest reported interface orientation \(interfaceOrientation)")
        }
    }

    public var isLandscape: Bool { self == .landscapeLeft || self == .landscapeRight }

    /// The EXIF and CGImagePropertyOrientation value that shows the panel's
    /// pixels upright.
    public var exifOrientation: UInt16 {
        switch self {
        case .portrait: 1
        case .portraitUpsideDown: 3
        case .landscapeLeft: 6
        case .landscapeRight: 8
        }
    }
}

public struct FrameRequest: Codable, Sendable, Equatable {
    /// JPEG quality 0.6 keeps OCR and template matching as they are on a
    /// lossless capture, at about 220 KB a frame on an 11-inch iPad Pro, which
    /// Wi-Fi carries at 60 fps.
    public static let defaultQuality = 0.6
    /// The display rate of most devices. A ProMotion device captures faster,
    /// at more cost to it, to the network and to the Mac.
    public static let defaultFramesPerSecond = 60.0

    /// JPEG quality, above 0 and at most 1.
    public var quality: Double
    /// The most frames a second the runner captures.
    public var framesPerSecond: Double
    /// Frames to send before the runner ends the stream. Nil streams until
    /// the connection closes.
    public var count: Int?

    public init(
        quality: Double = defaultQuality, framesPerSecond: Double = defaultFramesPerSecond, count: Int? = nil
    ) throws {
        guard quality > 0, quality <= 1 else { throw CommandError("frame quality runs above 0 to 1") }
        guard framesPerSecond > 0, framesPerSecond.isFinite else {
            throw CommandError("frames per second must be above 0")
        }
        if let count, count < 1 { throw CommandError("a frame count must be 1 or more") }
        self.quality = quality
        self.framesPerSecond = framesPerSecond
        self.count = count
    }
}

/// Precedes each frame's JPEG bytes on a frames connection.
public struct FrameHeader: Codable, Sendable, Equatable {
    /// Counts the frames sent, from 1. A capture identical to the previous
    /// frame is not sent, so a still screen sends nothing.
    public var sequence: Int
    /// Counts the captures, from 1, the identical ones the stream does not
    /// send included, so the capture rate shows on a still screen too.
    public var capture: Int
    /// The JPEG bytes that follow the header line.
    public var byteCount: Int
    /// Seconds since the device started, when the capture finished.
    public var time: Double
    /// The capture's duration. Its pixels come from some time during it.
    public var captureSeconds: Double
    public var orientation: ScreenOrientation
    /// Pixels per point.
    public var scale: Double

    public init(
        sequence: Int, capture: Int, byteCount: Int, time: Double, captureSeconds: Double,
        orientation: ScreenOrientation, scale: Double
    ) {
        self.sequence = sequence
        self.capture = capture
        self.byteCount = byteCount
        self.time = time
        self.captureSeconds = captureSeconds
        self.orientation = orientation
        self.scale = scale
    }
}

/// One line on a frames connection: a frame's header, which its bytes
/// follow, or the error that ended the stream.
public struct FrameEvent: Codable, Sendable, Equatable {
    public var frame: FrameHeader?
    public var error: String?

    public init(frame: FrameHeader) { self.frame = frame }
    public init(error: String) { self.error = error }
}

/// Adds an EXIF orientation to encoded images by inserting bytes, without
/// decoding them. Viewers and ImageIO then show the panel's pixels upright.
public enum OrientationTag {
    /// png with an eXIf chunk after its header chunk. Unchanged when the
    /// orientation is 1, which needs no tag.
    public static func png(_ png: Data, orientation: UInt16) throws -> Data {
        guard orientation != 1 else { return png }
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        // The signature, then IHDR: length 13, type, 13 bytes, CRC.
        let headerEnd = signature.count + 4 + 4 + 13 + 4
        guard png.count > headerEnd, png.prefix(signature.count).elementsEqual(signature),
            png[png.startIndex + 12..<png.startIndex + 16].elementsEqual(Array("IHDR".utf8))
        else { throw CommandError("not a PNG that starts with its header chunk") }
        let body = Array("eXIf".utf8) + tiff(orientation)
        var chunk = bigEndian(UInt32(body.count - 4))
        chunk += body
        chunk += bigEndian(CRC32.checksum(body))
        var tagged = Data(capacity: png.count + chunk.count)
        tagged.append(png.prefix(headerEnd))
        tagged.append(contentsOf: chunk)
        tagged.append(png.dropFirst(headerEnd))
        return tagged
    }

    /// jpeg with an APP1 Exif segment after its start marker. Unchanged when
    /// the orientation is 1.
    public static func jpeg(_ jpeg: Data, orientation: UInt16) throws -> Data {
        guard orientation != 1 else { return jpeg }
        guard jpeg.count > 2, jpeg[jpeg.startIndex] == 0xFF, jpeg[jpeg.startIndex + 1] == 0xD8 else {
            throw CommandError("not a JPEG")
        }
        let payload = Array("Exif".utf8) + [0, 0] + tiff(orientation)
        var segment: [UInt8] = [0xFF, 0xE1]
        segment += bigEndian(UInt16(payload.count + 2))
        segment += payload
        var tagged = Data(capacity: jpeg.count + segment.count)
        tagged.append(jpeg.prefix(2))
        tagged.append(contentsOf: segment)
        tagged.append(jpeg.dropFirst(2))
        return tagged
    }

    /// A big-endian TIFF block with one IFD entry: Orientation, a SHORT.
    private static func tiff(_ orientation: UInt16) -> [UInt8] {
        Array("MM".utf8) + bigEndian(UInt16(42)) + bigEndian(UInt32(8)) + bigEndian(UInt16(1))
            + bigEndian(UInt16(0x0112)) + bigEndian(UInt16(3)) + bigEndian(UInt32(1)) + bigEndian(orientation)
            + [0, 0] + bigEndian(UInt32(0))
    }

    private static func bigEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian) { Array($0) }
    }
}

/// The CRC that PNG chunks carry.
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { crc, _ in crc & 1 == 1 ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1 }
    }

    static func checksum(_ bytes: [UInt8]) -> UInt32 {
        ~bytes.reduce(~UInt32(0)) { crc, byte in table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
    }
}
