import Foundation
import IOKit

struct SensorValues {
    var cpu: Double? = nil, gpu: Double? = nil     // °C, the hottest sensor
    var battery: Double? = nil                     // °C, the warmest sensor of the battery
    var ssd: Double? = nil, wifi: Double? = nil    // °C, the built-in disk and next to the Wi-Fi chip
    var fans: [Double] = []                        // rpm, empty on a Mac without fans
    var power: Double? = nil                       // W, the whole Mac
}

/// Reads temperatures and fan speeds from the system management controller.
/// Reading needs no root; this class never writes. Apple does not document the sensor names and they
/// differ between chips, so a sensor that is not recognized is left out.
final class Sensors {
    struct Key { var id: UInt32; var type: String; var size: UInt32 }
    enum Kind { case cpu, gpu, battery, ssd, wifi }

    private var port: io_connect_t = 0
    private var found: [Kind: [[Key]]] = [:]      // by rank
    private var fans: [Key] = [], power: Key?
    private var ready = false
    private var last: [Kind: (value: Double, time: Double)] = [:]

    // MARK: Names

    static let appleSilicon = sysctlInt32("hw.optional.arm64") == 1

    /// What a sensor measures. Sensors with a higher rank are used only when no lower one has a value.
    static func classify(_ name: String, appleSilicon: Bool) -> (kind: Kind, rank: Int)? {
        let c = Array(name)
        guard c.count == 4, c[0] == "T" else { return nil }
        if c[1] == "B", c[3] == "T", "0"..."9" ~= c[2] { return (.battery, 0) }
        if name == "TH0x" || name == "TH0T" { return (.ssd, 0) }
        if name == "TW0P" { return (.wifi, 0) }
        if appleSilicon {
            switch c[1] {
            case "p", "e": return (.cpu, 0)
            case "g": return (.gpu, 0)
            case "f": return "04".contains(c[2]) ? (.cpu, 0) : "12".contains(c[2]) ? (.gpu, 0) : nil     // M3
            default: return nil
            }
        }
        if name == "TCGC" || name == "TCGc" { return (.gpu, 2) }          // graphics inside an Intel processor
        let digit = "0"..."9" ~= c[2]
        switch (c[1], c[3]) {
        case ("C", "C"), ("C", "c"): return digit || c[2] == "X" ? (.cpu, 0) : nil     // cores
        case ("C", "D"): return digit || c[2] == "A" ? (.cpu, 0) : nil                 // die, package
        case ("C", "E"), ("C", "F"), ("C", "P"): return digit ? (.cpu, 1) : nil        // near the processor
        case ("G", "D"): return digit || c[2] == "D" ? (.gpu, 0) : nil
        case ("G", "P"): return digit ? (.gpu, 1) : nil
        default: return nil
        }
    }

    static func decode(_ type: String, _ b: [UInt8]) -> Double? {
        func big() -> UInt16 { UInt16(b[0]) << 8 | UInt16(b[1]) }
        func little(_ n: Int) -> UInt64 { (0..<n).reduce(0) { $0 | UInt64(b[$1]) << UInt64(8 * $1) } }
        switch (type, b.count) {
        case ("flt ", 4): let v = Double(Float(bitPattern: UInt32(little(4)))); return v.isFinite ? v : nil
        case ("ioft", 8): return Double(Int64(bitPattern: little(8))) / 65536
        case ("sp78", 2): return Double(Int16(bitPattern: big())) / 256
        case ("fpe2", 2): return Double(big()) / 4
        case ("ui8 ", 1): return Double(b[0])
        case ("ui16", 2): return Double(big())
        default: return nil
        }
    }

    /// The hottest plausible value of the best group; sleeping cores report zero or nonsense.
    static func hottest(_ groups: [[Double]]) -> Double? {
        for g in groups { if let v = g.filter({ $0 > 1 && $0 < 130 }).max() { return v } }
        return nil
    }

    // MARK: Controller

    private static func code(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
    private static func text(_ v: UInt32) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> UInt32($0)) }, as: UTF8.self)
    }

    /// Commands: 5 = read a value, 8 = name of the sensor at an index, 9 = type of a sensor.
    /// The numbers below are offsets in the 80-byte structure the driver uses.
    private func call(_ command: UInt8, key: UInt32 = 0, size: UInt32 = 0, index: UInt32 = 0) -> [UInt8]? {
        var i = [UInt8](repeating: 0, count: 80), o = i, n = 80
        i.withUnsafeMutableBytes {
            $0.storeBytes(of: key, toByteOffset: 0, as: UInt32.self)
            $0.storeBytes(of: size, toByteOffset: 28, as: UInt32.self)
            $0[42] = command
            $0.storeBytes(of: index, toByteOffset: 44, as: UInt32.self)
        }
        return IOConnectCallStructMethod(port, 2, i, 80, &o, &n) == KERN_SUCCESS && o[40] == 0 ? o : nil
    }

    private func number(_ b: [UInt8], _ at: Int) -> UInt32 { b.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self) } }

    private func info(_ id: UInt32) -> Key? {
        guard let o = call(9, key: id) else { return nil }
        let size = number(o, 28)
        return size > 0 && size <= 32 ? Key(id: id, type: Self.text(number(o, 32)), size: size) : nil
    }

    private func bytes(_ k: Key) -> [UInt8]? { call(5, key: k.id, size: k.size).map { Array($0[48..<48 + Int(k.size)]) } }
    private func value(_ k: Key) -> Double? { bytes(k).flatMap { Self.decode(k.type, $0) } }

    /// Finds the sensors of this Mac, once.
    private func prepare() {
        guard !ready else { return }
        ready = true
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard s != 0 else { return }
        defer { IOObjectRelease(s) }
        guard IOServiceOpen(s, mach_task_self_, 0, &port) == KERN_SUCCESS else { port = 0; return }
        let count = info(Self.code("#KEY")).flatMap(bytes)?.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } ?? 0
        for i in 0..<min(count, 20_000) {
            guard let o = call(8, index: i) else { continue }
            let id = number(o, 0)
            guard let c = Self.classify(Self.text(id), appleSilicon: Self.appleSilicon), let k = info(id),
                  ["flt ", "ioft", "sp78"].contains(k.type) else { continue }
            found[c.kind, default: [[], [], []]][c.rank].append(k)
        }
        power = info(Self.code("PSTR"))
        let n = info(Self.code("FNum")).flatMap(value) ?? 0
        fans = (0..<Int(min(n, 10))).compactMap { info(Self.code("F\($0)Ac")) }
    }

    private func temperature(_ kind: Kind) -> Double? {
        let now = ProcessInfo.processInfo.systemUptime
        for g in found[kind] ?? [] {
            if let v = Self.hottest([g.compactMap(value)]) { last[kind] = (v, now); return v }
        }
        // One failed reading should not make the value blink.
        return last[kind].flatMap { now - $0.time < 10 ? $0.value : nil }
    }

    func readCPU() -> Double? { prepare(); return temperature(.cpu) }

    func read() -> SensorValues {
        prepare()
        return SensorValues(cpu: temperature(.cpu), gpu: temperature(.gpu), battery: temperature(.battery), ssd: temperature(.ssd), wifi: temperature(.wifi),
                            fans: fans.map { max(value($0) ?? 0, 0) },
                            power: power.flatMap(value).flatMap { $0 > 0.1 && $0 < 1000 ? $0 : nil })
    }

    deinit { if port != 0 { IOServiceClose(port) } }
}

func sysctlInt32(_ n: String) -> Int32 {
    var v: Int32 = 0; var z = MemoryLayout<Int32>.size
    sysctlbyname(n, &v, &z, nil, 0)
    return v
}

// MARK: - Formatting

/// Temperature in the unit chosen in System Settings.
func degrees(_ c: Double) -> String {
    let u = UnitTemperature(forLocale: .current)
    return ltr(fmt(Measurement(value: c, unit: UnitTemperature.celsius).converted(to: u).value, 0) + "\u{a0}" + u.symbol)
}

/// Checks the sensor names and number formats of Macs other than this one.
func sensorSelfTest() {
    func check(_ ok: Bool, _ t: String) { print((ok ? "OK    " : "FAIL  ") + t) }
    func kinds(_ names: String, _ arm: Bool) -> [String] {
        names.split(separator: " ").map { n in
            Sensors.classify(String(n), appleSilicon: arm).map { "\($0.kind)\($0.rank)" } ?? "-"
        }
    }
    check(kinds("Tp09 Tp0T Te05 Tf04 Tf4E", true).allSatisfy { $0 == "cpu0" }, "sensors: CPU of Apple silicon")
    check(kinds("Tg05 Tg0j Tf14 Tf2A", true).allSatisfy { $0 == "gpu0" }, "sensors: GPU of Apple silicon")
    check(kinds("TBXT TCHP TPD0 Ts0P TW1P", true).allSatisfy { $0 == "-" }, "sensors: others are left out on Apple silicon")
    check(kinds("TC0C TC1c TCXC TC0D TCAD TC0P TG0D TGDD TG0P TCGC", false)
          == ["cpu0", "cpu0", "cpu0", "cpu0", "cpu0", "cpu1", "gpu0", "gpu0", "gpu1", "gpu2"], "sensors: Intel")
    check(kinds("Tp0C TCHP TCSA TBXT Th1H", false).allSatisfy { $0 == "-" }, "sensors: others are left out on Intel")
    check([true, false].allSatisfy { kinds("TB0T TB1T TB2T", $0).allSatisfy { $0 == "battery0" } }, "sensors: battery")
    check([true, false].allSatisfy { kinds("TH0x TH0T TW0P", $0) == ["ssd0", "ssd0", "wifi0"] }, "sensors: SSD and Wi-Fi")
    check(Sensors.decode("flt ", [0, 0, 0x2a, 0x42]) == 42.5 && Sensors.decode("sp78", [0x2a, 0x80]) == 42.5
          && Sensors.decode("ioft", [0, 0x80, 0x2a, 0, 0, 0, 0, 0]) == 42.5 && Sensors.decode("fpe2", [0x1c, 0x20]) == 1800
          && Sensors.decode("flt ", [0]) == nil, "sensors: number formats")
    check(Sensors.hottest([[0, -22, 41, 38, 255], [90]]) == 41 && Sensors.hottest([[0], [55]]) == 55 && Sensors.hottest([[], []]) == nil,
          "sensors: hottest plausible value")
    let v = Sensors().read()
    print("      this Mac: CPU \(v.cpu.map(degrees) ?? "–"), GPU \(v.gpu.map(degrees) ?? "–"), battery \(v.battery.map(degrees) ?? "–"), SSD \(v.ssd.map(degrees) ?? "–"), Wi-Fi \(v.wifi.map(degrees) ?? "–"), fans \(v.fans.map { fmt($0, 0) })")
}
