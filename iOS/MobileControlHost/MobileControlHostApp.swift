import SwiftUI

@main
struct MobileControlHostApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

private struct ContentView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "iphone.and.arrow.forward")
                .font(.system(size: 52))
            Text("Mobile Control")
                .font(.title.bold())
            Text(
                "This host carries the signed UI-test runner. Use the mobile-control CLI on your Mac to control a target app."
            )
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
        }
        .padding(32)
    }
}
