import SwiftUI

@MainActor
final class Monitor: ObservableObject {
    @Published var current: Snapshot?

    init() {
        Task.detached(priority: .utility) { [weak self] in
            let sampler = PowerSampler()
            while !Task.isCancelled {
                let server = await discover()
                let snapshot = Snapshot(power: sampler.sample(), server: server)
                await self?.publish(snapshot)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func publish(_ snapshot: Snapshot) { current = snapshot }
}

#if !SCREENSHOTS
@main
struct WattMenu: App {
    @StateObject private var monitor = Monitor()

    var body: some Scene {
        MenuBarExtra {
            VStack(alignment: .leading, spacing: 10) {
                PanelView(snapshot: monitor.current)
                Divider()
                Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
            .padding(14).frame(width: 300)
        } label: {
            if let watts = monitor.current?.power.systemWatts {
                if let cost = monitor.current?.efficiency?.whPer1kTokens {
                    Text(String(format: "%.0f W · %.2f Wh/1k", watts, cost))
                } else {
                    Text(String(format: "%.0f W", watts))
                }
            } else {
                Image(systemName: "bolt.fill").accessibilityLabel("Jarvis Watt")
            }
        }.menuBarExtraStyle(.window)
    }
}
#endif
