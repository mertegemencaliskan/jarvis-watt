import Foundation

typealias Object = [String: Any]
let missing = "not available"
let defaultBase = "http://127.0.0.1:8000/v1"

func formatted(_ n: Double?, _ unit: String = "") -> String {
    guard let n, n.isFinite else { return missing }
    return String(format: "%.2f", n) + unit
}

func modelLabel(_ name: String) -> String {
    // Servers sometimes report a local file path instead of a model id. Never show the path.
    if name.hasPrefix("/") || name.hasPrefix("~") || name.contains("://") {
        return (name as NSString).lastPathComponent
    }
    return name
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

struct Server {
    var engine: String
    var model: String?
    var active: Int?
    var speed: Double?
    var reportsSpeed: Bool { active != nil }

    static func status(_ json: Object) -> Server? {
        let instance = json["instance"] as? Object
        let requests = json["active_requests"] as? [Object]
        let scheduler = json["scheduler"] as? Object
        let counts = ["prefilling", "decoding", "queued"].compactMap { scheduler?[$0] as? Int }
        var active = requests?.count ?? json["active_requests"] as? Int
        if !counts.isEmpty { active = max(active ?? 0, counts.reduce(0, +)) }
        guard instance != nil || active != nil else { return nil }
        let metrics = json["metrics"] as? Object
        let batch = metrics?["current_decode_batch"] as? Object
        var tps: Double?
        if let requests, requests.contains(where: { ["decode", "decoding"].contains($0["phase"] as? String ?? "") }),
           batch?["valid"] as? Bool == true {
            tps = batch?["tokens_per_second"] as? Double
        } else if (active ?? 0) > 0 {
            tps = json["live_tokens_per_second"] as? Double
        }
        return Server(engine: instance == nil ? "OpenAI-compatible" : "Splash",
                      model: instance?["model"] as? String ?? json["model"] as? String,
                      active: active, speed: tps.flatMap { $0 > 0 ? $0 : nil })
    }
}

struct Endpoint {
    let root: URL
    let api: URL
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpMaximumConnectionsPerHost = 64
        return URLSession(configuration: config)
    }()

    init(_ value: String) throws {
        guard let url = URL(string: value), ["http","https"].contains(url.scheme),
              url.host != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { throw Failure("Expected an HTTP(S) base URL") }
        root = url.lastPathComponent == "v1" ? url.deletingLastPathComponent() : url
        api = root.appendingPathComponent("v1")
    }

    func get(_ url: URL) async -> Object? {
        let request = URLRequest(url: url, timeoutInterval: 1)
        guard let (data, response) = try? await Self.session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? Object
    }

    func status() async -> Server? {
        guard let json = await get(root.appendingPathComponent("status")) else { return nil }
        return Server.status(json)
    }

    func probe() async -> Server? {
        let asked = ContinuousClock.now
        if let server = await status() { return server }
        if asked.duration(to: .now) > .milliseconds(900) { return nil }   // a hung server would hang on every other address too
        if let models = await get(root.appendingPathComponent("api/v0/models"))?["data"] as? [Object] {
            let pick = models.first { $0["state"] as? String == "loaded" } ?? models.first
            return Server(engine: "LM Studio", model: pick?["id"] as? String)
        }
        if let models = await get(root.appendingPathComponent("api/ps"))?["models"] as? [Object] {
            return Server(engine: "Ollama", model: models.first?["name"] as? String ?? models.first?["model"] as? String)
        }
        if let models = await get(api.appendingPathComponent("models"))?["data"] as? [Object] {
            return Server(engine: "OpenAI-compatible", model: models.first?["id"] as? String)
        }
        return nil
    }
}

func discover() async -> Server? {
    let env = ProcessInfo.processInfo.environment["JARVIS_WATT_URL"]
    let urls = env.map { [$0] } ?? [defaultBase, "http://127.0.0.1:11434", "http://127.0.0.1:1234"]
    var first: Server?
    for url in urls {
        guard let endpoint = try? Endpoint(url), let server = await endpoint.probe() else { continue }
        if server.speed != nil { return server }
        if first == nil || first?.model == nil { first = server }
    }
    return first
}

struct Snapshot {
    let power: PowerStatus
    let server: Server?
    var efficiency: PowerEfficiency? {
        computeEfficiency(watts: power.systemWatts, tokensPerSecond: server?.speed)
    }
    var rows: [(String, String)] {
        [("System", formatted(power.systemWatts, " W")),
         ("SoC", formatted(power.socWatts, " W")),
         ("GPU", formatted(power.gpuWatts, " W")),
         ("Adapter", formatted(power.adapterWatts, " W")),
         ("Battery assist", formatted(power.batteryAssist, " W")),
         ("Mode", power.powerMode),
         ("Engine", server?.engine ?? missing),
         ("Model", server?.model.map(modelLabel) ?? missing),
         ("Live speed", formatted(server?.speed, " tok/s")),
         ("Wh/1k", formatted(efficiency?.whPer1kTokens)),
         ("tok/W", formatted(efficiency?.tokensPerWatt))]
    }
}
