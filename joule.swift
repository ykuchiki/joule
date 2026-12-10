// joule — how many joules did that answer cost?
// Reads the Apple Silicon energy counters (IOReport "Energy Model") without sudo,
// and reports the energy the whole SoC used while a local model answered.
//
//   joule chat [-m MODEL]            chat with an Ollama model; joules after every answer
//   joule ask  [-m MODEL] "prompt"   one question
//   joule run  -- COMMAND ARGS...    measure any command
//   joule watch                      live watts
//   joule channels                   raw counters (debug)
import Foundation
import IOKit

// MARK: - IOReport (private, but readable without root)

private let lib: UnsafeMutableRawPointer = {
    guard let h = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else {
        FileHandle.standardError.write("joule: cannot load IOReport (Apple Silicon Mac required)\n".data(using: .utf8)!)
        exit(1)
    }
    return h
}()
private func sym<T>(_ name: String, _ type: T.Type) -> T { unsafeBitCast(dlsym(lib, name)!, to: type) }
private let copyChannels = sym("IOReportCopyChannelsInGroup", (@convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?).self)
private let createSubscription = sym("IOReportCreateSubscription", (@convention(c) (UnsafeRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> OpaquePointer?).self)
private let createSamples = sym("IOReportCreateSamples", (@convention(c) (OpaquePointer?, CFMutableDictionary?, CFTypeRef?) -> Unmanaged<CFDictionary>?).self)
private let channelName = sym("IOReportChannelGetChannelName", (@convention(c) (CFDictionary) -> Unmanaged<CFString>?).self)
private let channelUnit = sym("IOReportChannelGetUnitLabel", (@convention(c) (CFDictionary) -> Unmanaged<CFString>?).self)
private let channelValue = sym("IOReportSimpleGetIntegerValue", (@convention(c) (CFDictionary, Int32) -> Int64).self)

/// Energy in joules, split by where it went. Counters are cumulative since boot.
struct Energy {
    var cpu = 0.0, gpu = 0.0, ane = 0.0, dram = 0.0, other = 0.0
    var total: Double { cpu + gpu + ane + dram + other }
    static func - (a: Energy, b: Energy) -> Energy {
        Energy(cpu: a.cpu - b.cpu, gpu: a.gpu - b.gpu, ane: a.ane - b.ane, dram: a.dram - b.dram, other: a.other - b.other)
    }
    static func + (a: Energy, b: Energy) -> Energy {
        Energy(cpu: a.cpu + b.cpu, gpu: a.gpu + b.gpu, ane: a.ane + b.ane, dram: a.dram + b.dram, other: a.other + b.other)
    }
}

// macOS 27 froze the named "Energy Model" counters for tools without a private entitlement.
// The AppleCLPC driver still serves the same totals under opaque report IDs, different per chip.
// IDs and table indices below come from macmon (MIT, github.com/vladkens/macmon, src/clpc.rs),
// which extracts them from Apple's firmware. Order: CPU, GPU, ANE, DRAM, DCS, whole chip.
private let clpcKeys: [String: [UInt64]] = [
    "com.apple.driver.AppleT6000CLPCv3": [0x4747_9059, 0x4519_bf1e, 0x9aaa_17f8, 0xd6ca_0cfb, 0x05ca_c729, 0x3c7a_f4b5],
    "com.apple.driver.AppleT6002CLPC": [0xb501_816b, 0x9e2c_3e8b, 0x14d5_a574, 0x7670_4b08, 0x2d7b_7fb2, 0xe16c_1380],
    "com.apple.driver.AppleT6020CLPC": [0xe301_cd75, 0x8f34_cc7a, 0x7415_fb0f, 0x2624_4bb6, 0x5f31_a20f, 0x9877_104c],
    "com.apple.driver.AppleT6022CLPC": [0x76f5_fd21, 0x9062_4499, 0x3c09_7307, 0xe8f2_ddf9, 0xfa86_5a91, 0xef56_ddf3],
    "com.apple.driver.AppleT6030CLPC": [0xbe03_a01a, 0x472d_6c9c, 0xb899_0c38, 0x2380_9c0f, 0xb594_4c6a, 0xd9ac_8450],
    "com.apple.driver.AppleT6031CLPC": [0xd81e_0084, 0x1085_f98b, 0x313a_3be1, 0x65ff_699d, 0x10cb_1f6a, 0xfc3f_ce99],
    "com.apple.driver.AppleT6032CLPC": [0xf4a2_1308, 0x85e8_0513, 0x63dc_8e25, 0x63dc_aae5, 0x8cc1_3c13, 0xfaa8_ecc3],
    "com.apple.driver.AppleT6041CLPC": [0x263c_f1f0, 0x22e4_cf59, 0x7849_fb5c, 0xfe93_2624, 0x8fc8_575c, 0xf708_48a3],
    "com.apple.driver.AppleT6050CLPC": [0xd3ab_60bb, 0x27cd_4ce5, 0x8c0f_1c59, 0xf3c8_1737, 0x3d89_affa, 0x958c_fda5],
    "com.apple.driver.AppleT6050dCLPC": [0x18b3_010e, 0xedec_a11a, 0x188b_d883, 0xa331_96f9, 0x0b3c_717e, 0x9ee7_9a95],
    "com.apple.driver.AppleT8103CLPCv3": [0x2cdd_31f2, 0x21be_cf42, 0x0667_fb81, 0xc0c2_0839, 0x31d3_e1e7, 0xd685_8d06],
    "com.apple.driver.AppleT8112CLPC": [0xb543_5137, 0x638d_9d52, 0xea08_9c36, 0x8b6e_0faa, 0x9a6e_145a, 0x824b_cad4],
    "com.apple.driver.AppleT8122CLPC": [0x54b5_1c99, 0xce2d_d9dc, 0x960a_fe2f, 0x0b96_41d3, 0x0d80_2b66, 0x9709_cb31],
    "com.apple.driver.AppleT8132CLPC": [0x4a85_4d94, 0x3b3e_3b79, 0x1ff4_a9ec, 0x9a44_d225, 0xe340_48d2, 0x6ab9_90d0],
    "com.apple.driver.AppleT8140CLPC": [0x9bf5_4436, 0xef70_589c, 0x569d_941b, 0x035f_5005, 0x5344_2391, 0x7f14_616c],
    "com.apple.driver.AppleT8142CLPC": [0x4370_8744, 0x6a01_0933, 0xbc5e_fdf0, 0xe136_33aa, 0x2b8d_7fec, 0xa65a_b9a8],
    "com.apple.driver.AppleT8152CLPC": [0x485d_4bfc, 0x1178_4654, 0x9380_c6bb, 0xe17c_13bf, 0x4e80_dc41, 0xf6ed_063b],
]
private let clpcIndices: [UInt64] = [16, 25, 24, 26, 27, 9]
private let clpcNames = ["CPU", "GPU", "ANE", "DRAM", "DCS", "CHIP"]

final class Meter {
    private let channels: CFMutableDictionary
    private let subscription: OpaquePointer?
    /// true when reading the CLPC reports (macOS 27), false when reading the named Energy Model channels
    let usesCLPC: Bool
    // Everything else on the SoC that the named counters expose (memory controller, display, media, always-on).
    private static let otherNames: Set<String> = ["AMCC", "DCS", "DISP", "DISPEXT", "ISP", "AVE", "MSR", "VDEC", "SOC_AON", "SOC_REST"]

    init() {
        let named = copyChannels("Energy Model" as CFString, nil, 0, 0, 0)!.takeRetainedValue()
        let dict = CFDictionaryCreateMutableCopy(nil, 0, named)!
        var clpc = false
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27, let list = Meter.clpcChannels() {
            (dict as NSMutableDictionary)["IOReportChannels"] = list
            clpc = true
        }
        usesCLPC = clpc
        channels = dict
        var out: Unmanaged<CFMutableDictionary>? = nil
        subscription = createSubscription(nil, channels, &out, 0, nil)
        if subscription == nil { fail("cannot subscribe to the energy counters") }
    }

    /// Channel descriptions for the CLPC energy reports of this Mac's chip, or nil if the chip is not in the table.
    private static func clpcChannels() -> NSMutableArray? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleCLPC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var driver: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(service, &driver) == 0,
              let bundle = IORegistryEntryCreateCFProperty(service, "CFBundleIdentifier" as CFString, nil, 0)?.takeRetainedValue() as? String,
              let keys = clpcKeys[bundle] else { return nil }
        // IOReportTypes.h: simple integer, power category, one element; unit nJ.
        let type: Int64 = 1 | (2 << 16) | (1 << 32)
        let unit: Int64 = (3 << 56) | (118 << 32)
        let list = NSMutableArray()
        for i in 0..<keys.count {
            let id = Int64(bitPattern: (clpcIndices[i] << 32) | keys[i])
            list.add(NSMutableDictionary(dictionary: [
                "DriverID": NSNumber(value: Int64(bitPattern: driver)),
                "DriverName": "AppleCLPC",
                "IOReportGroupName": "CLPC",
                "IOReportSubGroupName": "Energy Counters",
                "IOReportChannelInfo": ["IOReportChannelUnit": NSNumber(value: unit)],
                "LegendChannel": [NSNumber(value: id), NSNumber(value: type), clpcNames[i]],
            ]))
        }
        return list
    }

    /// name -> joules, for every subscribed channel
    func raw() -> [(String, Double)] {
        guard let s = createSamples(subscription, channels, nil)?.takeRetainedValue() as NSDictionary?,
              let items = s["IOReportChannels"] as? [NSDictionary] else { return [] }
        return items.map { item in
            let c = item as CFDictionary
            let name = channelName(c)?.takeUnretainedValue() as String? ?? "?"
            let unit = (channelUnit(c)?.takeUnretainedValue() as String? ?? "").trimmingCharacters(in: .whitespaces)
            let scale: Double = unit == "mJ" ? 1e-3 : unit == "uJ" || unit == "µJ" ? 1e-6 : unit == "nJ" ? 1e-9 : 1
            return (name, Double(channelValue(c, 0)) * scale)
        }
    }

    func read() -> Energy {
        var e = Energy(), chip = 0.0, dcs = 0.0
        for (name, j) in raw() {
            if usesCLPC {
                switch name {
                case "CPU": e.cpu = j
                case "GPU": e.gpu = j
                case "ANE": e.ane = j
                case "DRAM": e.dram = j
                case "DCS": dcs = j
                case "CHIP": chip = j
                default: break
                }
            } else if name == "CPU Energy" { e.cpu += j }
            else if name == "GPU Energy" { e.gpu += j }
            else if name == "ANE" { e.ane += j }
            else if name == "DRAM" { e.dram += j }
            else if Meter.otherNames.contains(name) { e.other += j }
        }
        // The chip total also covers parts with no counter of their own; it is never less than the named parts.
        if usesCLPC { e.other = max(dcs, chip - (e.cpu + e.gpu + e.ane + e.dram)) }
        return e
    }
}

// MARK: - Output

let tty = isatty(1) != 0
func dim(_ s: String) -> String { tty ? "\u{1B}[2m\(s)\u{1B}[0m" : s }
func bold(_ s: String) -> String { tty ? "\u{1B}[1m\(s)\u{1B}[0m" : s }
func yellow(_ s: String) -> String { tty ? "\u{1B}[33m\(s)\u{1B}[0m" : s }
func f(_ x: Double, _ d: Int = 1) -> String { String(format: "%.\(d)f", x) }
func joules(_ j: Double) -> String { j >= 1000 ? "\(f(j / 1000, 2)) kJ" : j >= 10 ? "\(f(j, 0)) J" : "\(f(j, 1)) J" }

/// One line that says what the answer cost.
func report(_ e: Energy, seconds: Double, idleWatts: Double, tokens: Int? = nil) {
    let net = max(0, e.total - idleWatts * seconds)
    var parts = ["\(joules(e.total))", "\(f(e.total / seconds)) W avg", "\(f(seconds)) s"]
    if let t = tokens, t > 0 { parts.insert("\(t) tokens · \(f(e.total / Double(t), 2)) J/token", at: 1) }  // tokens include the model's thinking
    print(yellow("⚡ " + bold(parts[0])) + yellow(" · " + parts.dropFirst().joined(separator: " · ")))
    print(dim("   CPU \(joules(e.cpu)) · GPU \(joules(e.gpu)) · ANE \(joules(e.ane)) · DRAM \(joules(e.dram)) · other \(joules(e.other))"))
    let mWh = e.total / 3.6
    print(dim("   \(joules(net)) above idle (\(f(idleWatts)) W) · \(f(mWh, mWh < 10 ? 2 : 0)) mWh · a 10 W LED bulb for \(f(e.total / 10)) s"))
}

func measureIdle(_ meter: Meter, seconds: Double = 1.0) -> Double {
    let a = meter.read(); Thread.sleep(forTimeInterval: seconds)
    return (meter.read() - a).total / seconds
}

// MARK: - Ollama

let ollama = ProcessInfo.processInfo.environment["OLLAMA_HOST"].map { $0.hasPrefix("http") ? $0 : "http://\($0)" } ?? "http://127.0.0.1:11434"

func fail(_ msg: String) -> Never { FileHandle.standardError.write("joule: \(msg)\n".data(using: .utf8)!); exit(1) }

/// The smallest installed model, so the default works on a laptop.
func defaultModel() async -> String {
    if let m = ProcessInfo.processInfo.environment["JOULE_MODEL"] { return m }
    guard let (data, _) = try? await URLSession.shared.data(from: URL(string: "\(ollama)/api/tags")!),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let models = obj["models"] as? [[String: Any]], !models.isEmpty else {
        fail("cannot reach Ollama at \(ollama). Start it with `ollama serve`, and pull a model.")
    }
    return models.min { ($0["size"] as? Int ?? 0) < ($1["size"] as? Int ?? 0) }!["name"] as! String
}

/// Streams one answer to stdout. Returns the answer, its token count and the seconds spent loading the model.
func answer(model: String, messages: [[String: String]]) async -> (text: String, tokens: Int, load: Double) {
    var req = URLRequest(url: URL(string: "\(ollama)/api/chat")!)
    req.httpMethod = "POST"; req.timeoutInterval = 3600
    req.httpBody = try! JSONSerialization.data(withJSONObject: ["model": model, "messages": messages, "stream": true])
    var text = "", tokens = 0, load = 0.0, thinking = false
    do {
        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 { fail("Ollama answered \(http.statusCode) for model \(model)") }
        for try await line in bytes.lines {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let msg = obj["message"] as? [String: Any] {
                if let t = msg["thinking"] as? String, !t.isEmpty {
                    if !thinking { thinking = true; if tty { print(dim("(thinking…)"), terminator: ""); fflush(stdout) } }
                }
                if let c = msg["content"] as? String, !c.isEmpty {
                    if thinking { thinking = false; if tty { print("\r\u{1B}[K", terminator: "") } }
                    text += c; print(c, terminator: ""); fflush(stdout)
                }
            }
            if obj["done"] as? Bool == true {
                tokens = obj["eval_count"] as? Int ?? 0
                load = Double(obj["load_duration"] as? Int ?? 0) / 1e9
            }
        }
    } catch { fail("request to Ollama failed: \(error.localizedDescription)") }
    print()
    return (text, tokens, load)
}

func ask(_ meter: Meter, model: String, messages: [[String: String]], idle: Double) async -> String {
    let e0 = meter.read(), t0 = Date()
    let r = await answer(model: model, messages: messages)
    let e = meter.read() - e0, dt = Date().timeIntervalSince(t0)
    report(e, seconds: dt, idleWatts: idle, tokens: r.tokens)
    if r.load > 0.5 { print(dim("   includes \(f(r.load)) s of loading the model into memory")) }
    return r.text
}

// MARK: - Commands

@main struct Joule {
    static func main() async {
        var args = Array(CommandLine.arguments.dropFirst())
        let cmd = args.isEmpty ? "help" : args.removeFirst()
        var model: String? = nil
        if let i = args.firstIndex(where: { $0 == "-m" || $0 == "--model" }), i + 1 < args.count {
            model = args[i + 1]; args.removeSubrange(i...i + 1)
        }
        let meter = Meter()

        switch cmd {
        case "ask":
            guard !args.isEmpty else { fail("usage: joule ask [-m MODEL] \"prompt\"") }
            var m = model ?? ""
            if m.isEmpty { m = await defaultModel() }
            let idle = measureIdle(meter)
            print(dim("\(m) · idle \(f(idle)) W"))
            _ = await ask(meter, model: m, messages: [["role": "user", "content": args.joined(separator: " ")]], idle: idle)

        case "chat":
            var m = model ?? ""
            if m.isEmpty { m = await defaultModel() }
            let idle = measureIdle(meter)
            print(dim("\(m) · idle \(f(idle)) W · empty line or Ctrl-D to quit"))
            var history: [[String: String]] = []
            var session = Energy(), turns = 0
            while true {
                print(bold("› "), terminator: ""); fflush(stdout)
                guard let line = readLine(), !line.trimmingCharacters(in: .whitespaces).isEmpty else { break }
                history.append(["role": "user", "content": line])
                let before = meter.read()
                let reply = await ask(meter, model: m, messages: history, idle: idle)
                session = session + (meter.read() - before); turns += 1
                history.append(["role": "assistant", "content": reply])
            }
            if turns > 0 { print(yellow("\n⚡ session: \(joules(session.total)) over \(turns) answer\(turns == 1 ? "" : "s")")) }

        case "run":
            if args.first == "--" { args.removeFirst() }
            guard !args.isEmpty else { fail("usage: joule run -- COMMAND ARGS...") }
            let idle = measureIdle(meter)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env"); p.arguments = args
            let e0 = meter.read(), t0 = Date()
            do { try p.run() } catch { fail("cannot run \(args[0]): \(error.localizedDescription)") }
            p.waitUntilExit()
            report(meter.read() - e0, seconds: Date().timeIntervalSince(t0), idleWatts: idle)
            exit(p.terminationStatus)

        case "watch":
            var prev = meter.read()
            while true {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let now = meter.read(), d = now - prev; prev = now
                print("\(f(d.total)) W   CPU \(f(d.cpu))  GPU \(f(d.gpu))  ANE \(f(d.ane))  DRAM \(f(d.dram))  other \(f(d.other))")
            }

        case "channels":
            let a = meter.raw(); try? await Task.sleep(nanoseconds: 2_000_000_000)
            print(meter.usesCLPC ? "source: AppleCLPC reports" : "source: Energy Model channels")
            for (x, y) in zip(a, meter.raw()) where meter.usesCLPC || y.1 - x.1 != 0 { print(x.0, f((y.1 - x.1) / 2, 3), "W", separator: "\t") }

        default:
            print("""
            joule — how many joules did that answer cost?

              joule chat [-m MODEL]            chat with an Ollama model; joules after every answer
              joule ask  [-m MODEL] "prompt"   one question
              joule run  -- COMMAND ARGS...    measure any command
              joule watch                      live watts
            """)
        }
    }
}
