import Accelerate
import CoreGraphics
import Foundation
import MobileControlKit

public struct TemplateMatchConfiguration: Sendable {
    /// The reference's size on the screen, from this times its own size.
    public var minimumScale: Double
    public var maximumScale: Double
    /// The lowest score a match returns, from 0 to 1.
    public var minimumScore: Double
    public var limit: Int
    /// Searches only inside this region, in screenshot pixels.
    public var region: Frame?

    public init(
        minimumScale: Double = 0.75, maximumScale: Double = 1.5, minimumScore: Double = 0.8, limit: Int = 10,
        region: Frame? = nil
    ) {
        self.minimumScale = minimumScale
        self.maximumScale = maximumScale
        self.minimumScore = minimumScore
        self.limit = limit
        self.region = region
    }
}

/// Finds a reference image on a screen, anywhere and at a range of sizes.
///
/// A coarse pass correlates the reference with a smaller copy of the screen
/// at each scale, by FFT, over the reference's opaque pixels. The best places
/// are then scored at full size, in luminance and in edges, in a few pixels
/// around each. Overlapping matches keep the best.
public struct TemplateMatcher: Sendable {
    /// The reference's smaller side at the coarse pass's smallest scale.
    /// Smaller loses the reference's detail.
    static let coarseTemplateSide = 24.0
    /// Each scale is this much larger than the last. Wider steps miss a match
    /// between them at the coarse pass.
    static let scaleStep = 1.08
    /// A coarse score below this is not refined.
    static let coarseThreshold: Float = 0.5
    /// The most places refined per search.
    static let refinements = 32
    /// Matches that overlap more than this keep the better one.
    static let overlapLimit = 0.3

    public let configuration: TemplateMatchConfiguration

    public init(configuration: TemplateMatchConfiguration = .init()) { self.configuration = configuration }

    public func find(_ reference: CGImage, in screen: CGImage) throws -> [TemplateMatch] {
        guard configuration.minimumScale > 0, configuration.maximumScale >= configuration.minimumScale else {
            throw MobileVisionError.invalid("the scale range must be above 0 and run upward")
        }
        let referencePixels = Pixels(reference, width: reference.width, height: reference.height)
        guard referencePixels.mask.sum >= 16 else {
            throw MobileVisionError.invalid("the reference image has fewer than 16 opaque pixels")
        }
        try referencePixels.checkDetail(mask: referencePixels.mask)
        let shortSide = Double(min(reference.width, reference.height))
        let region = try searchRegion(screen)
        guard
            let cropped = screen.cropping(
                to: CGRect(x: region.x, y: region.y, width: region.width, height: region.height))
        else { throw MobileVisionError.invalid("the search region is outside the screen") }

        let scales = Self.scales(from: configuration.minimumScale, to: configuration.maximumScale).filter {
            Double(reference.width) * $0 <= region.width && Double(reference.height) * $0 <= region.height
        }
        guard !scales.isEmpty else { return [] }

        let coarse = try coarseCandidates(
            reference, in: cropped, scales: scales, shortSide: shortSide)
        var matches: [TemplateMatch] = []
        var templates: [Double: ScaledReference] = [:]
        for candidate in coarse {
            let width = Int((Double(reference.width) * candidate.scale).rounded())
            let height = Int((Double(reference.height) * candidate.scale).rounded())
            guard width >= 4, height >= 4, width <= cropped.width, height <= cropped.height else { continue }
            let template =
                templates[candidate.scale] ?? ScaledReference(reference, width: width, height: height)
            templates[candidate.scale] = template
            if let match = refine(candidate, template: template, screen: cropped),
                match.score >= configuration.minimumScore
            {
                matches.append(
                    TemplateMatch(
                        frame: Frame(
                            x: match.frame.x + region.x, y: match.frame.y + region.y, width: match.frame.width,
                            height: match.frame.height),
                        score: match.score, grayScore: match.grayScore, edgeScore: match.edgeScore,
                        scale: match.scale))
            }
        }
        var kept: [TemplateMatch] = []
        for match in matches.sorted(by: { $0.score > $1.score })
        where !kept.contains(where: { $0.frame.intersectionOverUnion(with: match.frame) > Self.overlapLimit }) {
            kept.append(match)
            if kept.count == configuration.limit { break }
        }
        return kept
    }

    /// The scales from smallest to largest, a step apart. When the range
    /// holds 1 the steps run from 1, so a reference cropped from the same
    /// screen matches at its own size.
    static func scales(from minimum: Double, to maximum: Double) -> [Double] {
        let tolerance = 1.0001
        let anchor = (minimum...maximum).contains(1) ? 1 : minimum
        var scales: [Double] = []
        var scale = anchor
        while scale >= minimum / tolerance {
            scales.insert(scale, at: 0)
            scale /= scaleStep
        }
        scale = anchor * scaleStep
        while scale <= maximum * tolerance {
            scales.append(scale)
            scale *= scaleStep
        }
        return scales
    }

    private func searchRegion(_ screen: CGImage) throws -> Frame {
        let bounds = Frame(x: 0, y: 0, width: Double(screen.width), height: Double(screen.height))
        guard let region = configuration.region else { return bounds }
        let x = max(0, region.x.rounded(.down))
        let y = max(0, region.y.rounded(.down))
        let clipped = Frame(
            x: x, y: y, width: min(bounds.width, region.maxX.rounded(.up)) - x,
            height: min(bounds.height, region.maxY.rounded(.up)) - y)
        guard clipped.width >= 4, clipped.height >= 4 else {
            throw MobileVisionError.invalid("the search region is outside the screen")
        }
        return clipped
    }

    struct Candidate {
        let scale: Double
        let x: Double
        let y: Double
        let score: Float
        let step: Double
    }

    /// The screen is shrunk so the reference keeps its detail at the smallest
    /// scale, then grown to fill the FFT's power-of-two size, which costs nothing more.
    private func coarseCandidates(_ reference: CGImage, in screen: CGImage, scales: [Double], shortSide: Double)
        throws -> [Candidate]
    {
        let wanted = min(1, Self.coarseTemplateSide / (shortSide * scales[0]))
        let fftWidth = Correlator.powerOfTwo(Int((Double(screen.width) * wanted).rounded(.up)))
        let fftHeight = Correlator.powerOfTwo(Int((Double(screen.height) * wanted).rounded(.up)))
        let factor = min(1, Double(fftWidth) / Double(screen.width), Double(fftHeight) / Double(screen.height))
        let width = max(1, Int(Double(screen.width) * factor))
        let height = max(1, Int(Double(screen.height) * factor))
        let image = Pixels(screen, width: width, height: height).luminance
        let correlator = Correlator(width: width, height: height)
        let imageSpectrum = correlator.spectrum(image)
        let squaredSpectrum = correlator.spectrum(
            Plane(width: width, height: height, values: vDSP.square(image.values)))

        var candidates: [Candidate] = []
        for scale in scales {
            let templateWidth = Int((Double(reference.width) * scale * factor).rounded())
            let templateHeight = Int((Double(reference.height) * scale * factor).rounded())
            guard templateWidth >= 4, templateHeight >= 4, templateWidth <= width, templateHeight <= height else {
                continue
            }
            let pixels = Pixels(reference, width: templateWidth, height: templateHeight)
            let mask = pixels.mask
            let template = pixels.luminance
            let masked = Plane(
                width: templateWidth, height: templateHeight, values: vDSP.multiply(template.values, mask.values))
            let n = mask.sum
            guard n >= 8 else { continue }
            let sumT = masked.sum
            let sumTT = vDSP.sum(vDSP.multiply(masked.values, template.values))
            let maskSpectrum = correlator.spectrum(mask)
            let sumI = correlator.correlate(imageSpectrum, maskSpectrum)
            let sumII = correlator.correlate(squaredSpectrum, maskSpectrum)
            let sumIT = correlator.correlate(imageSpectrum, correlator.spectrum(masked))
            let columns = width - templateWidth + 1
            let rows = height - templateHeight + 1
            var map = [Float](repeating: 0, count: columns * rows)
            for y in 0..<rows {
                for x in 0..<columns {
                    let index = y * correlator.paddedWidth + x
                    map[y * columns + x] = abs(
                        correlation(
                            n: n, sumI: sumI[index], sumII: sumII[index], sumT: sumT, sumTT: sumTT,
                            sumIT: sumIT[index]))
                }
            }
            candidates += peaks(map, columns: columns, rows: rows).map {
                Candidate(
                    scale: scale, x: Double($0.x) / factor, y: Double($0.y) / factor, score: $0.score,
                    step: 1 / factor)
            }
        }
        return Array(candidates.sorted { $0.score > $1.score }.prefix(Self.refinements))
    }

    /// Local maxima at or above the coarse threshold, best first, a few per scale.
    private func peaks(_ map: [Float], columns: Int, rows: Int) -> [(x: Int, y: Int, score: Float)] {
        var found: [(x: Int, y: Int, score: Float)] = []
        for y in 0..<rows {
            for x in 0..<columns {
                let score = map[y * columns + x]
                guard score >= Self.coarseThreshold else { continue }
                var isPeak = true
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx
                        let ny = y + dy
                        if nx >= 0, ny >= 0, nx < columns, ny < rows, map[ny * columns + nx] > score {
                            isPeak = false
                        }
                    }
                }
                if isPeak { found.append((x, y, score)) }
            }
        }
        return Array(found.sorted { $0.score > $1.score }.prefix(8))
    }

    struct ScaledReference {
        let gray: MaskedTemplate
        let edges: MaskedTemplate

        init(_ reference: CGImage, width: Int, height: Int) {
            let pixels = Pixels(reference, width: width, height: height)
            let luminance = pixels.luminance
            let mask = pixels.mask
            gray = MaskedTemplate(luminance, mask: mask)
            edges = MaskedTemplate(luminance.edges, mask: mask)
        }
    }

    /// The best full-size score within a coarse step of the candidate. Only
    /// the window around it is drawn at full size.
    private func refine(_ candidate: Candidate, template: ScaledReference, screen: CGImage) -> TemplateMatch? {
        let width = template.gray.width
        let height = template.gray.height
        let reach = Int(candidate.step.rounded(.up)) + 1
        let left = max(0, Int(candidate.x.rounded()) - reach)
        let top = max(0, Int(candidate.y.rounded()) - reach)
        let right = min(screen.width - width, Int(candidate.x.rounded()) + reach)
        let bottom = min(screen.height - height, Int(candidate.y.rounded()) + reach)
        guard left <= right, top <= bottom else { return nil }
        let windowWidth = right - left + width
        let windowHeight = bottom - top + height
        guard
            let region = screen.cropping(
                to: CGRect(x: left, y: top, width: windowWidth, height: windowHeight))
        else { return nil }
        let luminance = Pixels(region, width: windowWidth, height: windowHeight).luminance
        let window = SummedPlane(luminance)
        let windowEdges = SummedPlane(luminance.edges)
        let columns = right - left + 1
        let rows = bottom - top + 1
        let grays = template.gray.correlations(with: window, columns: columns, rows: rows)
        let edges = template.edges.correlations(with: windowEdges, columns: columns, rows: rows)
        var best: (x: Int, y: Int, gray: Float, edge: Float, score: Float)?
        for y in 0..<rows {
            for x in 0..<columns {
                let gray = grays[y * columns + x]
                let edge = edges[y * columns + x]
                let score = (abs(gray) + edge) / 2
                if score > best?.score ?? -1 { best = (x, y, gray, edge, score) }
            }
        }
        guard let best, best.score > 0 else { return nil }
        return TemplateMatch(
            frame: Frame(
                x: Double(left + best.x), y: Double(top + best.y), width: Double(width), height: Double(height)),
            score: Double(best.score), grayScore: Double(best.gray), edgeScore: Double(best.edge),
            scale: candidate.scale)
    }

}

/// Cross-correlation by FFT, over an image padded to powers of two. A
/// template's correlation is read only where the template lies inside the
/// image, which the padding keeps free of wrap-around.
final class Correlator {
    struct Spectrum {
        var real: [Float]
        var imaginary: [Float]
    }

    let paddedWidth: Int
    let paddedHeight: Int
    private let log2Width: vDSP_Length
    private let log2Height: vDSP_Length
    private let setup: FFTSetup
    /// The product of the last correlation, which the inverse transform overwrites.
    private var product: Spectrum

    static func powerOfTwo(_ value: Int) -> Int {
        var size = 1
        while size < value { size <<= 1 }
        return size
    }

    init(width: Int, height: Int) {
        paddedWidth = Self.powerOfTwo(width)
        paddedHeight = Self.powerOfTwo(height)
        log2Width = vDSP_Length(paddedWidth.trailingZeroBitCount)
        log2Height = vDSP_Length(paddedHeight.trailingZeroBitCount)
        setup = vDSP_create_fftsetup(max(log2Width, log2Height), FFTRadix(kFFTRadix2))!
        let count = paddedWidth * paddedHeight
        product = Spectrum(
            real: [Float](repeating: 0, count: count), imaginary: [Float](repeating: 0, count: count))
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func spectrum(_ plane: Plane) -> Spectrum {
        var real = [Float](repeating: 0, count: paddedWidth * paddedHeight)
        for y in 0..<plane.height {
            let source = y * plane.width
            real.replaceSubrange(
                (y * paddedWidth)..<(y * paddedWidth + plane.width), with: plane.values[source..<(source + plane.width)]
            )
        }
        var spectrum = Spectrum(real: real, imaginary: [Float](repeating: 0, count: real.count))
        transform(&spectrum, FFTDirection(kFFTDirection_Forward))
        return spectrum
    }

    /// The image's correlation with the kernel at each offset, row by row in
    /// the padded width. vDSP_zvmul only reads the spectra, so they are not
    /// copied, and the product reuses the correlator's buffer.
    func correlate(_ image: Spectrum, _ kernel: Spectrum) -> [Float] {
        let count = image.real.count
        // Moved out, not copied, so that its two buffers can be written at once.
        var product = Spectrum(real: [], imaginary: [])
        swap(&product, &self.product)
        defer { swap(&product, &self.product) }
        image.real.withUnsafeBufferPointer { imageReal in
            image.imaginary.withUnsafeBufferPointer { imageImaginary in
                kernel.real.withUnsafeBufferPointer { kernelReal in
                    kernel.imaginary.withUnsafeBufferPointer { kernelImaginary in
                        product.real.withUnsafeMutableBufferPointer { productReal in
                            product.imaginary.withUnsafeMutableBufferPointer { productImaginary in
                                var a = DSPSplitComplex(
                                    realp: UnsafeMutablePointer(mutating: kernelReal.baseAddress!),
                                    imagp: UnsafeMutablePointer(mutating: kernelImaginary.baseAddress!))
                                var b = DSPSplitComplex(
                                    realp: UnsafeMutablePointer(mutating: imageReal.baseAddress!),
                                    imagp: UnsafeMutablePointer(mutating: imageImaginary.baseAddress!))
                                var c = DSPSplitComplex(
                                    realp: productReal.baseAddress!, imagp: productImaginary.baseAddress!)
                                // conj(kernel) times image.
                                vDSP_zvmul(&a, 1, &b, 1, &c, 1, vDSP_Length(count), -1)
                            }
                        }
                    }
                }
            }
        }
        transform(&product, FFTDirection(kFFTDirection_Inverse))
        return vDSP.multiply(1 / Float(count), product.real)
    }

    private func transform(_ spectrum: inout Spectrum, _ direction: FFTDirection) {
        spectrum.real.withUnsafeMutableBufferPointer { real in
            spectrum.imaginary.withUnsafeMutableBufferPointer { imaginary in
                var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                vDSP_fft2d_zip(setup, &split, 1, 0, log2Width, log2Height, direction)
            }
        }
    }
}
