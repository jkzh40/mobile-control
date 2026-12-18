import CoreGraphics
import CoreText
import Foundation
import ImageIO
import MobileControlKit
import XCTest

@testable import MobileVision

final class MobileVisionTests: XCTestCase {
    func testAnalyzerRecognizesTextAndUsesTopLeftPixelCoordinates() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "mobile-vision-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeTestImage(text: "Sign In", to: url)

        let analyzer = MobileVisionAnalyzer(
            configuration: MobileVisionConfiguration(
                minimumTextHeight: 0.01, detectsControls: false, detectsIcons: false))
        let result = try analyzer.analyze(imageAt: url)
        let match = try XCTUnwrap(
            result.elements.first { MobileVisionTextMatcher.score(query: "Sign In", candidate: $0.label ?? "") > 0.8 })

        XCTAssertEqual(result.image.width, 800)
        XCTAssertEqual(result.image.height, 400)
        XCTAssertEqual(result.image.coordinateOrigin, "topLeft")
        XCTAssertEqual(match.kind, .text)
        XCTAssertGreaterThan(match.frame.x, 50)
        XCTAssertLessThan(match.frame.y, 250)
    }

    func testTextMatcherHandlesCaseDiacriticsAndFuzzyText() {
        XCTAssertEqual(MobileVisionTextMatcher.score(query: "settings", candidate: "Settings"), 1)
        XCTAssertEqual(MobileVisionTextMatcher.score(query: "resume", candidate: "Résumé"), 1)
        XCTAssertGreaterThan(MobileVisionTextMatcher.score(query: "sign in", candidate: "Sign In securely"), 0.8)
        XCTAssertLessThan(MobileVisionTextMatcher.score(query: "settings", candidate: "Continue"), 0.45)
    }

    /// Fails if containment goes back to characters, where OCR noise read as
    /// "e" or "x" matches any query holding that letter.
    func testTextMatcherContainsWholeWordsOnly() {
        for (query, candidate) in [("Zzyzx Qwerty", "E•:"), ("Zzyzx Qwerty", "x"), ("Continue", "ti")] {
            XCTAssertLessThan(MobileVisionTextMatcher.score(query: query, candidate: candidate), 0.45, candidate)
        }
        XCTAssertLessThan(MobileVisionTextMatcher.score(query: "art", candidate: "Start"), 0.92)
        XCTAssertEqual(MobileVisionTextMatcher.score(query: "in", candidate: "Sign In"), 0.92)
    }

    /// Agents parse see, find and compare results. Their frames and points
    /// are Kit's, so a change to Kit's coding would change this output too.
    func testAnElementsJSONKeepsItsShape() throws {
        let element = MobileVisionElement(
            id: "icon-1", kind: .icon, label: nil, confidence: 0.5, frame: Frame(x: 10, y: 20, width: 30, height: 40),
            normalizedFrame: Frame(x: 0.1, y: 0.2, width: 0.3, height: 0.4), sources: ["visionContour"])
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys

        XCTAssertEqual(
            String(decoding: try encoder.encode(element), as: UTF8.self),
            #"{"center":{"x":25,"y":40},"confidence":0.5,"frame":{"height":40,"width":30,"x":10,"y":20},"#
                + #""id":"icon-1","kind":"icon","normalizedFrame":{"height":0.4,"width":0.3,"x":0.1,"y":0.2},"#
                + #""sources":["visionContour"]}"#)
    }

    func testFrameIntersectionMetrics() {
        let first = Frame(x: 0, y: 0, width: 100, height: 100)
        let second = Frame(x: 50, y: 50, width: 100, height: 100)

        XCTAssertEqual(first.intersectionArea(with: second), 2_500)
        XCTAssertEqual(first.intersectionOverArea(of: second), 0.25)
        XCTAssertEqual(first.intersectionOverUnion(with: second), 2_500 / 17_500)

        let textLine = Frame(x: 0, y: 0, width: 200, height: 50)
        let glyphContour = Frame(x: 10, y: 10, width: 20, height: 20)
        XCTAssertEqual(textLine.intersectionOverArea(of: glyphContour), 1)
        XCTAssertEqual(glyphContour.intersectionOverArea(of: textLine), 0.04)
    }

    func testFindRanksTextMatches() {
        let elements = [
            element(id: "text-1", label: "General", y: 100),
            element(id: "text-2", label: "General Settings", y: 200),
            element(id: "text-3", label: "Privacy", y: 300),
        ]

        let found = MobileVisionAnalyzer.ranked(
            MobileVisionAnalyzer.textMatches("General", in: elements, minimumScore: 0.45), limit: 2)

        XCTAssertEqual(found.map(\.element.id), ["text-1", "text-2"])
        XCTAssertEqual(found.map(\.rank), [1, 2])
        XCTAssertEqual(found.first?.score, 1)
    }

    private func element(id: String, label: String, y: Double) -> MobileVisionElement {
        let frame = Frame(x: 10, y: y, width: 200, height: 40)
        return MobileVisionElement(
            id: id, kind: .text, label: label, confidence: 0.9, frame: frame,
            normalizedFrame: frame.normalized(imageWidth: 1200, imageHeight: 2600), sources: ["test"])
    }

    private func writeTestImage(text: String, to url: URL) throws {
        let width = 800
        let height = 400
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(
                "Helvetica" as CFString, 72, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.textPosition = CGPoint(x: 100, y: 160)
        CTLineDraw(line, context)

        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    /// Fails if a sweep's locale picks another language than its own for
    /// OCR, or sets languages for English, which Vision reads by default.
    func testALocaleReadsInVisionsLanguageForIt() {
        let supported = ["en-US", "de-DE", "pt-BR", "zh-Hans", "zh-Hant", "ar-SA", "ars-SA"]
        func languages(_ locale: String) -> [String] {
            MobileVisionAnalyzer.recognitionLanguages(forLocale: locale, supported: supported)
        }
        XCTAssertEqual(languages("de_DE"), ["de-DE", "en-US"])
        XCTAssertEqual(languages("pt_PT"), ["pt-BR", "en-US"])
        XCTAssertEqual(languages("zh_TW"), ["zh-Hant", "en-US"])
        XCTAssertEqual(languages("ar"), ["ar-SA", "en-US"])
        XCTAssertEqual(languages("en_GB"), [])
        XCTAssertEqual(languages("nl_NL"), [])
    }
}
