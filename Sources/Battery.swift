import SwiftUI
import IOKit

struct BatteryInfo {
    var percent = 0.0
    var plugged = false, charging = false, full = false
    var minutes: Int? = nil          // until empty or full; nil while macOS is still estimating
    var cycles: Int? = nil, designCycles: Int? = nil
    var watts = 0.0                  // into the battery, negative while it discharges
    var system: Double? = nil        // what the whole Mac uses, W
    var health: Int? = nil           // % of the original capacity, as in System Settings
    var service: Bool? = nil         // macOS recommends service

    /// From the properties of the battery driver. Nil on a Mac without a battery.
    init?(_ d: [String: Any]) {
        func int(_ k: String) -> Int? { (d[k] as? NSNumber).map { Int($0.int64Value) } }     // negative currents are stored as huge unsigned numbers
        guard d["BatteryInstalled"] as? Bool != false, let now = int("CurrentCapacity"), let top = int("MaxCapacity"), top > 0 else { return nil }
        percent = min(max(Double(now) / Double(top) * 100, 0), 100)
        plugged = d["ExternalConnected"] as? Bool ?? false
        charging = d["IsCharging"] as? Bool ?? false
        full = d["FullyCharged"] as? Bool ?? false
        if charging || !plugged, let t = int("TimeRemaining"), t > 0, t < 6000 { minutes = t }
        cycles = int("CycleCount")
        designCycles = int("DesignCycleCount9C").flatMap { $0 > 0 ? $0 : nil }
        watts = Double(int("Voltage") ?? 0) * Double(int("InstantAmperage") ?? int("Amperage") ?? 0) / 1e6
        if !plugged, watts < 0 { system = -watts }
        if let raw = int("AppleRawMaxCapacity"), let new = int("DesignCapacity"), new > 0, raw > 0 { health = min(raw * 100 / new, 100) }
    }

    var state: String {
        charging ? L("Charging") : full && plugged ? L("Fully charged") : plugged ? L("Plugged in, not charging") : L("On battery")
    }
}

final class BatteryReader {
    private let lock = NSLock()
    private var health: Int?, service: Bool?
    private var asked = -Double.infinity

    func read(system: Double?) -> BatteryInfo? {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        var p: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(s, &p, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              var b = BatteryInfo(p?.takeRetainedValue() as? [String: Any] ?? [:]) else { return nil }
        if let system { b.system = system }
        askHealth()
        lock.lock(); defer { lock.unlock() }
        if let health { b.health = health }
        b.service = service
        return b
    }

    /// The capacity macOS shows is smoothed and differs from the raw one, so it is taken from macOS. It changes over weeks.
    private func askHealth() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - asked > 6 * 3600 else { return }
        asked = now
        DispatchQueue.global(qos: .utility).async {
            let r = Self.parseHealth(Data(runTool("/usr/sbin/system_profiler", ["SPPowerDataType", "-json"]).out.utf8))
            self.lock.lock(); (self.health, self.service) = r; self.lock.unlock()
        }
    }

    static func parseHealth(_ d: Data) -> (Int?, Bool?) {
        let list = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["SPPowerDataType"] as? [[String: Any]]
        guard let h = list?.compactMap({ $0["sppower_battery_health_info"] as? [String: Any] }).first else { return (nil, nil) }
        let capacity = (h["sppower_battery_health_maximum_capacity"] as? String).flatMap { Int($0.filter(\.isNumber)) }
        return (capacity, (h["sppower_battery_health"] as? String).map { $0 != "Good" })
    }
}

func watts(_ w: Double) -> String { ltr(fmt(w) + " W") }

func duration(_ minutes: Int) -> String {
    let f = DateComponentsFormatter()
    f.allowedUnits = [.hour, .minute]
    f.unitsStyle = .abbreviated
    var c = Calendar(identifier: .gregorian)
    c.locale = Locale(identifier: (Bundle.main.preferredLocalizations.first ?? "en") + "@numbers=latn")
    f.calendar = c
    return f.string(from: Double(minutes) * 60) ?? "–"
}

/// Which apps use the most energy, as shares of all processes.
struct EnergyList: View {
    @EnvironmentObject var m: Model
    var body: some View {
        let total = m.snap.groups.reduce(0) { $0 + $1.energy }
        let top = m.snap.groups.filter { $0.energy > 0 }.sorted { $0.energy > $1.energy }.prefix(8)
        VStack(alignment: .leading, spacing: 5) {
            HStack { Text(L("Energy use by app")); Spacer(); Text(L("Average of the last minute")) }.font(.system(size: 11)).foregroundStyle(W.dim)
            VStack(spacing: 0) {
                if top.isEmpty { Text(L("Measuring…")).font(.system(size: 12)).foregroundStyle(W.dim).frame(maxWidth: .infinity, minHeight: 60) }
                ForEach(Array(top)) { g in
                    let share = g.energy / max(total, 0.001)
                    HStack(spacing: 10) {
                        ProcIcon(path: g.leader.path)
                        Text(g.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Capsule().fill(W.battery.opacity(0.15)).frame(width: 160, height: 6)
                            .overlay(alignment: .leading) { Capsule().fill(W.battery).frame(width: 160 * CGFloat(share), height: 6) }
                        Text(pct(share * 100)).monospacedDigit().frame(width: 58, alignment: .trailing)
                    }.font(.system(size: 12)).padding(.horizontal, 12).frame(height: 28).accessibilityElement(children: .combine)
                }
            }
            .padding(.vertical, 4).background(W.card).overlay(Rectangle().stroke(W.battery.opacity(0.7), lineWidth: 1))
        }.help(L("An estimate by macOS from the activity of processes. The display is not included."))
    }
}

func batterySelfTest() {
    func check(_ t: String, _ ok: Bool) { print((ok ? "OK    " : "FAIL  ") + t) }
    let base: [String: Any] = ["CurrentCapacity": 67, "MaxCapacity": 100, "ExternalConnected": false, "IsCharging": false, "TimeRemaining": 415, "Voltage": 11966,
                               "InstantAmperage": NSNumber(value: UInt64(18446744073709551145)), "CycleCount": 83, "AppleRawMaxCapacity": 5539, "DesignCapacity": 5760]
    let b = BatteryInfo(base)
    check("battery: discharging", b.map { $0.percent == 67 && $0.minutes == 415 && $0.cycles == 83 && $0.health == 96 && abs($0.watts + 5.636) < 0.01 && $0.system == -$0.watts } ?? false)
    let c = BatteryInfo(base.merging(["CurrentCapacity": 2500, "MaxCapacity": 5000, "ExternalConnected": true, "IsCharging": true, "InstantAmperage": 2000, "TimeRemaining": 65535]) { $1 })
    check("battery: charging, capacity in mAh, no estimate yet", c.map { $0.percent == 50 && $0.minutes == nil && $0.watts > 23 && $0.system == nil } ?? false)
    check("battery: Mac without a battery", BatteryInfo([:]) == nil && BatteryInfo(base.merging(["BatteryInstalled": false]) { $1 }) == nil)
    let h = BatteryReader.parseHealth(Data(#"{"SPPowerDataType":[{"sppower_battery_health_info":{"sppower_battery_health":"Good","sppower_battery_health_maximum_capacity":"98 %"}}]}"#.utf8))
    check("battery: health from macOS", h.0 == 98 && h.1 == false && BatteryReader.parseHealth(Data()).0 == nil)
}
