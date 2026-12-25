import Foundation

var failures = 0
func check(_ name: String, _ ok: Bool) {
    print(ok ? "ok    \(name)" : "FAIL  \(name)")
    if !ok { failures += 1 }
}
func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 1e-6 } ?? false }
func fails(_ body: () throws -> Void) -> Bool { do { try body(); return false } catch { return true } }
func power(_ watts: Double?, _ mode: String = "Automatic") -> PowerStatus {
    PowerStatus(systemWatts: watts, socWatts: nil, cpuWatts: nil, gpuWatts: nil, adapterWatts: 90, batteryWatts: -5,
                adapterMaxWatts: 94, batteryPercent: 80, externalConnected: true, powerMode: mode, telemetrySource: nil)
}

// 72 W at 40 tok/s: 25 s per 1,000 tokens, 1,800 J, 0.5 Wh.
let e = computeEfficiency(watts: 72, tokensPerSecond: 40)
check("Wh per 1,000 tokens", near(e?.whPer1kTokens, 0.5))
check("tokens per watt", near(e?.tokensPerWatt, 40.0 / 72))
check("no speed, no efficiency", computeEfficiency(watts: 72, tokensPerSecond: nil) == nil)
check("zero speed, no efficiency", computeEfficiency(watts: 72, tokensPerSecond: 0) == nil)
check("missing value is words, not 0", formatted(nil, " W") == "not available")
check("battery assist is positive", near(power(80).batteryAssist, 5))

check("mode automatic", parseMode(" powermode            0\n") == "Automatic")
check("mode low", parseMode(" lowpowermode 0\n powermode 1\n") == "Low Power")
check("mode high", parseMode(" powermode 2") == "High Power")
check("mode on older Macs", parseMode(" lowpowermode 1") == "Low Power")
check("mode unknown", parseMode("sleep 1") == "not available")

let s = Stats([5, 1, 3, 2])
check("median, min, max", s?.median == 2.5 && s?.min == 1 && s?.max == 5)
check("no values, no stats", Stats([]) == nil)

var t = Trace(power(50), at: 0)
t.append(power(70), at: 1, mode: "Automatic")
t.append(power(70), at: 3, mode: "Automatic")
check("watts are averaged over time", near(t.watts, 200.0 / 3))
let good = Attempt(run: 1, lanes: 1, attempt: 1, trace: t, count: TokenCount(tokens: 300))
check("speed of one run", near(good.metrics["tokensPerSecond"], 100))
t.append(power(70, "Low Power"), at: 4, mode: "Automatic")
let bad = Attempt(run: 1, lanes: 1, attempt: 2, trace: t, count: TokenCount(tokens: 1))
check("a mode change makes a run invalid", t.invalid != nil && bad.metrics.isEmpty)
check("invalid runs stay out of the summary", near(summary([good, bad])["tokensPerSecond"]?.median, 100))
var gap = Trace(power(50), at: 0)
gap.append(power(nil), at: 1, mode: "Automatic")
check("a missing sensor gives no watts", gap.watts == nil)
var sleepGap = Trace(power(50), at: 0)
sleepGap.append(power(70), at: 1, mode: "Automatic")
sleepGap.append(power(70), at: 12, mode: "Automatic")
check("a sleep or sampling gap invalidates the run", sleepGap.invalid != nil && sleepGap.watts == nil)
var backwards = Trace(power(50), at: 2)
backwards.append(power(70), at: 1, mode: "Automatic")
check("a backward timestamp invalidates the run", backwards.invalid != nil && backwards.watts == nil)

check("other work is noticed", otherWorkRunning(idle: 97, load: 83) && !otherWorkRunning(idle: 14, load: 78) && !otherWorkRunning(idle: nil, load: 78))

var p = StreamParser()
do {
    _ = try p.consume(#"data: {"choices":[{"delta":{"content":"hello wor"}}]}"#)
    _ = try p.consume(#"data: {"choices":[{"delta":{},"finish_reason":"length"}]}"#)
    check("tokens estimated without usage", try p.result().tokens == 3 && p.result().estimated)
    _ = try p.consume(#"data: {"choices":[],"usage":{"completion_tokens":42}}"#)
    check("server usage wins", try p.result().tokens == 42 && !p.result().estimated)
    check("[DONE] ends the stream", try p.consume("data: [DONE]"))
} catch { check("stream parser: \(error)", false) }
check("a cut stream is an error", fails { _ = try StreamParser().result() })
check("a cut stream with partial usage is an error", fails {
    var q = StreamParser()
    _ = try q.consume(#"data: {"choices":[{"delta":{"content":"hi"}}],"usage":{"completion_tokens":5}}"#)
    _ = try q.result()
})
check("null error field in stream chunk is allowed", (try? {
    var q = StreamParser()
    _ = try q.consume(#"data: {"error":null,"choices":[{"delta":{"content":"hi"},"finish_reason":"stop"}]}"#)
    return try q.result().tokens == 1
}()) == true)
check("a server error is an error", fails { var q = StreamParser(); _ = try q.consume(#"data: {"error":"x"}"#) })

check("options", (try? Options(["--lanes", "1,4", "--runs", "2"]))?.lanes == [1, 4])
for wrong in [["--lanes", "0"], ["--lanes", "1,1"], ["--runs", "x"], ["--nope", "1"], ["--json"]] {
    check("refused: \(wrong.joined(separator: " "))", fails { _ = try Options(wrong) })
}
check("only http addresses", fails { _ = try Endpoint("file:///etc/passwd") })
check("no user name in the address", fails { _ = try Endpoint("http://a:b@localhost") })
check("local paths are hidden", modelLabel("/Users/someone/models/qwen-4bit") == "qwen-4bit")
check("model ids stay", modelLabel("mlx-community/qwen") == "mlx-community/qwen")

let live = Server.status(["instance": ["model": "m"], "active_requests": [["phase": "decode"]],
                          "metrics": ["current_decode_batch": ["valid": true, "tokens_per_second": 41.0]]])
check("live speed", live?.speed == 41 && live?.active == 1)
let idle = Server.status(["instance": ["model": "m"], "active_requests": [Object](),
                          "metrics": ["current_decode_batch": ["valid": true, "tokens_per_second": 41.0]]])
check("no live speed while idle", idle?.speed == nil && idle?.active == 0)

print(failures == 0 ? "All unit tests passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
