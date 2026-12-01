import CoreGraphics
import CoreText
import Foundation
import ImageIO
import MobileControlKit
import UniformTypeIdentifiers

/// The screenshot with boxes drawn over what the analysis found, each in its
/// kind's colour with its label, for a person or a model to check.
public enum VisionOverlay {
    public struct Box: Sendable {
        public let frame: Frame
        public let kind: MobileVisionElementKind
        public let label: String?

        public init(frame: Frame, kind: MobileVisionElementKind, label: String?) {
            self.frame = frame
            self.kind = kind
            self.label = label
        }
    }

    /// Each element labelled with its id, which names it in the analysis's JSON.
    public static func boxes(_ result: MobileVisionResult) -> [Box] {
        result.elements.map { Box(frame: $0.frame, kind: $0.kind, label: $0.id) }
    }

    public static func boxes(_ result: MobileVisionFindResult) -> [Box] {
        result.matches.map {
            Box(
                frame: $0.element.frame, kind: $0.element.kind, label: "#\($0.rank) \(String(format: "%.2f", $0.score))"
            )
        }
    }

    /// image, upright, with boxes drawn over it, as PNG.
    public static func png(_ image: CGImage, boxes: [Box]) throws -> Data {
        let width = image.width
        let height = image.height
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw MobileVisionError.invalid("cannot draw the overlay") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Boxes are in top-left pixels; CoreGraphics counts y from the bottom.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        let line = max(2, CGFloat(max(width, height)) / 600)
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, max(12, CGFloat(max(width, height)) / 90), nil)
        for box in boxes {
            let color = Self.color(box.kind)
            let rect = CGRect(x: box.frame.x, y: box.frame.y, width: box.frame.width, height: box.frame.height)
            context.setStrokeColor(color)
            context.setLineWidth(line)
            context.stroke(rect)
            guard let label = box.label, !label.isEmpty else { continue }
            let text = String(label.prefix(40))
            let attributed = CFAttributedStringCreate(
                nil, text as CFString,
                [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1)]
                    as CFDictionary)!
            let ctLine = CTLineCreateWithAttributedString(attributed)
            let bounds = CTLineGetImageBounds(ctLine, context)
            let tag = CGRect(
                x: rect.minX, y: max(0, rect.minY - bounds.height - line * 3), width: bounds.width + line * 4,
                height: bounds.height + line * 3)
            context.setFillColor(color)
            context.fill(tag)
            context.saveGState()
            // Text draws upward from its baseline, so flip back inside the tag.
            context.translateBy(x: tag.minX + line * 2, y: tag.maxY - line * 1.5)
            context.scaleBy(x: 1, y: -1)
            context.textPosition = .zero
            CTLineDraw(ctLine, context)
            context.restoreGState()
        }
        guard let drawn = context.makeImage() else { throw MobileVisionError.invalid("cannot draw the overlay") }
        let output = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { throw MobileVisionError.invalid("cannot encode the overlay") }
        CGImageDestinationAddImage(destination, drawn, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw MobileVisionError.invalid("cannot encode the overlay")
        }
        return output as Data
    }

    private static func color(_ kind: MobileVisionElementKind) -> CGColor {
        switch kind {
        case .text: CGColor(red: 0.1, green: 0.45, blue: 1, alpha: 0.9)
        case .control: CGColor(red: 0.1, green: 0.75, blue: 0.3, alpha: 0.9)
        case .icon: CGColor(red: 1, green: 0.55, blue: 0, alpha: 0.9)
        case .barcode: CGColor(red: 0.6, green: 0.2, blue: 0.9, alpha: 0.9)
        case .object: CGColor(red: 0.9, green: 0.8, blue: 0, alpha: 0.9)
        case .reference: CGColor(red: 1, green: 0.1, blue: 0.2, alpha: 0.9)
        }
    }
}
