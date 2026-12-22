import Combine
import QuartzCore
import SwiftUI

/// Shows the wall clock and the time zone, as an app reads them, twice a
/// second. Elapsed compares the seconds since launch by the wall clock with
/// CACurrentMediaTime, which the clock stand-in leaves alone. Significant
/// counts UIApplication.significantTimeChangeNotification.
@main
struct ClockApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

private struct ContentView: View {
    private static let launched = (date: Date(), media: CACurrentMediaTime())
    @State private var now = Date()
    @State private var significant = 0
    private let tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        let zone = TimeZone.current
        VStack(alignment: .leading, spacing: 16) {
            Text(Self.format(now, in: zone)).font(.largeTitle.monospacedDigit()).accessibilityIdentifier("date")
            Text(Self.describe(zone, at: now)).accessibilityIdentifier("zone")
            Text(
                String(
                    format: "Elapsed %.0f s by the wall clock, %.0f s by CACurrentMediaTime",
                    now.timeIntervalSince(Self.launched.date), CACurrentMediaTime() - Self.launched.media)
            ).accessibilityIdentifier("elapsed")
            Text("Significant time changes: \(significant)").accessibilityIdentifier("significant")
        }
        .padding(32)
        .onReceive(tick) { _ in now = Date() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            significant += 1
            now = Date()
        }
    }

    private static func format(_ date: Date, in zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    private static func describe(_ zone: TimeZone, at date: Date) -> String {
        let offset = zone.secondsFromGMT(for: date)
        let sign = offset < 0 ? "-" : "+"
        let summer = zone.isDaylightSavingTime(for: date) ? ", daylight saving time" : ""
        return "\(zone.identifier) UTC\(sign)\(String(format: "%02d:%02d", abs(offset) / 3600, abs(offset) % 3600 / 60))"
            + summer
    }
}
