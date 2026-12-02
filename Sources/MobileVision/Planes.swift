import Accelerate
import CoreGraphics
import Foundation

/// One channel of an image as floats from 0 to 1, row by row from the top.
struct Plane {
    let width: Int
    let height: Int
    var values: [Float]

    init(width: Int, height: Int, values: [Float]) {
        self.width = width
        self.height = height
        self.values = values
    }

    init(width: Int, height: Int, repeating value: Float = 0) {
        self.init(width: width, height: height, values: [Float](repeating: value, count: width * height))
    }

    subscript(x: Int, y: Int) -> Float { values[y * width + x] }

    var sum: Float { vDSP.sum(values) }

    var squared: Plane { Plane(width: width, height: height, values: vDSP.square(values)) }

    /// Sobel gradient magnitude. Border pixels are 0.
    var edges: Plane {
        var output = Plane(width: width, height: height)
        guard width > 2, height > 2 else { return output }
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let gx =
                    self[x + 1, y - 1] + 2 * self[x + 1, y] + self[x + 1, y + 1] - self[x - 1, y - 1] - 2
                    * self[x - 1, y] - self[x - 1, y + 1]
                let gy =
                    self[x - 1, y + 1] + 2 * self[x, y + 1] + self[x + 1, y + 1] - self[x - 1, y - 1] - 2
                    * self[x, y - 1] - self[x + 1, y - 1]
                output.values[y * width + x] = (gx * gx + gy * gy).squareRoot()
            }
        }
        return output
    }
}

/// An image's colour and alpha, drawn at a size. Colour is not premultiplied.
struct Pixels {
    let red: Plane
    let green: Plane
    let blue: Plane
    let alpha: Plane

    init(_ image: CGImage, width: Int, height: Int) {
        let count = width * height
        var bytes = [UInt8](repeating: 0, count: count * 4)
        bytes.withUnsafeMutableBytes { raw in
            let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var red = [Float](repeating: 0, count: count)
        var green = red
        var blue = red
        var alpha = red
        for index in 0..<count {
            let a = Float(bytes[index * 4 + 3]) / 255
            alpha[index] = a
            guard a > 0 else { continue }
            red[index] = min(1, Float(bytes[index * 4]) / 255 / a)
            green[index] = min(1, Float(bytes[index * 4 + 1]) / 255 / a)
            blue[index] = min(1, Float(bytes[index * 4 + 2]) / 255 / a)
        }
        self.red = Plane(width: width, height: height, values: red)
        self.green = Plane(width: width, height: height, values: green)
        self.blue = Plane(width: width, height: height, values: blue)
        self.alpha = Plane(width: width, height: height, values: alpha)
    }

    var width: Int { red.width }
    var height: Int { red.height }

    /// Rec. 601 luminance.
    var luminance: Plane {
        let values = (0..<red.values.count).map {
            0.299 * red.values[$0] + 0.587 * green.values[$0] + 0.114 * blue.values[$0]
        }
        return Plane(width: width, height: height, values: values)
    }

    /// 1 where the image is at least half opaque, else 0.
    var mask: Plane {
        Plane(width: width, height: height, values: alpha.values.map { $0 >= 0.5 ? 1 : 0 })
    }

    /// Throws when the opaque pixels' luminance is too flat to correlate: such
    /// a reference scores 0 everywhere, which reads as "not on the screen".
    func checkDetail(mask: Plane) throws {
        let gray = luminance
        var n: Float = 0
        var sum: Float = 0
        var sumSquares: Float = 0
        for index in mask.values.indices where mask.values[index] > 0 {
            n += 1
            sum += gray.values[index]
            sumSquares += gray.values[index] * gray.values[index]
        }
        if sumSquares - sum * sum / n <= flatVariance * n {
            throw MobileVisionError.invalid(
                "the reference image has no detail to match: its opaque pixels are one shade")
        }
    }
}

/// An image plane with its squares, and the running sums of both, so that
/// the sum over a box costs four reads.
struct SummedPlane {
    let plane: Plane
    let squared: Plane
    /// Row by row in width + 1 columns: the sum of the values above and left
    /// of each place. Double, since a box's sum is the difference of sums of
    /// most of the window, which Float would round.
    private let sums: [Double]
    private let squaredSums: [Double]

    init(_ plane: Plane) {
        self.plane = plane
        squared = plane.squared
        let stride = plane.width + 1
        var sums = [Double](repeating: 0, count: stride * (plane.height + 1))
        var squaredSums = sums
        for y in 0..<plane.height {
            var row: Double = 0
            var squaredRow: Double = 0
            for x in 0..<plane.width {
                let value = Double(plane.values[y * plane.width + x])
                row += value
                squaredRow += value * value
                sums[(y + 1) * stride + x + 1] = sums[y * stride + x + 1] + row
                squaredSums[(y + 1) * stride + x + 1] = squaredSums[y * stride + x + 1] + squaredRow
            }
        }
        self.sums = sums
        self.squaredSums = squaredSums
    }

    /// The sums of the values and of their squares in the box.
    func boxSums(x: Int, y: Int, width: Int, height: Int) -> (values: Double, squares: Double) {
        let stride = plane.width + 1
        func box(_ sums: [Double]) -> Double {
            sums[(y + height) * stride + x + width] - sums[y * stride + x + width] - sums[(y + height) * stride + x]
                + sums[y * stride + x]
        }
        return (box(sums), box(squaredSums))
    }
}

/// A template over its mask, with the template's sums, for the normalized
/// cross-correlation with an image at many places.
struct MaskedTemplate {
    let width: Int
    let height: Int
    private let mask: [Float]
    private let masked: [Float]
    private let n: Float
    private let sumT: Float
    private let sumTT: Float
    /// Whether every pixel counts, so that the image's sums under the
    /// template are box sums.
    private let isOpaque: Bool

    init(_ template: Plane, mask: Plane) {
        width = template.width
        height = template.height
        self.mask = mask.values
        masked = vDSP.multiply(template.values, mask.values)
        n = mask.sum
        sumT = vDSP.sum(masked)
        sumTT = vDSP.sum(vDSP.multiply(masked, template.values))
        isOpaque = mask.values.allSatisfy { $0 == 1 }
    }

    /// The correlation with image at each place of the template's top left
    /// in columns × rows from the image's top left, row by row. 0 where
    /// image has no detail.
    func correlations(with image: SummedPlane, columns: Int, rows: Int) -> [Float] {
        let sumIT = sums(of: masked, over: image.plane, columns: columns, rows: rows)
        let sumI: [Float]
        let sumII: [Float]
        if isOpaque {
            var values = [Float](repeating: 0, count: columns * rows)
            var squares = values
            for y in 0..<rows {
                for x in 0..<columns {
                    let box = image.boxSums(x: x, y: y, width: width, height: height)
                    values[y * columns + x] = Float(box.values)
                    squares[y * columns + x] = Float(box.squares)
                }
            }
            sumI = values
            sumII = squares
        } else {
            sumI = sums(of: mask, over: image.plane, columns: columns, rows: rows)
            sumII = sums(of: mask, over: image.squared, columns: columns, rows: rows)
        }
        return (0..<(columns * rows)).map {
            MobileVision.correlation(n: n, sumI: sumI[$0], sumII: sumII[$0], sumT: sumT, sumTT: sumTT, sumIT: sumIT[$0])
        }
    }

    /// The sum of weights times image under the template at each place. Each
    /// template row correlates with an image row at every column in one
    /// vDSP_conv call, rather than one dot product a place.
    private func sums(of weights: [Float], over image: Plane, columns: Int, rows: Int) -> [Float] {
        var result = [Float](repeating: 0, count: columns * rows)
        var row = [Float](repeating: 0, count: columns)
        weights.withUnsafeBufferPointer { weights in
            image.values.withUnsafeBufferPointer { values in
                result.withUnsafeMutableBufferPointer { result in
                    row.withUnsafeMutableBufferPointer { row in
                        for y in 0..<rows {
                            let sums = result.baseAddress! + y * columns
                            for templateY in 0..<height {
                                vDSP_conv(
                                    values.baseAddress! + (y + templateY) * image.width, 1,
                                    weights.baseAddress! + templateY * width, 1, row.baseAddress!, 1,
                                    vDSP_Length(columns), vDSP_Length(width))
                                vDSP_vadd(sums, 1, row.baseAddress!, 1, sums, 1, vDSP_Length(columns))
                            }
                        }
                    }
                }
            }
        }
        return result
    }
}

/// A window whose variance is below this, per pixel, is flat: a correlation
/// with it means nothing.
let flatVariance: Float = 1e-4

func correlation(n: Float, sumI: Float, sumII: Float, sumT: Float, sumTT: Float, sumIT: Float) -> Float {
    guard n > 1 else { return 0 }
    let varianceI = sumII - sumI * sumI / n
    let varianceT = sumTT - sumT * sumT / n
    guard varianceI > flatVariance * n, varianceT > flatVariance * n else { return 0 }
    return max(-1, min(1, (sumIT - sumI * sumT / n) / (varianceI * varianceT).squareRoot()))
}
