// Compile this file alongside the caller. Keep one PowerSampler per serial sampling loop.
// sample() blocks briefly for pmset. GPU/CPU deltas need two calls 0.2–3 s apart.
// Missing sensors are nil. Battery watts are signed (+ charging). Efficiency uses
// whole-system watts only. Pass current aggregate output tokens/s, nil when idle.
import Darwin
import Foundation
import IOKit
import IOKit.ps

private func num(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

private let clockEpoch = ContinuousClock.now
func continuousSeconds() -> Double {
    let c = clockEpoch.duration(to: .now).components
    return Double(c.seconds) + Double(c.attoseconds) * 1e-18
}

struct PowerStatus {
    let systemWatts, socWatts, cpuWatts, gpuWatts, adapterWatts, batteryWatts: Double?
    let adapterMaxWatts, batteryPercent: Int?
    let externalConnected: Bool?
    let powerMode: String
    let telemetrySource: String?

    var batteryAssist: Double? {
        guard externalConnected == true, batteryPercent != nil, let batteryWatts else { return nil }
        return max(0, -batteryWatts)
    }
}

struct PowerEfficiency {
    let whPer1kTokens, tokensPerWatt: Double
}

func computeEfficiency(watts: Double?, tokensPerSecond: Double?) -> PowerEfficiency? {
    guard let w = watts, let t = tokensPerSecond, w.isFinite, t.isFinite, w > 0, t > 0 else { return nil }
    let cost = w / t * (1000 / 3600)
    guard cost.isFinite, (t / w).isFinite else { return nil }
    return PowerEfficiency(whPer1kTokens: cost, tokensPerWatt: t / w)
}

final class PowerSampler {
    private let energy = EnergySampler()

    func sample() -> PowerStatus {
        let battery = readBattery()
        let tel = readTelemetry(external: battery?.external == true)
        let counters = energy?.sample()
        return PowerStatus(systemWatts: tel.systemWatts, socWatts: tel.socWatts,
                           cpuWatts: counters?.cpu, gpuWatts: counters?.gpu,
                           adapterWatts: tel.adapterWatts, batteryWatts: tel.batteryWatts,
                           adapterMaxWatts: tel.adapterMaxWatts, batteryPercent: battery?.percent,
                           externalConnected: battery?.external, powerMode: powerMode(),
                           telemetrySource: tel.source)
    }
}

private struct BatteryReading {
    var percent: Int?
    var charging = false
    var external = false
}

private func readBattery() -> BatteryReading? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return nil }
    var reading = BatteryReading(external: source == "AC Power" || source == "UPS Power")
    let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
    for source in sources {
        guard let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
              details["Type"] as? String == "InternalBattery" else { continue }
        if let current = num(details["Current Capacity"]), let maximum = num(details["Max Capacity"]),
           current.isFinite, maximum.isFinite, maximum > 0 {
            reading.percent = Int(min(100, max(0, (100 * current / maximum).rounded())))
        }
        reading.charging = details["Is Charging"] as? Bool == true
        break
    }
    return reading
}

private func powerMode() -> String {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
    task.arguments = ["-g"]
    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    guard (try? task.run()) != nil else { return "not available" }
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    task.waitUntilExit()
    return parseMode(output)
}

func parseMode(_ output: String) -> String {
    var legacy: String?
    for line in output.split(separator: "\n") {
        let fields = line.split { $0.isWhitespace || $0 == ":" }
        guard fields.count >= 2 else { continue }
        let mode = fields[1]
        if fields.first == "lowpowermode" {
            legacy = mode == "1" ? "Low Power" : mode == "0" ? "Automatic" : nil
        }
        guard fields.first == "powermode" else { continue }
        switch mode {
        case "0": return "Automatic"
        case "1": return "Low Power"
        case "2": return "High Power"
        default: break
        }
    }
    return legacy ?? "not available"
}

private func wattsInRange(_ value: Double?) -> Double? {
    guard let value, value.isFinite, (0...300).contains(value) else { return nil }
    return value
}

private func signedWattsInRange(_ value: Double?) -> Double? {
    guard let value, value.isFinite, (-300...300).contains(value) else { return nil }
    return value
}

private struct SMCPowerReading {
    var systemWatts: Double?    // PSTR: total system power draw
    var adapterWatts: Double?   // PDTR: DC-In adapter delivery
    var socWatts: Double?       // PHPC: SoC package power
    var thermalWatts: Double?   // PTHS: thermal subsystem power
    var anyWorked: Bool { systemWatts != nil || adapterWatts != nil || socWatts != nil }
}

// AppleSMC's user client uses an 80-byte SMCKeyData_t packet on Apple Silicon.
// Layout: key(0..3), vers(4..9), pad(10..11), pLimitData(12..27), keyInfo.dataSize(28..31),
// result(40), status(41), data8/command(42), bytes(48..79).
private func readSMCPower() -> SMCPowerReading {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
    guard service != 0 else { return SMCPowerReading() }
    defer { IOObjectRelease(service) }
    var connection: io_connect_t = 0
    guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else { return SMCPowerReading() }
    defer { IOServiceClose(connection) }

    let size = 80
    let keyInfoSizeOffset = 28
    let resultOffset = 40
    let commandOffset = 42
    let bytesOffset = 48

    func readFloatKey(_ fourCC: UInt32) -> Double? {
        var input = [UInt8](repeating: 0, count: size)
        var output = input
        func putWord(_ value: UInt32, at offset: Int) {
            withUnsafeBytes(of: value.littleEndian) { input.replaceSubrange(offset..<(offset + 4), with: $0) }
        }
        func call(_ operation: UInt8) -> Bool {
            input[commandOffset] = operation
            var count = size
            let status = input.withUnsafeBytes { request in
                output.withUnsafeMutableBytes { reply in
                    IOConnectCallStructMethod(connection, 2, request.baseAddress, size, reply.baseAddress, &count)
                }
            }
            return status == kIOReturnSuccess && count == size && output[resultOffset] == 0
        }
        putWord(fourCC, at: 0)
        guard call(9), output[keyInfoSizeOffset..<(keyInfoSizeOffset + 4)].elementsEqual([4, 0, 0, 0]) else { return nil }
        putWord(4, at: keyInfoSizeOffset)
        guard call(5) else { return nil }
        let bits = output[bytesOffset..<(bytesOffset + 4)].enumerated().reduce(UInt32(0)) {
            $0 | (UInt32($1.element) << (8 * $1.offset))
        }
        let watts = Double(Float(bitPattern: bits))
        return wattsInRange(watts)
    }

    var out = SMCPowerReading()
    out.systemWatts = readFloatKey(0x50535452)   // PSTR
    out.adapterWatts = readFloatKey(0x50445452)  // PDTR
    out.socWatts = readFloatKey(0x50485043)      // PHPC
    out.thermalWatts = readFloatKey(0x50544853)  // PTHS
    return out
}

private struct TelemetryReading {
    var systemWatts: Double?
    var socWatts: Double?
    var thermalWatts: Double?
    var adapterWatts: Double?
    var adapterMaxWatts: Int?
    var batteryWatts: Double?
    var source: String?
}

private func readTelemetry(external: Bool) -> TelemetryReading {
    let smc = readSMCPower()
    var out = TelemetryReading(
        systemWatts: smc.systemWatts,
        socWatts: smc.socWatts,
        thermalWatts: smc.thermalWatts,
        adapterWatts: external ? smc.adapterWatts : nil,
        adapterMaxWatts: nil,
        batteryWatts: nil,
        source: smc.anyWorked ? "smc" : nil
    )

    var regSystemW: Double?
    var regAdapterW: Double?
    var regBatteryW: Double?

    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    if service != 0 {
        defer { IOObjectRelease(service) }
        var registry: Unmanaged<CFMutableDictionary>?
        if IORegistryEntryCreateCFProperties(service, &registry, kCFAllocatorDefault, 0) == kIOReturnSuccess,
           let properties = registry?.takeRetainedValue() as? [String: Any] {
            let adapter = properties["AdapterDetails"] as? [String: Any]
            out.adapterMaxWatts = num(adapter?["Watts"]).flatMap { (1...300).contains($0) ? Int($0) : nil }
            let power = properties["PowerTelemetryData"] as? [String: Any]
            let battery = properties["BatteryData"] as? [String: Any]
            regAdapterW = wattsInRange(num(power?["SystemPowerIn"] ?? battery?["SystemPowerIn"]).map { $0 / 1000 })
            regSystemW = wattsInRange(num(power?["SystemLoad"] ?? battery?["SystemLoad"]).map { $0 / 1000 })
            if let bp = (power?["BatteryPower"] as? NSNumber)?.int64Value {
                regBatteryW = signedWattsInRange(Double(bp) / 1000)
            } else if let amp = (properties["InstantAmperage"] as? NSNumber)?.int64Value, let mv = num(properties["Voltage"]) {
                // InstantAmperage is signed mA (represented as UInt64 bits when negative on some macOS builds).
                let signedAmp = Double(amp)
                regBatteryW = signedWattsInRange(signedAmp * mv / 1_000_000)
            }
        }
    }

    if (out.systemWatts ?? 0) <= 0 {
        out.systemWatts = regSystemW.flatMap { $0 > 0 ? $0 : nil }
        out.source = out.systemWatts == nil ? nil : "iokit"
    }
    if external, out.adapterWatts == nil { out.adapterWatts = regAdapterW }
    if out.source == nil, (out.systemWatts != nil || out.adapterWatts != nil) { out.source = "iokit" }

    // Instantaneous battery net power: on AC, AppleSmartBattery PowerTelemetryData lags 15-30s in
    // BOTH directions (slow to show sudden bursts AND slow to clear past discharge after load drops).
    // Near the adapter ceiling (>= 80% rated adapter W), compute instant assist from PDTR - PSTR;
    // below the ceiling when live PDTR already covers PSTR, clear stale negative registry discharge.
    if external {
        let acFloor = Double(out.adapterMaxWatts ?? 94) * 0.80
        if let sys = smc.systemWatts, let ad = smc.adapterWatts, sys >= acFloor, sys > ad + 2.5 {
            out.batteryWatts = signedWattsInRange(ad - sys)
        } else if let sys = smc.systemWatts, let ad = smc.adapterWatts,
                  let rb = regBatteryW, rb < -2.0, sys < acFloor, ad >= sys - 2.0 {
            out.batteryWatts = signedWattsInRange(ad - sys)
        } else if let rb = regBatteryW {
            out.batteryWatts = rb
        } else if let sys = smc.systemWatts, let ad = smc.adapterWatts {
            out.batteryWatts = signedWattsInRange(ad - sys)
        }
    } else {
        out.batteryWatts = smc.systemWatts.map { -$0 } ?? regBatteryW
    }

    return out
}

private struct EnergyAPI {
    typealias CopyChannels = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    typealias Subscribe = @convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary,
        UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> UnsafeMutableRawPointer?
    typealias Capture = @convention(c) (UnsafeMutableRawPointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias Delta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias Label = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    typealias Counter = @convention(c) (CFDictionary, UnsafeMutableRawPointer?) -> Int64

    static let shared: EnergyAPI? = {
        guard let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW | RTLD_LOCAL) else { return nil }
        func load<T>(_ name: String, _: T.Type) -> T? { dlsym(library, name).map { unsafeBitCast($0, to: T.self) } }
        guard let copy = load("IOReportCopyChannelsInGroup", CopyChannels.self),
              let subscribe = load("IOReportCreateSubscription", Subscribe.self),
              let capture = load("IOReportCreateSamples", Capture.self),
              let delta = load("IOReportCreateSamplesDelta", Delta.self),
              let name = load("IOReportChannelGetChannelName", Label.self),
              let unit = load("IOReportChannelGetUnitLabel", Label.self),
              let value = load("IOReportSimpleGetIntegerValue", Counter.self) else {
            dlclose(library)
            return nil
        }
        return EnergyAPI(copy: copy, subscribe: subscribe, capture: capture, delta: delta,
                         name: name, unit: unit, value: value)
    }()

    var copy: CopyChannels
    var subscribe: Subscribe
    var capture: Capture
    var delta: Delta
    var name: Label
    var unit: Label
    var value: Counter
}

private final class EnergySampler {
    private let api: EnergyAPI
    private let subscription: CFTypeRef
    private let channels: CFMutableDictionary
    private var previous: (data: CFDictionary, uptime: TimeInterval)?
    private let units = ["j": 1.0, "joule": 1.0, "mj": 1e-3, "millijoule": 1e-3,
                         "uj": 1e-6, "µj": 1e-6, "μj": 1e-6, "microjoule": 1e-6,
                         "nj": 1e-9, "nanojoule": 1e-9]

    init?() {
        guard let api = EnergyAPI.shared,
              let reported = api.copy("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
              let requested = CFDictionaryCreateMutableCopy(nil, 0, reported) else { return nil }
        var subscribed: Unmanaged<CFMutableDictionary>?
        // IOReport owns the retained copy passed into subscription creation.
        _ = Unmanaged.passRetained(requested)
        guard let handle = api.subscribe(nil, requested, &subscribed, 0, nil) else { return nil }
        let subscription = Unmanaged<CFTypeRef>.fromOpaque(handle).takeRetainedValue()
        guard let channels = subscribed?.takeRetainedValue() else { return nil }
        self.api = api
        self.subscription = subscription
        self.channels = channels
    }

    func sample() -> (cpu: Double?, gpu: Double?) {
        let handle = Unmanaged.passUnretained(subscription).toOpaque()
        guard let latest = api.capture(handle, channels, nil)?.takeRetainedValue() else { return (nil, nil) }
        let uptime = continuousSeconds()
        let preceding = previous
        previous = (latest, uptime)
        guard let preceding else { return (nil, nil) }
        let elapsed = uptime - preceding.uptime
        guard (0.2...3).contains(elapsed),
              let change = api.delta(preceding.data, latest, nil)?.takeRetainedValue() as? [String: Any],
              let entries = change["IOReportChannels"] as? [NSDictionary] else { return (nil, nil) }

        var totals: [String: Double] = [:]
        var dies: [String: Double] = [:]
        for entry in entries {
            let channel = entry as CFDictionary
            guard let name = api.name(channel)?.takeUnretainedValue() as String?,
                  let key = ["CPU Energy", "GPU Energy"].first(where: { name.hasSuffix($0) }),
                  let unit = api.unit(channel)?.takeUnretainedValue() as String?,
                  let scale = units[unit.lowercased()] else { continue }
            let count = api.value(channel, nil)
            guard count > 0 else { continue }  // Some hosts expose counters that do not advance.
            let watts = Double(count) * scale / elapsed
            if name == key { totals[key] = watts }
            else if name.hasPrefix("DIE") { dies[key, default: 0] += watts }
        }
        return (wattsInRange(totals["CPU Energy"] ?? dies["CPU Energy"]),
                wattsInRange(totals["GPU Energy"] ?? dies["GPU Energy"]))
    }
}
