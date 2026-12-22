import SwiftUI

struct PanelView: View {
    let snapshot: Snapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "bolt.fill").foregroundStyle(.green)
                Text("Jarvis Watt").font(.headline)
                Spacer()
                if let mode = snapshot?.power.powerMode, mode != missing {
                    Text(mode).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let snapshot {
                HStack(alignment: .top) {
                    big(snapshot.power.systemWatts.map { String(format: "%.0f W", $0) }, "whole Mac")
                    Spacer()
                    big(snapshot.server?.speed.map { String(format: "%.0f", $0) }, "tokens/s")
                    Spacer()
                    big(snapshot.efficiency.map { String(format: "%.2f", $0.whPer1kTokens) }, "Wh per 1,000")
                }
                if let note = note(snapshot) {
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                row("Model", snapshot.server?.model.map(modelLabel))
                row("Server", snapshot.server?.engine)
                Divider()
                row("Chip", watts(snapshot.power.socWatts))
                row("Graphics", watts(snapshot.power.gpuWatts))
                row("Adapter", watts(snapshot.power.adapterWatts))
                if let assist = snapshot.power.batteryAssist, assist >= 1 {
                    row("Battery helps with", watts(assist))
                }
            } else {
                Text("Reading sensors…").foregroundStyle(.secondary)
            }
        }
    }

    private func note(_ s: Snapshot) -> String? {
        guard let server = s.server else { return "No local model server found." }
        if !server.reportsSpeed { return "\(server.engine) does not report live speed. Run jarvis-watt bench to measure it." }
        return server.speed == nil ? "The model is not writing right now." : nil
    }

    private func watts(_ value: Double?) -> String? { value.map { String(format: "%.1f W", $0) } }

    private func big(_ value: String?, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value ?? "–").font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func row(_ name: String, _ value: String?) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary).fixedSize()
            Spacer()
            Text(value ?? missing).monospacedDigit().lineLimit(1).truncationMode(.middle).help(value ?? missing)
        }.font(.callout)
    }
}
