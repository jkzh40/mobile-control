import Foundation

/// What see, find and waitScreen read, as text for an agent. Each element is
/// one line: id, kind, "label", @x,y,widthxheight in screenshot pixels, then
/// its confidence when below 1 and a barcode's symbology.
public enum CompactVision {
    public static func box(_ frame: Frame) -> String {
        "@\(Int(frame.x.rounded())),\(Int(frame.y.rounded())),\(Int(frame.width.rounded()))x"
            + "\(Int(frame.height.rounded()))"
    }

    public static func line(_ element: MobileVisionElement) -> String {
        var parts = [element.id, element.kind.rawValue]
        if let label = element.label { parts.append(quoted(label)) }
        parts.append(box(element.frame))
        if element.confidence < 1 { parts.append("confidence \(rounded(element.confidence))") }
        if let symbology = element.symbology { parts.append(symbology) }
        return parts.joined(separator: " ")
    }

    public static func text(_ result: MobileVisionResult, overlay: String?) -> String {
        lines([header(result.image, overlay: overlay)] + result.elements.map(line))
    }

    /// Each match with its rank, its score and its centre, where tapAt in
    /// pixels taps it.
    public static func text(_ result: MobileVisionFindResult, overlay: String?) -> String {
        var lines = [header(result.image, overlay: overlay)]
        if let query = result.query { lines.append("query \(quoted(query))") }
        if let reference = result.referenceImage { lines.append("reference \(reference)") }
        for match in result.matches {
            let center = match.element.center
            var line =
                "\(match.rank) score \(rounded(match.score)) center \(Int(center.x.rounded())),"
                + "\(Int(center.y.rounded())) \(Self.line(match.element))"
            if let template = match.template { line += " scale \(rounded(template.scale))" }
            lines.append(line)
        }
        if result.matches.isEmpty { lines.append("no matches") }
        return self.lines(lines)
    }

    public static func text(_ scene: ScreenScene) -> String {
        let provenance = scene.provenance
        var lines = [
            "scene \(scene.sequence) at \(rounded(scene.time)) s, \(provenance.settled ? "settled" : "not settled") "
                + "after \(rounded(provenance.waitedSeconds)) s, \(scene.orientation.rawValue)",
            "file \(scene.file)",
        ]
        if let totals = scene.totals { lines.append("\(totals)") }
        lines += (scene.analysis?.elements ?? []).map(line)
        return self.lines(lines)
    }

    private static func header(_ image: MobileVisionImage, overlay: String?) -> String {
        "image \(image.path) \(image.width)x\(image.height)" + (overlay.map { " overlay \($0)" } ?? "")
    }

    private static func quoted(_ text: String) -> String {
        "\"\(text.replacingOccurrences(of: "\n", with: " "))\""
    }

    private static func rounded(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    private static func lines(_ lines: [String]) -> String { lines.joined(separator: "\n") }
}
