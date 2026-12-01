import Foundation
import MobileControlKit
import UniformTypeIdentifiers

/// A screenshot cropped to an element or a region and scaled down, as CLI
/// and MCP screenshot take it. The steps read the element's frame, when a ref
/// names one, and then capture the screen.
public struct ScreenshotCrop: Sendable {
    public var ref: String?
    /// In points.
    public var region: Frame?
    /// The long edge in pixels. 0 keeps the size.
    public var longEdge: Int
    public var type: UTType

    public init(ref: String?, region: Frame?, longEdge: Int, type: UTType) throws {
        guard ref == nil || region == nil else { throw MobileControlError.message("ref and region exclude each other") }
        guard longEdge >= 0 else { throw MobileControlError.message("the long edge must be 0 or more pixels") }
        self.ref = ref
        self.region = region
        self.longEdge = longEdge
        self.type = type
    }

    public var commands: [Command] { (ref.map { [.exists(ElementSelector(ref: $0))] } ?? []) + [.screenshot] }

    /// The screenshot the steps took, and its image cropped and scaled.
    /// report holds the results of commands, after any that start the app.
    public func image(from report: Report) throws -> (screenshot: String, image: Data) {
        guard report.succeeded, case .artifact(let artifact)? = report.results.last?.output,
            let path = artifact.path
        else { throw MobileControlError.message("the screenshot failed") }
        var crop = region
        if let ref {
            guard case .element(let element)? = report.results.dropLast().last?.output, element.exists,
                let frame = element.frame
            else { throw MobileControlError.message("no element \(ref) on the screen") }
            crop = frame
        }
        let png = try Data(contentsOf: URL(fileURLWithPath: path))
        let image = try ModelImage.encode(
            png: png, crop: crop, scale: artifact.scale ?? 1, longEdge: longEdge, as: type)
        return (path, image)
    }
}
