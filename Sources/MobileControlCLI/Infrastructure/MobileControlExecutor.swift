import Foundation
import MobileControlProtocol

struct MobileControlExecutionResult {
    let status: Int32
    let outputDirectory: URL
    let resultBundle: URL
    let screenshots: [URL]
    let videos: [URL]
    let report: [String: Any]?
}

struct MobileControlExecutor {
    static let scheme = "MobileControl"
    static let testTarget = "MobileControlUITests"
    static let testIdentifier =
        "MobileControlUITests/MobileControlDriverTests/testRunPlan"

    let layout: ProjectLayout
    let device: String
    let team: String?

    func buildForTesting() throws -> URL {
        try FileManager.default.createDirectory(
            at: layout.derivedData,
            withIntermediateDirectories: true
        )

        var command = [
            "xcodebuild",
            "-project", layout.project.path,
            "-scheme", Self.scheme,
            "-destination", "id=\(device)",
            "-destination-timeout", "30",
            "-derivedDataPath", layout.derivedData.path,
            "-quiet",
            "-allowProvisioningUpdates",
            "-allowProvisioningDeviceRegistration",
        ]
        if let team, !team.isEmpty {
            command.append("DEVELOPMENT_TEAM=\(team)")
        }
        command.append("build-for-testing")

        writeError("building test runner for \(device)...")
        try ProcessRunner.run(command, currentDirectory: layout.root)

        let testRun = try newestTestRun()
        var cache = (try? loadBuildCache()) ?? [:]
        cache[device] = testRun.path
        try JSONEncoder.prettyPrinted.encode(cache).write(to: layout.buildCache)
        return testRun
    }

    func cachedTestRun() throws -> URL {
        let cache = try loadBuildCache()
        guard let path = cache[device] else {
            throw MobileControlError.message(
                "no cached build for \(device); omit --no-build for the first run"
            )
        }
        let candidate = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: candidate.path) else {
            throw MobileControlError.message(
                "cached build for \(device) is missing; omit --no-build to rebuild"
            )
        }
        return candidate
    }

    func execute(
        plan: AutomationPlan,
        noBuild: Bool,
        outputPath: String?,
        recordVideo: Bool = false
    ) throws -> Int32 {
        try executeDetailed(
            plan: plan,
            noBuild: noBuild,
            outputPath: outputPath,
            recordVideo: recordVideo,
            emitReport: true
        ).status
    }

    func executeDetailed(
        plan: AutomationPlan,
        noBuild: Bool,
        outputPath: String?,
        recordVideo: Bool = false,
        emitReport: Bool
    ) throws -> MobileControlExecutionResult {
        let source = try noBuild ? cachedTestRun() : buildForTesting()
        let patched = try inject(
            plan: plan,
            into: source,
            recordVideo: recordVideo
        )
        let output = try outputDirectory(explicit: outputPath)
        let resultBundle = output.appending(path: "Result.xcresult")
        if FileManager.default.fileExists(atPath: resultBundle.path) {
            try FileManager.default.removeItem(at: resultBundle)
        }

        let command = [
            "xcodebuild",
            "test-without-building",
            "-xctestrun", patched.path,
            "-destination", "id=\(device)",
            "-destination-timeout", "30",
            "-quiet",
            "-only-testing:\(Self.testIdentifier)",
            "-resultBundlePath", resultBundle.path,
        ]

        writeError("running plan on \(device)...")
        let result = try ProcessRunner.run(
            command,
            currentDirectory: layout.root,
            capture: !emitReport,
            check: false
        )
        if !emitReport, result.status != 0 {
            let diagnostic = [result.standardOutput, result.standardError]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            if !diagnostic.isEmpty { writeError(diagnostic) }
        }

        let attachments = output.appending(path: "attachments")
        if FileManager.default.fileExists(atPath: resultBundle.path) {
            try exportAttachments(from: resultBundle, to: attachments)
        }
        let media = try copyMediaArtifacts(from: attachments, to: output)
        var structuredReport = try findStructuredResults(in: attachments)
        if var report = structuredReport {
            report["artifacts"] = [
                "directory": output.path,
                "resultBundle": resultBundle.path,
                "screenshots": media.screenshots.map(\.path),
                "videos": media.videos.map(\.path),
            ]
            structuredReport = report
            if emitReport {
                let data = try JSONSerialization.data(
                    withJSONObject: report,
                    options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                )
                FileHandle.standardOutput.write(data)
                FileHandle.standardOutput.write(Data("\n".utf8))
            }
        } else {
            writeError(
                "no structured result attachment found; inspect \(resultBundle.path)"
            )
        }
        writeError("artifacts: \(output.path)")
        return MobileControlExecutionResult(
            status: result.status,
            outputDirectory: output,
            resultBundle: resultBundle,
            screenshots: media.screenshots,
            videos: media.videos,
            report: structuredReport
        )
    }

    func inject(
        plan: AutomationPlan,
        into source: URL,
        recordVideo: Bool = false
    ) throws -> URL {
        let planData = try JSONEncoder().encode(plan)
        let encoded = planData.base64EncodedString()
        let sourceData = try Data(contentsOf: source)
        let propertyList = try PropertyListSerialization.propertyList(
            from: sourceData,
            options: [],
            format: nil
        )
        let (patched, count) = patch(
            value: propertyList,
            plan: encoded,
            recordVideo: recordVideo
        )
        guard count > 0 else {
            throw MobileControlError.message(
                "could not find \(Self.testTarget) in Xcode's .xctestrun file"
            )
        }

        let destination = source.deletingLastPathComponent()
            .appending(path: "MobileControl-patched.xctestrun")
        let data = try PropertyListSerialization.data(
            fromPropertyList: patched,
            format: .binary,
            options: 0
        )
        try data.write(to: destination)
        return destination
    }

    private func patch(
        value: Any,
        plan: String,
        recordVideo: Bool
    ) -> (Any, Int) {
        if var dictionary = value as? [String: Any] {
            var count = 0
            if dictionary["BlueprintName"] as? String == Self.testTarget {
                var environment =
                    dictionary["EnvironmentVariables"]
                    as? [String: String] ?? [:]
                environment["MOBILE_CONTROL_PLAN_BASE64"] = plan
                dictionary["EnvironmentVariables"] = environment
                dictionary["UserAttachmentLifetime"] = "keepAlways"
                if recordVideo {
                    dictionary["PreferredScreenCaptureFormat"] = "screenRecording"
                    dictionary["SystemAttachmentLifetime"] = "keepAlways"
                }
                count += 1
            }
            for (key, child) in dictionary {
                let (newValue, childCount) = patch(
                    value: child,
                    plan: plan,
                    recordVideo: recordVideo
                )
                dictionary[key] = newValue
                count += childCount
            }
            return (dictionary, count)
        }
        if let array = value as? [Any] {
            var count = 0
            let patched = array.map { child -> Any in
                let (newValue, childCount) = patch(
                    value: child,
                    plan: plan,
                    recordVideo: recordVideo
                )
                count += childCount
                return newValue
            }
            return (patched, count)
        }
        return (value, 0)
    }

    private func newestTestRun() throws -> URL {
        let products = layout.derivedData
            .appending(path: "Build")
            .appending(path: "Products")
        let candidates = try FileManager.default.contentsOfDirectory(
            at: products,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ).filter {
            $0.pathExtension == "xctestrun" && $0.lastPathComponent != "MobileControl-patched.xctestrun"
        }.sorted {
            let left = try? $0.resourceValues(
                forKeys: [.contentModificationDateKey]
            ).contentModificationDate
            let right = try? $1.resourceValues(
                forKeys: [.contentModificationDateKey]
            ).contentModificationDate
            return (left ?? .distantPast) > (right ?? .distantPast)
        }
        guard let first = candidates.first else {
            throw MobileControlError.message(
                "Xcode succeeded but produced no .xctestrun file"
            )
        }
        return first
    }

    private func loadBuildCache() throws -> [String: String] {
        do {
            return try JSONDecoder().decode(
                [String: String].self,
                from: Data(contentsOf: layout.buildCache)
            )
        } catch {
            throw MobileControlError.message(
                "cannot read build cache; run without --no-build"
            )
        }
    }

    private func outputDirectory(explicit: String?) throws -> URL {
        let output: URL
        if let explicit {
            output =
                URL(
                    fileURLWithPath: explicit,
                    relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                ).standardizedFileURL
        } else {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            output = XDGDirectories.artifacts
                .appending(path: formatter.string(from: Date()))
        }
        try FileManager.default.createDirectory(
            at: output,
            withIntermediateDirectories: true
        )
        return output
    }

    private func exportAttachments(from resultBundle: URL, to output: URL) throws {
        if FileManager.default.fileExists(atPath: output.path) {
            try FileManager.default.removeItem(at: output)
        }
        _ = try ProcessRunner.run(
            [
                "xcrun", "xcresulttool", "export", "attachments",
                "--path", resultBundle.path,
                "--output-path", output.path,
            ],
            currentDirectory: layout.root,
            capture: true,
            check: false
        )
    }

    private func findStructuredResults(in directory: URL) throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: directory.path),
            let enumerator = FileManager.default.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey]
            )
        else {
            return nil
        }

        for case let file as URL in enumerator {
            guard file.lastPathComponent != "manifest.json" else { continue }
            guard let data = try? Data(contentsOf: file),
                let object = try? JSONSerialization.jsonObject(with: data),
                let dictionary = object as? [String: Any],
                dictionary["bundleIdentifier"] != nil,
                dictionary["results"] != nil
            else {
                continue
            }
            return dictionary
        }
        return nil
    }

    private func copyMediaArtifacts(
        from attachments: URL,
        to output: URL
    ) throws -> (screenshots: [URL], videos: [URL]) {
        guard FileManager.default.fileExists(atPath: attachments.path),
            let enumerator = FileManager.default.enumerator(
                at: attachments,
                includingPropertiesForKeys: [.isRegularFileKey]
            )
        else {
            return ([], [])
        }

        var screenshots: [URL] = []
        var videos: [URL] = []
        for case let file as URL in enumerator {
            let fileExtension = file.pathExtension.lowercased()
            let category: String
            let index: Int
            if ["png", "jpg", "jpeg", "heic"].contains(fileExtension) {
                category = "screenshot"
                index = screenshots.count
            } else if ["mp4", "mov", "m4v"].contains(fileExtension) {
                category = "recording"
                index = videos.count
            } else {
                continue
            }

            let suffix = index == 0 ? "" : "-\(index + 1)"
            let destination = output.appending(
                path: "\(category)\(suffix).\(fileExtension)"
            )
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: file, to: destination)
            if category == "screenshot" {
                screenshots.append(destination)
            } else {
                videos.append(destination)
            }
        }
        return (screenshots, videos)
    }
}
