import Foundation

func log(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func jsonData(_ object: Object) throws -> Data {
    try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
}

let help = """
jarvis-watt \(appVersion) — whole-Mac power and local model throughput
  jarvis-watt status [--json]
  jarvis-watt doctor [--json]
  jarvis-watt bench --help
  jarvis-watt --version | --help
Set JARVIS_WATT_URL to select a server.
"""

func status(doctor: Bool, json: Bool) async throws {
    let sampler = PowerSampler()
    _ = sampler.sample()
    async let server = discover()
    try await Task.sleep(for: .milliseconds(500))
    let p = sampler.sample()
    let s = await server
    let snapshot = Snapshot(power: p, server: s)
    var result: Object = ["systemWatts": field(p.systemWatts), "socWatts": field(p.socWatts),
                          "gpuWatts": field(p.gpuWatts), "cpuWatts": field(p.cpuWatts),
                          "adapterWatts": field(p.adapterWatts), "adapterMaxWatts": field(p.adapterMaxWatts),
                          "batteryAssistWatts": field(p.batteryAssist), "powerMode": p.powerMode,
                          "engine": field(s?.engine), "model": field(s?.model.map(modelLabel)),
                          "tokensPerSecond": field(s?.speed), "whPer1k": field(snapshot.efficiency?.whPer1kTokens),
                          "tokensPerWatt": field(snapshot.efficiency?.tokensPerWatt)]
    var diagnostics = [String: String]()
    if doctor {
        diagnostics = ["macModel": macModel(), "telemetry": p.telemetrySource ?? missing,
                       "ioReport": p.cpuWatts != nil || p.gpuWatts != nil ? "available" : missing,
                       "server": s == nil ? "Check JARVIS_WATT_URL or start a local server" : "reachable",
                       "requestCounts": s?.active == nil ? missing : "available",
                       "energy": p.systemWatts == nil ? "Whole-Mac sensor unavailable" : "available"]
        result["diagnostics"] = diagnostics
    }
    if json {
        print(String(decoding: try jsonData(result), as: UTF8.self))
    } else {
        for (key, value) in snapshot.rows + diagnostics.sorted(by: { $0.key < $1.key }) {
            print("\(key)  \(value)")
        }
    }
}

#if !TESTING
@main
struct CLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        let rest = Array(args.dropFirst())
        do {
            switch args.first {
            case nil, "--help": print(help)
            case "--version": print(appVersion)
            case "status", "doctor":
                guard rest.isEmpty || rest == ["--json"] else { throw Failure(help) }
                try await status(doctor: args.first == "doctor", json: !rest.isEmpty)
            case "bench":
                if rest == ["--help"] { print(benchHelp); return }
                let options = try Options(rest)
                let endpoint = try Endpoint(options.url)
                let server = await endpoint.probe()
                guard let model = options.model ?? server?.model else { throw Failure("Specify --model and check --url") }
                try await Bench(options: options, endpoint: endpoint, model: model).run(server: server)
            default: throw Failure(help)
            }
        } catch {
            log("jarvis-watt: \(error)")
            exit(1)
        }
    }
}
#endif
