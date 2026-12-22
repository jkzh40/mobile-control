import SwiftUI

/// Loads one URL with URLSession when Load is tapped, and shows the status
/// and the body's first line. The URL is FETCH_URL from the launch
/// environment, or example.com. The session has no cache, so each load
/// reaches the server.
@main
struct FetchApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

private struct ContentView: View {
    let url = URL(string: ProcessInfo.processInfo.environment["FETCH_URL"] ?? "https://example.com/")!
    @State private var result = "Not loaded"

    var body: some View {
        VStack(spacing: 16) {
            Text(url.absoluteString).font(.headline)
            Button("Load") { Task { await load() } }
                .buttonStyle(.borderedProminent)
            Text(result).accessibilityIdentifier("result")
        }
        .padding(32)
    }

    private func load() async {
        result = "Loading"
        do {
            let (data, response) = try await URLSession(configuration: .ephemeral).data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let firstLine = String(decoding: data.prefix(200), as: UTF8.self).split(separator: "\n").first ?? ""
            result = "Status \(status), \(data.count) bytes: \(firstLine)"
        } catch {
            result = "Failed: \(error.localizedDescription)"
        }
    }
}
