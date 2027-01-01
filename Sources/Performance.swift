import SwiftUI

struct Graph: View {
    var values: [Double], second: [Double]? = nil
    var max: Double = 100, color: Color, grid = true

    private func path(_ v: [Double], _ s: CGSize, close: Bool) -> Path {
        var p = Path()
        guard v.count > 1 else { return p }
        let step = s.width / CGFloat(Model.points - 1)
        let x0 = s.width - CGFloat(v.count - 1) * step
        for (i, y) in v.enumerated() {
            let pt = CGPoint(x: x0 + CGFloat(i) * step, y: s.height * (1 - CGFloat(min(Swift.max(y / max, 0), 1))))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        if close {
            p.addLine(to: CGPoint(x: s.width, y: s.height))
            p.addLine(to: CGPoint(x: x0, y: s.height))
            p.closeSubpath()
        }
        return p
    }

    var body: some View {
        Canvas { ctx, s in
            if grid {
                var g = Path()
                for i in 1..<10 { let y = s.height * CGFloat(i) / 10; g.move(to: CGPoint(x: 0, y: y)); g.addLine(to: CGPoint(x: s.width, y: y)) }
                for i in 1..<20 { let x = s.width * CGFloat(i) / 20; g.move(to: CGPoint(x: x, y: 0)); g.addLine(to: CGPoint(x: x, y: s.height)) }
                ctx.stroke(g, with: .color(color.opacity(0.16)), lineWidth: 0.5)
            }
            ctx.fill(path(values, s, close: true), with: .color(color.opacity(0.15)))
            ctx.stroke(path(values, s, close: false), with: .color(color), lineWidth: 1)
            if let second { ctx.stroke(path(second, s, close: false), with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [3, 2])) }
        }
        .background(W.card)
        .overlay(Rectangle().stroke(color.opacity(0.7), lineWidth: 1))
    }
}

/// The nearest round upper limit for an axis.
func niceMax(_ v: Double, floor: Double) -> Double {
    let x = Swift.max(v, floor)
    let e = pow(10, Foundation.floor(log10(x)))
    for k in [1.0, 2, 5, 10] where x <= k * e { return k * e }
    return 10 * e
}

/// A live value. `widest` is the longest text to expect; its width is reserved so that what stands next to the value does not move.
struct Stat: View {
    var label: String, value: String, widest = "", dashed: Bool? = nil, color: Color = .clear
    var body: some View {
        HStack(spacing: 8) {
            if let dashed {
                Path { $0.move(to: CGPoint(x: 1, y: 0)); $0.addLine(to: CGPoint(x: 1, y: 38)) }
                    .stroke(color, style: StrokeStyle(lineWidth: 2, dash: dashed ? [4, 3] : [])).frame(width: 2, height: 38)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.system(size: 12)).foregroundStyle(W.dim)
                ZStack(alignment: .leading) { Text(widest).hidden(); Text(value) }.font(.system(size: 19)).monospacedDigit()
            }
        }.fixedSize()
    }
}

struct PerformancePage: View {
    @EnvironmentObject var m: Model
    @AppStorage("perfItem") private var item = "cpu"
    @AppStorage("perCore") private var perCore = false

    private struct Info {
        static let chip = sysctlString("machdep.cpu.brand_string") ?? L("CPU")
        static let levels: [(name: String, cores: Int, l2: Int)] = (0..<(sysctlInt("hw.nperflevels") ?? 0)).map {
            (sysctlString("hw.perflevel\($0).name") ?? "\($0)", sysctlInt("hw.perflevel\($0).physicalcpu") ?? 0, sysctlInt("hw.perflevel\($0).l2cachesize") ?? 0)
        }
        static let boot: Date = {
            var t = timeval(); var n = MemoryLayout<timeval>.size
            sysctlbyname("kern.boottime", &t, &n, nil, 0)
            return Date(timeIntervalSince1970: Double(t.tv_sec))
        }()
    }

    private func h(_ k: String) -> [Double] { m.history[k] ?? [] }

    var body: some View {
        let s = m.snap
        VStack(spacing: 0) {
            PageHeader(title: L("Performance")) {
                RunButton()
                if item == "cpu" {
                    Button { perCore.toggle() } label: { Label(perCore ? L("Overall utilization") : L("Logical processors"), systemImage: "square.grid.3x3") }.buttonStyle(FluentButton())
                }
            }
            HStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 2) {
                        side("cpu", L("CPU"), load(s.cpu, s.sensors.cpu), h("cpu"), W.cpu)
                        side("mem", L("Memory"), "\(gb(s.mem.used))/\(gb(s.mem.total, 0)) (\(fmt(s.mem.percent, 0))\(pc))", h("mem"), W.mem)
                        ForEach(Array(s.disks.enumerated()), id: \.element.id) { i, d in
                            side("disk.\(d.id)", L("Disk") + " \(i)", "\(d.ssd ? "SSD" : L("Disk"))\n" + load(d.active, d.builtIn ? s.sensors.ssd : nil), h("disk.\(d.id)"), W.disk)
                        }
                        ForEach(s.nets) { n in
                            let a = h("down.\(n.id)"), b = h("up.\(n.id)")
                            side("net.\(n.id)", n.name, L("S: \(bits(n.up))") + "\n" + L("R: \(bits(n.down))"), a, W.net, second: b, max: niceMax((a + b).max() ?? 0, floor: 12_500))
                        }
                        side("gpu", "GPU 0", "\(Info.chip)\n" + load(s.gpu.util, s.sensors.gpu), h("gpu"), W.gpu)
                        if let b = s.battery {
                            side("battery", L("Battery"), fmt(b.percent, 0) + pc + (b.system.map { " (\(watts($0)))" } ?? "") + "\n"
                                 + (b.minutes.map { b.charging ? L("\(duration($0)) to full") : L("\(duration($0)) left") } ?? b.state), h("bat"), W.battery, max: niceMax(h("bat").max() ?? 0, floor: 10))
                        }
                    }.padding(8)
                }.frame(width: 236)
                ScrollView { detail(s).padding(.horizontal, 22).padding(.vertical, 14) }.frame(maxWidth: .infinity)
            }
        }
    }

    private func side(_ id: String, _ title: String, _ sub: String, _ v: [Double], _ c: Color, second: [Double]? = nil, max: Double = 100) -> some View {
        Button { item = id } label: {
            HStack(spacing: 12) {
                Graph(values: v, second: second, max: max, color: c, grid: false).frame(width: 72, height: 48)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 14)).lineLimit(1)
                    Text(sub).font(.system(size: 11)).foregroundStyle(W.dim).monospacedDigit().lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(8).frame(height: 66)
            .background(RoundedRectangle(cornerRadius: 4).fill(item == id ? W.press : .clear))
            .overlay(alignment: .leading) { if item == id { Capsule().fill(W.accent).frame(width: 3, height: 18) } }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func title(_ a: String, _ b: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(a).font(.system(size: 26, weight: .semibold)); Spacer()
            Text(b).font(.system(size: 15)).lineLimit(1)
        }
    }

    private func caption(_ a: String, _ b: String) -> some View {
        HStack { Text(a); Spacer(); Text(b) }.font(.system(size: 11)).foregroundStyle(W.dim)
    }

    private var axis: String {
        let i = UserDefaults.standard.object(forKey: "interval") as? Double ?? 1
        return i > 0 ? L("\(String(Int(Double(Model.points - 1) * i))) seconds") : L("Paused")
    }

    /// Under a graph: its time span and the average of the values it shows; two lines are added up.
    private func footer(_ v: [Double], plus second: [Double] = [], _ text: (Double) -> String) -> some View {
        caption(axis, v.isEmpty ? "–" : L("Average") + ": " + text((v + second).reduce(0, +) / Double(v.count)))
    }
    private func percent(_ v: Double) -> String { fmt(v, 0) + pc }

    private func props(_ rows: [(String, String)], help: [String: String] = [:]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 5) {
            ForEach(rows, id: \.0) { r in GridRow { Text(r.0 + ":").foregroundStyle(W.dim); Text(r.1).textSelection(.enabled) }.help(help[r.0] ?? "") }
        }.font(.system(size: 12))
    }

    /// Values with a table next to them. In a narrow window the table goes below the values, and the values wrap.
    private func values<S: View, T: View>(@ViewBuilder _ stats: () -> S, @ViewBuilder table: () -> T) -> some View {
        let stats = stats(), table = table()
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 40) { HStack(spacing: 26) { stats }; table.fixedSize() }
            VStack(alignment: .leading, spacing: 14) { HStack(spacing: 26) { stats }; table }
            VStack(alignment: .leading, spacing: 14) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 10) { stats }
                table
            }
        }
    }

    @ViewBuilder private func detail(_ s: Snapshot) -> some View {
        if item == "mem" { memory(s) }
        else if item == "gpu" { gpu(s) }
        else if item == "battery", let b = s.battery { battery(b) }
        else if let d = s.disks.first(where: { "disk.\($0.id)" == item }) { disk(d, s) }
        else if let n = s.nets.first(where: { "net.\($0.id)" == item }) { net(n) }
        else { cpu(s) }
    }

    private func cpu(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            title(L("CPU"), Info.chip)
            caption(perCore ? L("Utilization per core (%)") : L("% Utilization"), "100\(pc)")
            if perCore {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    ForEach(s.cores.indices, id: \.self) { i in
                        Graph(values: h("core\(i)"), color: W.cpu).frame(height: 96)
                            .overlay(alignment: .topLeading) { Text(L("Core \(String(i))") + " · \(fmt(s.cores[i], 0))\(pc)").font(.system(size: 10)).foregroundStyle(W.dim).padding(4) }
                    }
                }
            } else { Graph(values: h("cpu"), color: W.cpu).frame(height: s.sensors.cpu == nil ? 290 : 220) }
            footer(h("cpu"), percent)
            temperature("temp.cpu", s.sensors.cpu, W.cpu)
            HStack(alignment: .top, spacing: 40) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 26) {
                        Stat(label: L("Utilization"), value: "\(fmt(s.cpu.rounded(), 0))\(pc)", widest: percent(100))
                        Stat(label: L("User"), value: "\(fmt(s.cpuUser.rounded(), 0))\(pc)", widest: percent(100))
                        Stat(label: L("System"), value: "\(fmt(max(s.cpu.rounded() - s.cpuUser.rounded(), 0), 0))\(pc)", widest: percent(100))     // so that the shown numbers add up
                        if let t = s.sensors.cpu { Stat(label: L("Temperature"), value: degrees(t), widest: degrees(100)).help(L("The hottest sensor of the processor")) }
                    }
                    HStack(spacing: 26) {
                        Stat(label: L("Processes"), value: "\(s.procs.count)", widest: "8888")
                        Stat(label: L("Threads"), value: "\(s.threads)", widest: "88888")
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { t in Stat(label: L("Up time"), value: uptime(t.date)) }
                }
                props([(L("Cores"), "\(s.cores.count)")]
                      + Info.levels.map { (L("\($0.name) cores"), "\($0.cores)") }
                      + Info.levels.filter { $0.l2 > 0 }.map { (L("L2 cache, \($0.name)"), "\($0.l2 / 1_048_576) MB") }
                      + [(L("Virtualization"), sysctlInt32("kern.hv_support") == 1 ? L("Supported") : L("Not supported"))]
                      + fans(s.sensors.fans))
            }.padding(.top, 10)
        }
    }

    private func load(_ v: Double, _ temp: Double?) -> String { fmt(v, 0) + pc + (temp.map { " (\(degrees($0)))" } ?? "") }

    /// Scale 0 to 100 °C, more only for an even hotter chip.
    @ViewBuilder private func temperature(_ key: String, _ now: Double?, _ c: Color) -> some View {
        if now != nil {
            let top = max(100, h(key).max() ?? 0)
            caption(L("Temperature"), degrees(top)).padding(.top, 6)
            Graph(values: h(key), max: top, color: c).frame(height: 70)
            footer(h(key), degrees)
        }
    }

    private func fans(_ v: [Double]) -> [(String, String)] {
        v.enumerated().map { (v.count == 1 ? L("Fan") : L("Fan \(String($0 + 1))"), ltr(L("\(fmt($1, 0)) RPM"))) }
    }

    private func uptime(_ d: Date) -> String {
        let t = Int(d.timeIntervalSince(Info.boot))
        return String(format: "%d:%02d:%02d:%02d", t / 86400, t / 3600 % 24, t / 60 % 60, t % 60)
    }

    private func memory(_ s: Snapshot) -> some View {
        let x = s.mem
        let parts: [(String, UInt64, Double)] = [(L("Apps"), x.app, 0.55), (L("Wired"), x.wired, 0.38), (L("Compressed"), x.compressed, 0.24), (L("Cached"), x.cached, 0.1), (L("Free"), x.free, 0)]
        return VStack(alignment: .leading, spacing: 5) {
            title(L("Memory"), gb(x.total, 0))
            caption(L("Memory usage"), gb(x.total, 0))
            Graph(values: h("mem"), color: W.mem).frame(height: 230)
            footer(h("mem"), percent)
            caption(L("Memory composition"), "").padding(.top, 6)
            GeometryReader { g in
                HStack(spacing: 0) {
                    ForEach(parts, id: \.0) { p in
                        Rectangle().fill(W.mem.opacity(p.2)).frame(width: g.size.width * CGFloat(Double(p.1) / Double(max(x.total, 1))))
                            .overlay(alignment: .trailing) { Rectangle().fill(W.mem.opacity(0.7)).frame(width: 1) }.help("\(p.0): \(gb(p.1))")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 48).background(W.card).clipped().overlay(Rectangle().stroke(W.mem.opacity(0.7)))
            HStack(spacing: 26) {
                Stat(label: L("In use"), value: gb(x.used), widest: gb(m.snap.mem.total))
                Stat(label: L("Available"), value: gb(x.cached + x.free), widest: gb(m.snap.mem.total))
                Stat(label: L("Cached"), value: gb(x.cached), widest: gb(m.snap.mem.total))
                Stat(label: L("Memory pressure"), value: x.pressure >= 4 ? L("Critical") : x.pressure == 2 ? L("Elevated") : L("Normal"))
            }.padding(.top, 10)
            props(parts.prefix(3).map { ($0.0, gb($0.1)) } + [(L("Moved to disk"), gb(x.swapUsed))],
                  help: [L("Moved to disk"): L("Memory (swap) that macOS moved to the disk because it did not fit in RAM. Reading it back is slower.")]).padding(.top, 8)
        }
    }

    private func disk(_ d: DiskInfo, _ s: Snapshot) -> some View {
        let r = h("read.\(d.id)"), w = h("write.\(d.id)")
        let top = niceMax((r + w).max() ?? 0, floor: 1_000_000)
        let root = d.id == s.disks.first?.id
        let vals = root ? try? URL(fileURLWithPath: "/System/Volumes/Data").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) : nil
        return VStack(alignment: .leading, spacing: 5) {
            title(L("Disk") + " (\(d.id))", d.model)
            caption(L("Active time"), "100\(pc)")
            Graph(values: h("disk.\(d.id)"), color: W.disk).frame(height: 200)
            footer(h("disk.\(d.id)"), percent)
            caption(L("Disk transfer rate"), rate(top)).padding(.top, 6)
            Graph(values: r, second: w, max: top, color: W.disk).frame(height: 100)
            footer(r, plus: w, rate)
            values {
                Stat(label: L("Active time"), value: "\(fmt(d.active, 0))\(pc)", widest: percent(100))
                Stat(label: L("Read speed"), value: rate(d.read), widest: rate(8888 * 1_048_576), dashed: false, color: W.disk)
                Stat(label: L("Write speed"), value: rate(d.write), widest: rate(8888 * 1_048_576), dashed: true, color: W.disk)
                if d.builtIn, let t = s.sensors.ssd { Stat(label: L("Temperature"), value: degrees(t), widest: degrees(100)) }
            } table: {
                props([(L("Capacity"), gbDec(d.size))]
                      + (vals?.volumeAvailableCapacityForImportantUsage.map { [(L("Free space"), gbDec(UInt64(max($0, 0))))] } ?? [])
                      + [(L("System disk"), root ? L("Yes") : L("No")), (L("Type"), d.ssd ? "SSD" : L("Unknown"))])
            }.padding(.top, 10)
        }
    }

    private func net(_ n: NetInfo) -> some View {
        let a = h("down.\(n.id)"), b = h("up.\(n.id)")
        let top = niceMax((a + b).max() ?? 0, floor: 12_500)
        return VStack(alignment: .leading, spacing: 5) {
            title(n.name, n.id)
            caption(L("Throughput"), bits(top))
            Graph(values: a, second: b, max: top, color: W.net).frame(height: 290)
            footer(a, plus: b, bits)
            values {
                Stat(label: L("Send"), value: bits(n.up), widest: bits(8888e6 / 8), dashed: true, color: W.net)
                Stat(label: L("Receive"), value: bits(n.down), widest: bits(8888e6 / 8), dashed: false, color: W.net)
                if n.wifi, let t = m.snap.sensors.wifi { Stat(label: L("Temperature"), value: degrees(t), widest: degrees(100)) }
            } table: {
                props([(L("Interface"), n.id), (L("IPv4 address"), n.ipv4), (L("IPv6 address"), n.ipv6), (L("Total received"), gb(n.totalIn)), (L("Total sent"), gb(n.totalOut))])
            }.padding(.top, 10)
        }
    }

    private func battery(_ b: BatteryInfo) -> some View {
        let v = h("bat"), top = niceMax(v.max() ?? 0, floor: 10)
        return VStack(alignment: .leading, spacing: 5) {
            title(L("Battery"), b.state)
            if b.system != nil {
                caption(L("Power use of the whole Mac"), watts(top))
                Graph(values: v, max: top, color: W.battery).frame(height: 170)
                footer(v, watts)
            }
            values { batteryStats(b) } table: { batteryProps(b) }.padding(.vertical, 10)
            EnergyList()
        }
    }

    @ViewBuilder private func batteryStats(_ b: BatteryInfo) -> some View {
        Stat(label: L("Charge"), value: fmt(b.percent, 0) + pc, widest: percent(100))
        if b.charging { Stat(label: L("Time to full"), value: b.minutes.map(duration) ?? "–", widest: duration(20 * 60 + 58)) }
        else if !b.plugged { Stat(label: L("Time left"), value: b.minutes.map(duration) ?? "–", widest: duration(20 * 60 + 58)) }
        if let w = b.system { Stat(label: L("Power use"), value: watts(w), widest: watts(100)) }
        if b.charging, b.watts > 0 { Stat(label: L("Charging power"), value: watts(b.watts), widest: watts(100)) }
        if let t = m.snap.sensors.battery { Stat(label: L("Temperature"), value: degrees(t), widest: degrees(100)) }
    }

    private func batteryProps(_ b: BatteryInfo) -> some View {
        props((b.health.map { [(L("Maximum capacity"), "\($0)\(pc)")] } ?? [])
              + (b.cycles.map { [(L("Charge cycles"), b.designCycles.map { d in L("\(String(b.cycles ?? 0)) of \(String(d))") } ?? "\($0)")] } ?? [])
              + (b.service.map { [(L("Condition"), $0 ? L("Service recommended") : L("Normal"))] } ?? []),
              help: [L("Maximum capacity"): L("Compared with a new battery"), L("Charge cycles"): L("The second number is what the battery is designed for.")])
    }

    private func gpu(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            title("GPU", Info.chip)
            caption(L("% Utilization"), "100\(pc)")
            Graph(values: h("gpu"), color: W.gpu).frame(height: 200)
            footer(h("gpu"), percent)
            HStack(spacing: 12) {
                VStack(spacing: 4) { caption(L("Renderer"), "\(fmt(s.gpu.renderer, 0))\(pc)"); Graph(values: h("gpu.r"), color: W.gpu).frame(height: 90) }
                VStack(spacing: 4) { caption(L("Geometry (tiler)"), "\(fmt(s.gpu.tiler, 0))\(pc)"); Graph(values: h("gpu.t"), color: W.gpu).frame(height: 90) }
            }.padding(.top, 6)
            temperature("temp.gpu", s.sensors.gpu, W.gpu)
            HStack(alignment: .top, spacing: 40) {
                HStack(spacing: 26) {
                    Stat(label: L("Utilization"), value: "\(fmt(s.gpu.util, 0))\(pc)", widest: percent(100))
                    if let t = s.sensors.gpu { Stat(label: L("Temperature"), value: degrees(t), widest: degrees(100)) }
                    Stat(label: L("Shared GPU memory"), value: gb(s.gpu.mem), widest: gb(m.snap.mem.total))
                }
                props([(L("GPU cores"), s.gpu.cores > 0 ? "\(s.gpu.cores)" : "–"), (L("Memory type"), L("Unified with RAM"))])
            }.padding(.top, 10)
        }
    }
}
