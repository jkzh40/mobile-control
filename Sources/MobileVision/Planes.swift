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

/// Normalized cross-correlation of a template with a window of an image,
/// over the template's mask. 0 for a window without detail.
func maskedCorrelation(
    _ image: Plane, at origin: (x: Int, y: Int), template: Plane, mask: Plane
) -> Float {
    var n: Float = 0
    var sumI: Float = 0
    var sumII: Float = 0
    var sumT: Float = 0
    var sumTT: Float = 0
    var sumIT: Float = 0
    for y in 0..<template.height {
        let imageRow = (origin.y + y) * image.width + origin.x
        let templateRow = y * template.width
        for x in 0..<template.width where mask.values[templateRow + x] > 0 {
            let i = image.values[imageRow + x]
            let t = template.values[templateRow + x]
            n += 1
            sumI += i
            sumII += i * i
            sumT += t
            sumTT += t * t
            sumIT += i * t
        }
    }
    return correlation(n: n, sumI: sumI, sumII: sumII, sumT: sumT, sumTT: sumTT, sumIT: sumIT)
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
