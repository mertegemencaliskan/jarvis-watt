// Draws the panel with example values for the README (compiled by scripts/screenshots.sh).
import SwiftUI

@main
struct Shots {
    @MainActor static func main() {
        let power = PowerStatus(systemWatts: 79.4, socWatts: 61.2, cpuWatts: nil, gpuWatts: 48.7, adapterWatts: 79.1, batteryWatts: 0,
                                adapterMaxWatts: 94, batteryPercent: 90, externalConnected: true, powerMode: "Automatic", telemetrySource: nil)
        let busy = Snapshot(power: power, server: Server(engine: "Splash", model: "Example-27B-4bit", active: 2, speed: 65))
        for scheme in [ColorScheme.light, .dark] {
            let view = PanelView(snapshot: busy).padding(16).frame(width: 300)
                .background(scheme == .dark ? Color(white: 0.14) : .white).clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(10).environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.cgImage else { exit(1) }
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
            try! png.write(to: URL(fileURLWithPath: "docs/panel-\(scheme == .dark ? "dark" : "light").png"))
        }
    }
}
