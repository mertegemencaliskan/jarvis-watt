import Foundation

let benchHelp = """
Usage: jarvis-watt bench [--url http://127.0.0.1:8000/v1] [--model ID]
                     [--lanes 1,2] [--runs 5] [--seconds 60] [--json FILE]
Measures current power mode only. Seconds is the minimum load time per setting
per run. Streams finish for usage accounting. Defaults to first detected model.
Keep other workloads stopped. Busy detection needs /status request counts.
"""

struct Options {
    var url = ProcessInfo.processInfo.environment["JARVIS_WATT_URL"] ?? defaultBase
    var model: String?
    var lanes = [1, 2]
    var runs = 5
    var seconds = 60
    var file: String?

    init(_ args: [String]) throws {
        var it = args.makeIterator()
        var seen = Set<String>()
        while let key = it.next() {
            guard let value = it.next(), !value.isEmpty, !value.hasPrefix("--"),
                  seen.insert(key).inserted else { throw Failure("Missing or duplicate value for \(key)") }
            switch key {
            case "--url": url = value
            case "--model": model = value
            case "--json": file = value
            case "--lanes":
                lanes = value.components(separatedBy: ",").map { Int($0) ?? 0 }
                guard lanes.allSatisfy({ (1...32).contains($0) }), Set(lanes).count == lanes.count
                else { throw Failure("Use unique lanes from 1 to 32") }
            case "--runs", "--seconds":
                guard let n = Int(value), (1...86400).contains(n) else { throw Failure("Invalid \(key)") }
                if key == "--runs" { runs = n } else { seconds = n }
            default: throw Failure("Unknown option \(key)")
            }
        }
    }
}

struct Stats {
    let min, median, max: Double

    init?(_ values: [Double]) {
        let sorted = values.filter(\.isFinite).sorted()
        guard let first = sorted.first, let last = sorted.last else { return nil }
        min = first
        max = last
        let n = sorted.count
        median = (sorted[(n - 1) / 2] + sorted[n / 2]) / 2
    }

    var json: Object { ["median": median, "min": min, "max": max] }
    var cell: String { "\(formatted(median)) (\(formatted(min))–\(formatted(max)))" }
}

func field<T>(_ value: T?) -> Any {
    if let value { return value }
    return missing
}

func macModel() -> String {
    var buffer = [CChar](repeating: 0, count: 128)
    var size = buffer.count
    guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return missing }
    return String(cString: buffer)
}

func now() -> Double { continuousSeconds() }

struct Trace {
    var start: Double
    var last: Double
    var seconds: Double { last - start }
    var joules: Double? = 0
    var previous: Double?
    var adapter: [Double] = []
    var samples = 0
    var invalid: String?
    var checked = true

    init(_ p: PowerStatus, at time: Double) {
        start = time
        last = time
        previous = p.systemWatts
        append(p, at: time, mode: p.powerMode)
    }

    mutating func append(_ p: PowerStatus, at time: Double, mode: String) {
        if mode != p.powerMode, invalid == nil { invalid = "power mode changed" }
        let dt = time - last
        if !dt.isFinite || dt < 0 || dt > 5 {
            if invalid == nil { invalid = "sampling gap" }
            joules = nil
        } else if let old = previous, let new = p.systemWatts {
            joules? += (old + new) / 2 * dt
        } else { joules = nil }
        previous = p.systemWatts
        if dt.isFinite, dt > 0 { last = time }
        samples += 1
        if let watts = p.adapterWatts { adapter.append(watts) }
    }

    var watts: Double? { seconds > 0 ? joules.map { $0 / seconds } : nil }
}

struct Attempt {
    let run, lanes, attempt: Int
    let trace: Trace
    let count: TokenCount

    var metrics: [String: Double] {
        guard trace.invalid == nil, trace.seconds > 0 else { return [:] }
        let speed = Double(count.tokens) / trace.seconds
        var m = ["tokensPerSecond": speed]
        m["systemWatts"] = trace.watts
        m["whPer1k"] = computeEfficiency(watts: trace.watts, tokensPerSecond: speed)?.whPer1kTokens
        m["adapterWatts"] = Stats(trace.adapter)?.median
        return m
    }

    var json: Object {
        var result: Object = ["run": run, "lanes": lanes, "attempt": attempt, "valid": trace.invalid == nil,
                              "busyChecked": trace.checked, "seconds": trace.seconds, "samples": trace.samples,
                              "tokens": count.tokens, "estimated": count.estimated]
        result["reason"] = trace.invalid
        for key in metricKeys { result[key] = field(metrics[key]) }
        return result
    }
}

// True when the Mac already drew a large share of the load power before the test began.
func otherWorkRunning(idle: Double?, load: Double?) -> Bool {
    guard let idle, let load, load > 0 else { return false }
    return idle > 0.5 * load
}

let metricKeys = ["tokensPerSecond", "systemWatts", "whPer1k", "adapterWatts"]

func summary(_ attempts: [Attempt]) -> [String: Stats] {
    var result = [String: Stats]()
    for key in metricKeys { result[key] = Stats(attempts.compactMap { $0.metrics[key] }) }
    return result
}

struct Bench {
    let options: Options
    let endpoint: Endpoint
    let model: String
    let sampler = PowerSampler()

    func load(lanes: Int, until deadline: Double) async throws -> TokenCount {
        try await withThrowingTaskGroup(of: TokenCount.self) { group in
            for lane in 0..<lanes {
                group.addTask {
                    var count = TokenCount()
                    var i = lane
                    repeat {
                        try Task.checkCancellation()
                        let prompt = prompts[i % prompts.count]
                        count.add(try await endpoint.stream(model: model, prompt: prompt))
                        i += 1
                    } while now() < deadline
                    return count
                }
            }
            var total = TokenCount()
            for try await result in group { total.add(result) }
            return total
        }
    }

    // Separate polling from sampling so a stalled HTTP response cannot delay sensor ticks.
    func watch(lanes: Int, load: Task<TokenCount, Error>) async -> (busy: Bool, checked: Bool) {
        var checked = true
        while !Task.isCancelled {
            let active = await endpoint.status()?.active
            if Task.isCancelled { break }
            if let active {
                if active > lanes {
                    load.cancel()
                    return (true, checked)
                }
            } else { checked = false }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return (false, checked)
    }

    func measure(lanes: Int, mode: String, duration: Int) async throws -> (Trace, TokenCount) {
        let active = await endpoint.status()?.active
        let initial = sampler.sample()
        var trace = Trace(initial, at: now())
        trace.checked = active != nil
        if (active ?? 0) > 0 { trace.invalid = "server busy" }
        if initial.powerMode != mode { trace.invalid = "power mode changed" }
        if trace.invalid != nil { return (trace, TokenCount()) }

        let deadline = trace.start + Double(duration)
        let work = Task {
            if lanes == 0 {
                try await Task.sleep(for: .seconds(duration))
                return TokenCount()
            }
            return try await load(lanes: lanes, until: deadline)
        }
        let watcher = Task { await watch(lanes: lanes, load: work) }
        let monitor = Task {
            var recording = trace
            var tick = recording.start
            while !Task.isCancelled {
                tick += 0.5
                do { try await Task.sleep(for: .seconds(max(0, tick - now()))) }
                catch { break }
                let p = sampler.sample()
                recording.append(p, at: now(), mode: mode)
                if recording.invalid != nil {
                    work.cancel()
                    break
                }
            }
            return recording
        }
        let result = await work.result
        let end = now()
        monitor.cancel()
        watcher.cancel()
        var recording = await monitor.value
        let check = await watcher.value
        recording.append(sampler.sample(), at: max(end, recording.last), mode: mode)
        var after = await endpoint.status()?.active
        if (after ?? 0) > 0 {
            // Our own finished request can stay listed for a moment.
            try? await Task.sleep(for: .milliseconds(700))
            after = await endpoint.status()?.active
        }
        recording.checked = recording.checked && check.checked && after != nil
        if recording.invalid == nil, check.busy || (after ?? 0) > 0 { recording.invalid = "server busy" }
        if recording.invalid != nil { return (recording, TokenCount()) }
        return (recording, try result.get())
    }

    func run(server: Server?) async throws {
        let initial = sampler.sample()
        let mode = initial.powerMode
        var idle: Trace?
        for attempt in 1...3 {
            let (trace, _) = try await measure(lanes: 0, mode: mode, duration: min(10, options.seconds))
            if trace.invalid == nil { idle = trace; break }
            log("Idle baseline \(attempt) invalid: \(trace.invalid!)")
            if attempt < 3 { try await Task.sleep(for: .seconds(2)) }
        }
        guard let idle else { throw Failure("Could not obtain an idle baseline") }
        log("Warming up (excluded)")
        _ = try await endpoint.stream(model: model, prompt: prompts[0], warmup: true)
        var attempts = [Attempt]()
        for run in 1...options.runs {
            for lanes in options.lanes.shuffled() {
                for index in 1...3 {
                    if !attempts.isEmpty { try await Task.sleep(for: .seconds(2)) }
                    log("Run \(run), lanes \(lanes), attempt \(index)")
                    let (trace, count) = try await measure(lanes: lanes, mode: mode, duration: options.seconds)
                    attempts.append(Attempt(run: run, lanes: lanes, attempt: index, trace: trace, count: count))
                    guard let reason = trace.invalid else { break }
                    log("Invalid: \(reason)")
                }
            }
        }
        let engine = server?.engine ?? "OpenAI-compatible"
        let mac = macModel()
        let name = modelLabel(model)
        let checked = idle.checked && attempts.allSatisfy { $0.trace.checked }
        let estimated = attempts.contains { $0.count.estimated }
        print("\(mac) · \(mode) · \(engine) · \(name) · idle \(formatted(idle.watts, " W"))")
        print("\nMedian (min–max), whole Mac. \(estimated ? "Includes estimated tokens." : "Server usage.")")
        let noisy = otherWorkRunning(idle: idle.watts, load: summary(attempts)["systemWatts"]?.median)
        if noisy { print("WARNING: the Mac was not idle before the test, so these watts include other work. Close it and measure again.") }
        if !checked { print("Other requests could not be ruled out (/status unavailable).") }
        print("\n| Lanes | Valid | tok/s | W | Wh/1k |")
        print("|---:|---:|---:|---:|---:|")
        var rows = [Object]()
        var incomplete = false
        for lanes in options.lanes {
            let valid = attempts.filter { $0.lanes == lanes && $0.trace.invalid == nil }
            let stats = summary(valid)
            if valid.count < options.runs { incomplete = true }
            let cells = metricKeys.prefix(3).map { stats[$0]?.cell ?? missing }
            print("| \(lanes) | \(valid.count)/\(options.runs) | \(cells.joined(separator: " | ")) |")
            var row: Object = ["lanes": lanes, "valid": valid.count]
            for key in metricKeys { row[key] = field(stats[key]?.json) }
            rows.append(row)
        }
        if let file = options.file {
            let report: Object = ["macModel": mac, "powerMode": mode, "engine": engine, "model": name,
                                  "adapterMaxWatts": field(initial.adapterMaxWatts), "idleWatts": field(idle.watts),
                                  "busyChecked": checked, "otherWorkRunning": noisy, "estimated": estimated, "runs": options.runs,
                                  "seconds": options.seconds, "attempts": attempts.map(\.json), "summary": rows]
            try jsonData(report).write(to: URL(fileURLWithPath: file), options: .atomic)
        }
        if incomplete { throw Failure("Some settings exhausted their retries") }
    }
}
