import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import MobileControlKit
import UniformTypeIdentifiers
import XCTest

@testable import MobileVision

final class MatchingTests: XCTestCase {
    /// A wrong correlation sign or offset puts the match elsewhere; a wrong
    /// scale step misses the size.
    func testAReferenceIsFoundAtItsPlaceAndSize() throws {
        let reference = try icon(inverted: false)
        let screen = try self.screen(placing: reference, at: CGPoint(x: 300, y: 180), scale: 1.25)

        let matches = try TemplateMatcher().find(reference, in: screen)

        let best = try XCTUnwrap(matches.first)
        XCTAssertEqual(best.frame.x, 300, accuracy: 3)
        XCTAssertEqual(best.frame.y, 180, accuracy: 3)
        XCTAssertEqual(best.scale, 1.25, accuracy: 0.07)
        XCTAssertGreaterThan(best.score, 0.8)
        XCTAssertEqual(matches.count, 1, "the textured background must not match")
    }

    /// Scales that step past 1 match a crop of the same screen slightly too
    /// large, a few pixels off and with a lower score.
    func testAReferenceAtItsOwnSizeMatchesAtScaleOne() throws {
        let reference = try pattern(side: 300)
        let screen = try self.screen(placing: reference, at: CGPoint(x: 170, y: 90), scale: 1)

        let best = try XCTUnwrap(try TemplateMatcher().find(reference, in: screen).first)

        XCTAssertEqual(best.scale, 1)
        XCTAssertEqual(best.frame.x, 170)
        XCTAssertEqual(best.frame.y, 90)
        XCTAssertGreaterThan(best.score, 0.99)
    }

    /// Dark mode swaps light and dark. Without the absolute grey score the
    /// match would score below zero and be lost.
    func testAReferenceWithLightAndDarkSwappedIsFound() throws {
        let screen = try self.screen(placing: try icon(inverted: true), at: CGPoint(x: 120, y: 260), scale: 1)

        let best = try XCTUnwrap(try TemplateMatcher().find(try icon(inverted: false), in: screen).first)

        XCTAssertEqual(best.frame.x, 120, accuracy: 3)
        XCTAssertLessThan(best.grayScore, 0)
    }

    func testARegionLimitsTheSearch() throws {
        let reference = try icon(inverted: false)
        let screen = try self.screen(placing: reference, at: CGPoint(x: 300, y: 180), scale: 1)

        let outside = TemplateMatcher(
            configuration: TemplateMatchConfiguration(region: Frame(x: 0, y: 0, width: 250, height: 400)))

        XCTAssertEqual(try outside.find(reference, in: screen), [])
    }

    /// A comparison that scored the background instead of the reference's
    /// opaque pixels would pass any region.
    func testAComparisonTellsTheReferenceFromAnotherRegion() throws {
        let reference = try icon(inverted: false)
        let screen = try self.screen(placing: reference, at: CGPoint(x: 300, y: 180), scale: 1)
        let size = Double(reference.width)

        let same = try RegionComparator.compare(
            reference, in: screen, region: Frame(x: 300, y: 180, width: size, height: size))
        let other = try RegionComparator.compare(
            reference, in: screen, region: Frame(x: 40, y: 40, width: size, height: size))

        XCTAssertGreaterThan(same.score, 0.9)
        XCTAssertLessThan(other.score, 0.5)
        XCTAssertLessThan(same.colorDifference, other.colorDifference)
    }

    /// Fails if a reference of one shade returns no matches, which reads as
    /// "not on the screen", instead of an error.
    func testAReferenceWithoutDetailThrows() throws {
        let context = try bitmap(width: 96, height: 96, alpha: false)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
        let blank = try XCTUnwrap(context.makeImage())
        let screen = try self.screen(placing: blank, at: CGPoint(x: 100, y: 100), scale: 1)

        for attempt in [
            { _ = try TemplateMatcher().find(blank, in: screen) },
            {
                _ = try RegionComparator.compare(
                    blank, in: screen, region: Frame(x: 100, y: 100, width: 96, height: 96))
            },
        ] {
            XCTAssertThrowsError(try attempt()) { error in
                XCTAssertTrue(error.localizedDescription.contains("no detail"), error.localizedDescription)
            }
        }
    }

    func testAQRCodeReadsAsABarcodeWithItsPayload() throws {
        let filter = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data("mobile-control".utf8), forKey: "inputMessage")
        let code = try XCTUnwrap(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let image = try XCTUnwrap(CIContext().createCGImage(code.padded(), from: code.padded().extent))
        let url = FileManager.default.temporaryDirectory.appending(path: "mobile-vision-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try write(image, to: url)

        let result = try MobileVisionAnalyzer(
            configuration: MobileVisionConfiguration(detectsControls: false, detectsIcons: false, detectsBarcodes: true)
        ).analyze(imageAt: url)

        let barcode = try XCTUnwrap(result.elements.first { $0.kind == .barcode })
        XCTAssertEqual(barcode.label, "mobile-control")
        XCTAssertEqual(barcode.symbology, "QR")
    }

    // MARK: - Images

    /// A 48-point asymmetric glyph on transparency: a bar, a dot and a ring.
    private func icon(inverted: Bool) throws -> CGImage {
        let context = try bitmap(width: 48, height: 48, alpha: true)
        let ink = inverted ? CGColor(gray: 0.9, alpha: 1) : CGColor(gray: 0.1, alpha: 1)
        let paper = inverted ? CGColor(gray: 0.1, alpha: 1) : CGColor(gray: 0.9, alpha: 1)
        context.setFillColor(paper)
        context.fillEllipse(in: CGRect(x: 0, y: 0, width: 48, height: 48))
        context.setFillColor(ink)
        context.fill(CGRect(x: 8, y: 8, width: 8, height: 32))
        context.fillEllipse(in: CGRect(x: 26, y: 28, width: 12, height: 12))
        context.setStrokeColor(ink)
        context.setLineWidth(4)
        context.strokeEllipse(in: CGRect(x: 22, y: 6, width: 18, height: 18))
        return try XCTUnwrap(context.makeImage())
    }

    /// An opaque square of fine grey blocks, whose detail a match a few
    /// percent too large blurs.
    private func pattern(side: Int) throws -> CGImage {
        let context = try bitmap(width: side, height: side, alpha: false)
        var seed: UInt64 = 1
        for y in stride(from: 0, to: side, by: 6) {
            for x in stride(from: 0, to: side, by: 6) {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                context.setFillColor(gray: Double(seed >> 56) / 255, alpha: 1)
                context.fill(CGRect(x: x, y: y, width: 6, height: 6))
            }
        }
        return try XCTUnwrap(context.makeImage())
    }

    /// A 640 by 480 screen of mid-grey stripes with reference drawn at origin,
    /// in top-left pixels.
    private func screen(placing reference: CGImage, at origin: CGPoint, scale: Double) throws -> CGImage {
        let context = try bitmap(width: 640, height: 480, alpha: false)
        for stripe in 0..<64 {
            context.setFillColor(gray: stripe % 2 == 0 ? 0.45 : 0.55, alpha: 1)
            context.fill(CGRect(x: stripe * 10, y: 0, width: 10, height: 480))
        }
        let size = CGSize(width: Double(reference.width) * scale, height: Double(reference.height) * scale)
        context.draw(
            reference, in: CGRect(x: origin.x, y: 480 - origin.y - size.height, width: size.width, height: size.height))
        return try XCTUnwrap(context.makeImage())
    }

    private func bitmap(width: Int, height: Int, alpha: Bool) throws -> CGContext {
        try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue))
    }

    private func write(_ image: CGImage, to url: URL) throws {
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}

extension CIImage {
    /// The image on a white margin, which QR readers need.
    fileprivate func padded() -> CIImage {
        let margin = extent.insetBy(dx: -48, dy: -48)
        return composited(over: CIImage(color: .white).cropped(to: margin))
    }
}
