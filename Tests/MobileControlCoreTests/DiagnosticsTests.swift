import CoreGraphics
import Foundation
import ImageIO
import MobileControlKit
import UniformTypeIdentifiers
import XCTest

@testable import MobileControlCore

final class DiagnosticsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "mobile-control-diag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    func testACrashSummaryNamesTheExceptionAndTheCrashedThreadsTopFrames() throws {
        let report = """
            {"app_name":"FliteDeckPro","bundleID":"com.foreflight.FliteDeckPro","timestamp":"2026-11-24 13:49:32.00 -0600"}
            {"procName":"FliteDeckPro","exception":{"type":"EXC_BAD_ACCESS","signal":"SIGSEGV"},
             "termination":{"indicator":"Segmentation fault: 11"},"faultingThread":1,
             "threads":[{"frames":[{"imageIndex":0,"symbol":"idle"}]},
                        {"triggered":true,"frames":[{"imageIndex":1,"symbol":"-[Map draw]"},{"imageIndex":0,"imageOffset":64}]}],
             "usedImages":[{"name":"libsystem_kernel.dylib"},{"name":"FliteDeckPro"}]}
            """
        let file = directory.appending(path: "FliteDeckPro.ips")

        XCTAssertEqual(CrashReports.header(of: report)?.bundleID, "com.foreflight.FliteDeckPro")
        XCTAssertEqual(
            try CrashReports.summary(of: report, file: file),
            CrashSummary(
                file: file.path, process: "FliteDeckPro", time: "2026-11-24 13:49:32.00 -0600",
                exception: "EXC_BAD_ACCESS", signal: "SIGSEGV", reason: "Segmentation fault: 11",
                frames: ["FliteDeckPro  -[Map draw]", "libsystem_kernel.dylib  +64"]))
    }

    /// A step reads the log lines written since the last step: a line the
    /// stream has not finished waits for the next read.
    func testEachReadReturnsTheNewErrorsAndLeavesAPartialLine() throws {
        var session = SessionRecord(
            device: DiscoveredDevice(
                name: "Sim", identifier: "SIM", kind: .simulator, available: true, operatingSystemVersion: "27"),
            host: "127.0.0.1", port: 1, token: "t", pid: getpid(), directory: directory, started: Date())
        let log = AppLog.file("app", session: session)
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        func event(_ level: String, _ message: String) -> String {
            #"{"timestamp":"t","messageType":"\#(level)","subsystem":"","category":"net","eventMessage":"\#(message)"}"#
        }
        try Data(
            "Filtering the log data using \"process == app\"\n\(event("Error", "one"))\n\(event("Default", "fine"))\n"
                .appending(event("Fault", "two").dropLast(3)).utf8
        ).write(to: log)

        XCTAssertEqual(try AppLog.newErrors("app", session: &session).map(\.message), ["one"])
        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("o\"}\n".utf8))
        try handle.close()
        let errors = try AppLog.newErrors("app", session: &session)
        XCTAssertEqual(errors.map(\.message), ["two"])
        XCTAssertEqual(errors.first?.category, "net")
        XCTAssertNil(errors.first?.subsystem)
        XCTAssertEqual(try AppLog.newErrors("app", session: &session), [])
    }

    /// A relaunch logs the launch's errors again from a new container: the
    /// next result counts them and lists only the error no result listed.
    func testAResultListsOnlyTheErrorsNoEarlierResultListed() {
        func launch(_ container: String, _ messages: [String]) -> [LogLine] {
            let font =
                "FontParser could not open filePath /Users/me/Library/Developer/CoreSimulator/Devices/"
                + "3E573AD1-CA2F-4B61-8FB5-8C1397A09D7B/data/Containers/Bundle/Application/\(container)/App.app/A.ttf"
            let events = ([font, font] + messages).map {
                #"{"messageType":"Error","eventMessage":"\#($0)"}"#
            }
            return LogLine.folded(AppLog.errors(Data(events.joined(separator: "\n").utf8)))
        }
        var listed: Set<String> = []

        let first = AppLog.unlisted(
            launch("39156BA1-55E7-46F1-B5F0-36B8C71A0D91", ["token failed"]), listed: &listed, limit: 1)
        let second = AppLog.unlisted(
            launch("0A2B3C4D-55E7-46F1-B5F0-36B8C71A0D91", ["token failed", "map failed"]), listed: &listed,
            limit: 20)

        XCTAssertEqual(first.errors.map(\.message), ["FontParser could not open filePath <bundle>/App.app/A.ttf"])
        XCTAssertEqual(first.errors.map(\.count), [2])
        XCTAssertEqual(first.omitted, 1)
        XCTAssertEqual(second.errors.map(\.message), ["token failed", "map failed"])
        XCTAssertEqual(second.repeated, 2)
    }

    /// devicectl takes the app's arguments only after --, and simctl passes
    /// the app only the variables it prefixes with SIMCTL_CHILD_.
    func testAConsoleLaunchPassesTheArgumentsAndEnvironmentAsXCTestWould() throws {
        let launch = Launch(
            bundleIdentifier: "com.example.app", arguments: ["-flag", "value"], environment: ["B": "2", "A": "1"],
            console: true)
        let device = DiscoveredDevice(
            name: "iPad", identifier: "UDID", kind: .physical, available: true, operatingSystemVersion: "27")
        let simulator = DiscoveredDevice(
            name: "Sim", identifier: "SIM", kind: .simulator, available: true, operatingSystemVersion: "27")

        XCTAssertEqual(
            try AppConsole.command(launch, on: device),
            [
                "xcrun", "devicectl", "device", "process", "launch", "--console", "--terminate-existing", "--device",
                "UDID", "--environment-variables", #"{"A":"1","B":"2"}"#, "com.example.app", "--", "-flag", "value",
            ])
        XCTAssertEqual(
            try AppConsole.command(launch, on: simulator),
            [
                "/usr/bin/env", "SIMCTL_CHILD_A=1", "SIMCTL_CHILD_B=2", "xcrun", "simctl", "launch", "--console-pty",
                "--terminate-running-process", "SIM", "com.example.app", "-flag", "value",
            ])
    }

    /// launchd keeps an ended app's job, without a pid, and other apps' jobs
    /// share the prefix.
    func testASimulatorAppRunsOnlyWhenItsOwnJobHasAPid() {
        let jobs = """
            PID\tStatus\tLabel
            -\t0\tUIKitApplication:com.example.app[1a2b][rb-legacy]
            812\t0\tUIKitApplication:com.example.app.widget[3c4d][rb-legacy]
            """
        XCTAssertFalse(AppConsole.simulatorJobRuns("com.example.app", in: jobs))
        XCTAssertTrue(
            AppConsole.simulatorJobRuns(
                "com.example.app", in: jobs + "\n901\t0\tUIKitApplication:com.example.app[5e6f][rb-legacy]"))
    }

    /// A step reports the console lines since the previous step, and a line
    /// the app has not finished waits for the next read.
    func testEachConsoleReadReturnsTheNewLinesAndLeavesAPartialLine() throws {
        var session = SessionRecord(
            device: DiscoveredDevice(
                name: "Sim", identifier: "SIM", kind: .simulator, available: true, operatingSystemVersion: "27"),
            host: "127.0.0.1", port: 1, token: "t", pid: getpid(), directory: directory, started: Date())
        XCTAssertEqual(try AppConsole.newLines("app", session: &session), [])
        let console = AppConsole.file("app", session: session)
        try FileManager.default.createDirectory(
            at: console.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("t1 [Tag] one\nt2 [Tag] t".utf8).write(to: console)

        XCTAssertEqual(try AppConsole.newLines("app", session: &session), ["t1 [Tag] one"])
        let handle = try FileHandle(forWritingTo: console)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("wo\n".utf8))
        try handle.close()
        XCTAssertEqual(try AppConsole.newLines("app", session: &session), ["t2 [Tag] two"])
        XCTAssertEqual(try AppConsole.newLines("app", session: &session), [])
    }

    /// xctrace's export writes each value once with an id, then refers to it.
    func testTheDeviceLogTableResolvesRefsAndSkipsMissingCells() throws {
        let xml = """
            <?xml version="1.0"?><trace-query-result><node><schema name="os-log"/>
            <row><event-time id="1" fmt="00:01.250.500">1</event-time><thread id="2" fmt="Main"/>
              <process id="3" fmt="FliteDeckPro (2332)"><pid id="4" fmt="2332"/></process>
              <event-type id="5" fmt="Error"/><format-string id="6" fmt="%s"/><sentinel/>
              <sentinel/><category id="7" fmt="auth"/><os-log-metadata id="8" fmt="token failed"/></row>
            <row><event-time id="9" fmt="01:00:02.000.000">2</event-time><thread ref="2"/><process ref="3"/>
              <event-type ref="5"/><format-string ref="6"/><sentinel/><subsystem id="10" fmt="com.example"/>
              <category ref="7"/><os-log-metadata ref="8"/></row>
            </node></trace-query-result>
            """
        let rows = try OSLogTable.rows(parsing: XMLParser(data: Data(xml.utf8)))

        XCTAssertEqual(
            rows,
            [
                DeviceLog.Row(
                    offset: 1.2505, process: "FliteDeckPro", level: "Error", subsystem: "", category: "auth",
                    message: "token failed"),
                DeviceLog.Row(
                    offset: 3602, process: "FliteDeckPro", level: "Error", subsystem: "com.example", category: "auth",
                    message: "token failed"),
            ])
    }

    /// The log's process column names the executable. A name that kept the
    /// bundle URL's extension or trailing slash would match no line.
    func testInstalledAppsNameTheirExecutablesByBundle() throws {
        let apps = Data(
            """
            {"result": {"apps": [
              {"bundleIdentifier": "com.apple.Preferences", "url": "file:///Applications/Preferences.app/"},
              {"bundleIdentifier": "com.apple.springboard", "url": "file:///System/Library/CoreServices/SpringBoard.app/"}
            ]}}
            """.utf8)

        XCTAssertEqual(
            try InstalledApps.executableNames(apps),
            ["com.apple.Preferences": "Preferences", "com.apple.springboard": "SpringBoard"])
    }

    /// Fails if the start step reaches xctrace with its variables unfilled,
    /// if the start step to play loses them, or if a secret goes on
    /// xctrace's command line.
    func testATraceLaunchesTheAppThatTheStartStepLaunchesOrThatDoesNotRun() throws {
        let planned = PlanRun(
            steps: [], variables: ["APP": "com.example.app", "MODE": "1", "PIN": "4242"], secrets: ["PIN"])
        let written = Launch(bundleIdentifier: "${APP}", arguments: ["-demo"], environment: ["MODE": "${MODE}"])
        let launched = try PlanTrace.target(
            startStep: Step(id: "launch", .launch(written), isPrologue: true), of: planned, runningPid: 412)
        XCTAssertEqual(
            launched.target,
            .launch(Launch(bundleIdentifier: "com.example.app", arguments: ["-demo"], environment: ["MODE": "1"])))
        XCTAssertEqual(launched.startStep.command, .activate(bundleIdentifier: "${APP}"))
        XCTAssertEqual(launched.startStep.id, "launch")
        XCTAssertEqual(
            PlanTrace.arguments(
                template: "Time Profiler", device: "iPad", output: URL(fileURLWithPath: "/run/trace.trace"),
                target: launched.target, notification: "started"
            ).suffix(6), ["--env", "MODE=1", "--launch", "--", "com.example.app", "-demo"])

        let secret = Launch(bundleIdentifier: "${APP}", arguments: ["-pin=${PIN}"])
        XCTAssertThrowsError(
            try PlanTrace.target(
                startStep: Step(id: "launch", .launch(secret), isPrologue: true), of: planned, runningPid: nil))

        let activate = Step(id: "activate", .activate(bundleIdentifier: "${APP}"), isPrologue: true)
        let attached = try PlanTrace.target(startStep: activate, of: planned, runningPid: 412)
        XCTAssertEqual(attached.target, .attach(pid: 412))
        XCTAssertEqual(attached.startStep, activate)
        let notRunning = try PlanTrace.target(startStep: activate, of: planned, runningPid: nil)
        XCTAssertEqual(notRunning.target, .launch(Launch(bundleIdentifier: "com.example.app")))
        XCTAssertEqual(notRunning.startStep, activate)
    }

    /// Fails if a span's offset from the trace's start loses its sign or its origin.
    func testTraceStepsPlaceEachSpanFromTheTracesStart() {
        let started = Date(timeIntervalSinceReferenceDate: 1000)
        let steps = TraceSteps(
            template: "Time Profiler", started: started,
            spans: [
                StepSpan(
                    id: "launch", action: "activate", status: .ok, prologue: true,
                    started: started.addingTimeInterval(0.75), ended: started.addingTimeInterval(2)),
                StepSpan(
                    id: "tap", action: "tap", status: .failed, prologue: false,
                    started: started.addingTimeInterval(2), ended: started.addingTimeInterval(2.5)),
            ]
        ).steps
        XCTAssertEqual(steps.map(\.start), [0.75, 2])
        XCTAssertEqual(steps.map(\.end), [2, 2.5])
        XCTAssertEqual(steps.map(\.prologue), [true, nil])
    }

    /// A crop is given in points: the screenshot's scale turns it into pixels.
    func testAModelImageCropsInPointsAndFitsTheLongEdge() throws {
        let png = try image(width: 400, height: 200)

        let cropped = try size(
            of: ModelImage.jpeg(png: png, crop: Frame(x: 10, y: 10, width: 50, height: 25), scale: 2))
        XCTAssertEqual(cropped.width, 100)
        XCTAssertEqual(cropped.height, 50)
        let scaled = try size(of: ModelImage.jpeg(png: png, longEdge: 100))
        XCTAssertEqual(scaled.width, 100)
        XCTAssertEqual(scaled.height, 50)
    }

    /// Fails if a ref's crop stops reading the element's frame from the step
    /// before the screenshot, or forgets the screen's scale.
    func testAScreenshotCropOnARefCropsToTheElementsFrameTimesTheScale() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        try image(width: 400, height: 200).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let crop = try ScreenshotCrop(ref: "e12", region: nil, longEdge: 0, type: .png)
        let element = ElementSnapshot(exists: true, hittable: true, frame: Frame(x: 10, y: 10, width: 50, height: 25))
        let report = Report(
            device: "device", artifacts: file.deletingLastPathComponent(),
            results: [
                StepResult(id: "exists", action: "exists", status: .ok, seconds: 0, output: .element(element)),
                StepResult(
                    id: "screenshot", action: "screenshot", status: .ok, seconds: 0,
                    output: .artifact(Artifact(fileExtension: "png", path: file.path, scale: 2))),
            ], videos: [])

        let cropped = try size(of: crop.image(from: report).image.data)
        XCTAssertEqual(cropped.width, 100)
        XCTAssertEqual(cropped.height, 50)
    }

    /// Fails when the mapping a model reads off a scaled or cropped screenshot
    /// stops leading back to the screen's points.
    func testAnEncodedScreenshotMapsItsPixelsToPoints() throws {
        let png = try image(width: 400, height: 200)
        let scaled = try ModelImage.encode(png: png, crop: nil, scale: 2, longEdge: 100, as: .jpeg).mapping
        XCTAssertEqual(
            scaled,
            ImageMapping(
                width: 100, height: 50, screen: .init(width: 200, height: 100), origin: Point(x: 0, y: 0),
                pointsPerPixel: 2))
        let cropped = try ModelImage.encode(
            png: png, crop: Frame(x: 10, y: 20, width: 100, height: 50), scale: 2, longEdge: 50, as: .jpeg
        ).mapping
        XCTAssertEqual(
            cropped,
            ImageMapping(
                width: 50, height: 25, screen: .init(width: 200, height: 100), origin: Point(x: 10, y: 20),
                pointsPerPixel: 2))
        let narrow = try ModelImage.encode(
            png: try image(width: 400, height: 800), crop: Frame(x: 100, y: 100, width: 5, height: 600), scale: 1,
            longEdge: 400, as: .jpeg
        ).mapping
        XCTAssertEqual(narrow.height, 400)
        XCTAssertEqual(narrow.pointsPerPixel, 1.5)
    }

    /// Fails if the thumbnail path stops turning the screen's size for a panel
    /// tagged as rotated, as the iPad's screenshots are in landscape.
    func testARotatedScreenshotMapsToTheUprightScreen() throws {
        let png = try image(width: 200, height: 400, orientation: 8)
        let mapping = try ModelImage.encode(png: png, crop: nil, scale: 2, longEdge: 100, as: .jpeg).mapping
        XCTAssertEqual(
            mapping,
            ImageMapping(
                width: 100, height: 50, screen: .init(width: 200, height: 100), origin: Point(x: 0, y: 0),
                pointsPerPixel: 2))
    }

    private func image(width: Int, height: Int, orientation: Int = 1) throws -> Data {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(
            destination, try XCTUnwrap(context.makeImage()),
            [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func size(of data: Data) throws -> (width: Int, height: Int) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return (image.width, image.height)
    }
}
