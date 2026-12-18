import CoreGraphics
import Foundation
import MobileControlKit

/// A frame's look in small: 64 by 64 grey values from 0 to 255, and its
/// orientation, which the pixels alone do not show.
public struct FrameSignature: Equatable, Sendable {
    public static let side = 64
    /// The grid's cells are this many pixels a side, so a change that fills
    /// one cell counts however little of the screen it covers.
    public static let cell = 8

    public let pixels: [UInt8]
    public let orientation: ScreenOrientation

    public init(pixels: [UInt8], orientation: ScreenOrientation) {
        precondition(pixels.count == Self.side * Self.side, "a signature has 64 by 64 pixels")
        self.pixels = pixels
        self.orientation = orientation
    }

    /// image drawn at 64 by 64 in grey.
    public static func pixels(of image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: side * side)
        pixels.withUnsafeMutableBytes { raw in
            let context = CGContext(
                data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            context?.interpolationQuality = .medium
            context?.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return pixels
    }

    /// How much other differs: over the whole signature and in its most
    /// changed cell, as mean absolute grey differences.
    public func change(from other: FrameSignature) -> ChangeEvidence {
        let cells = Self.side / Self.cell
        var cellTotals = [Int](repeating: 0, count: cells * cells)
        var total = 0
        for y in 0..<Self.side {
            for x in 0..<Self.side {
                let index = y * Self.side + x
                let difference = abs(Int(pixels[index]) - Int(other.pixels[index]))
                total += difference
                cellTotals[(y / Self.cell) * cells + x / Self.cell] += difference
            }
        }
        return ChangeEvidence(
            mean: Double(total) / Double(pixels.count),
            cell: Double(cellTotals.max() ?? 0) / Double(Self.cell * Self.cell),
            turned: orientation != other.orientation)
    }
}

/// Decides when the screen changed and has settled, from frames' signatures:
/// the change-gated part of a watched screen, apart from frames and analysis.
public struct ChangeGate: Sendable {
    public struct Thresholds: Codable, Equatable, Sendable {
        /// A mean grey difference that counts as a change.
        public var mean: Double
        /// A cell's grey difference that counts as a change.
        public var cell: Double
        /// Seconds without a change before the screen counts as settled.
        public var settle: Double
        /// Seconds after the first change at which the newest frame is taken
        /// anyway, while the screen goes on changing.
        public var longest: Double

        /// JPEG noise and a blinking cursor stay under these. A status bar's
        /// clock passes them once a minute.
        public init(mean: Double = 1.5, cell: Double = 12, settle: Double = 0.3, longest: Double = 2) {
            self.mean = mean
            self.cell = cell
            self.settle = settle
            self.longest = longest
        }

        func counts(_ change: ChangeEvidence) -> Bool { change.turned || change.mean >= mean || change.cell >= cell }
    }

    /// What the gate takes: the frame it decided on, and what led to it.
    public struct Decision: Equatable, Sendable {
        public let sequence: Int
        public let firstSequence: Int
        /// Frames that arrived between the first change and the decision.
        public let coalesced: Int
        /// Seconds from the first change to the decision.
        public let waited: Double
        /// How the frame differs from the last one taken. Nil for the first.
        public let change: ChangeEvidence?
        public let settled: Bool
    }

    public let thresholds: Thresholds
    private var taken: FrameSignature?
    private var previous: FrameSignature?
    private var newest: (sequence: Int, signature: FrameSignature)?
    private var firstChange: (sequence: Int, time: Double)?
    private var lastMotion: Double = 0
    private var coalesced = 0
    /// Frames no different from the last decision's, which start no change.
    public private(set) var unchanged = 0
    public private(set) var decisions = 0

    public init(thresholds: Thresholds = Thresholds()) { self.thresholds = thresholds }

    /// Takes a frame in. A still screen sends no frames, so time also passes
    /// through tick.
    public mutating func frame(_ signature: FrameSignature, sequence: Int, at time: Double) -> Decision? {
        if previous.map({ thresholds.counts(signature.change(from: $0)) }) ?? true { lastMotion = time }
        previous = signature
        newest = (sequence, signature)
        if let taken, !thresholds.counts(signature.change(from: taken)) { unchanged += 1 }
        if firstChange == nil, taken.map({ thresholds.counts(signature.change(from: $0)) }) ?? true {
            firstChange = (sequence, time)
            coalesced = 0
        }
        if firstChange != nil { coalesced += 1 }
        return tick(at: time)
    }

    /// The decision once the screen changed and then held still for the
    /// settle time, or changed for the longest time.
    public mutating func tick(at time: Double) -> Decision? {
        guard let first = firstChange, let newest else { return nil }
        let settled = time - lastMotion >= thresholds.settle
        guard settled || time - first.time >= thresholds.longest else { return nil }
        if let taken, !thresholds.counts(newest.signature.change(from: taken)) {
            // The screen changed and came back, as a flicker does.
            firstChange = nil
            return nil
        }
        let decision = Decision(
            sequence: newest.sequence, firstSequence: first.sequence, coalesced: coalesced,
            waited: time - first.time, change: taken.map { newest.signature.change(from: $0) }, settled: settled)
        taken = newest.signature
        firstChange = nil
        coalesced = 0
        decisions += 1
        return decision
    }
}
