import Foundation
import MobileControlKit

/// Plan runs as JUnit XML, for a CI job: a testsuite per plan and a testcase
/// per step played, finally steps included. In a run with devices, a
/// testcase's name starts with its step's device.
public enum JUnitReport {
    public static func xml(_ runs: [(name: String, report: Report)]) -> String {
        var lines = [#"<?xml version="1.0" encoding="UTF-8"?>"#]
        let all = runs.flatMap(\.report.allResults)
        lines.append(
            #"<testsuites tests="\#(all.count)" failures="\#(all.count { $0.status == .failed })" "#
                + #"time="\#(seconds(all))">"#)
        for (name, report) in runs {
            let results = report.allResults
            lines.append(
                #"  <testsuite name="\#(escaped(name))" tests="\#(results.count)" "#
                    + #"failures="\#(results.count { $0.status == .failed })" "#
                    + #"skipped="\#(results.count { $0.status == .skipped })" time="\#(seconds(results))">"#)
            for result in results { lines += testcase(result, suite: name) }
            let suiteFiles = [report.artifacts] + report.videos + [report.trace].compactMap { $0 }
            lines.append("    <system-out>\(escaped(suiteFiles.joined(separator: "\n")))</system-out>")
            lines.append("  </testsuite>")
        }
        lines.append("</testsuites>")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func testcase(_ result: StepResult, suite: String) -> [String] {
        var lines = [
            #"    <testcase name="\#(escaped([result.device, result.id].compactMap { $0 }.joined(separator: ": ")))" classname="\#(escaped(suite))" "#
                + #"time="\#(seconds([result]))">"#
        ]
        let error = result.error ?? "\(result.action) failed"
        switch result.status {
        case .ok: break
        case .skipped: lines.append(#"      <skipped message="\#(escaped(error))"/>"#)
        case .failed:
            let detail =
                ([error] + (result.attempts ?? []).map { "earlier attempt: \($0)" }
                + [result.context?.tree].compactMap { $0 }).joined(separator: "\n")
            lines.append(
                #"      <failure message="\#(escaped(error))" type="\#(escaped(result.action))">"#
                    + "\(escaped(detail))</failure>")
        }
        let out =
            [result.measurement?.summary].compactMap { $0 } + files(of: result)
            + (result.logErrors ?? []).map { "log \($0.level): \($0.message)" }
        if !out.isEmpty { lines.append("      <system-out>\(escaped(out.joined(separator: "\n")))</system-out>") }
        lines.append("    </testcase>")
        return lines
    }

    private static func files(of result: StepResult) -> [String] {
        var files: [String?] = []
        switch result.output {
        case .artifact(let artifact)?: files.append(artifact.path)
        case .seen(_, let overlay)?, .found(_, let overlay)?, .compared(_, let overlay)?: files.append(overlay)
        case .layout(let report)?: files.append(report.overlay)
        case .screenCompared(let comparison)?:
            files += [comparison.wroteBaseline == true ? comparison.baseline : nil, comparison.actual, comparison.diff]
        default: break
        }
        files += [result.context?.screenshot, result.crash?.file]
        return files.compactMap { $0 }
    }

    private static func seconds(_ results: [StepResult]) -> String {
        String(format: "%.3f", results.reduce(0) { $0 + $1.seconds })
    }

    /// Escapes markup, and drops the control characters XML 1.0 cannot
    /// hold, which an app's log message may carry.
    private static func escaped(_ text: String) -> String {
        var escaped = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\"": escaped += "&quot;"
            case "\t", "\n", "\r": escaped.unicodeScalars.append(scalar)
            case _ where scalar.value < 0x20: break
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }
}
