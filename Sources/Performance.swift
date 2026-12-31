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

/// Najbližšia „pekná“ horná hranica osi.
func niceMax(_ v: Double, floor: Double) -> Double {
    let x = Swift.max(v, floor)
    let e = pow(10, Foundation.floor(log10(x)))
    for k in [1.0, 2, 5, 10] where x <= k * e { return k * e }
    return 10 * e
}

struct Stat: View {
    var label: String, value: String, dashed: Bool? = nil, color: Color = .clear
    var body: some View {
        HStack(spacing: 8) {
            if let dashed {
                Path { $0.move(to: CGPoint(x: 1, y: 0)); $0.addLine(to: CGPoint(x: 1, y: 38)) }
                    .stroke(color, style: StrokeStyle(lineWidth: 2, dash: dashed ? [4, 3] : [])).frame(width: 2, height: 38)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.system(size: 12)).foregroundStyle(W.dim)
                Text(value).font(.system(size: 19)).monospacedDigit()
            }
        }.fixedSize()
    }
}

struct PerformancePage: View {
    @EnvironmentObject var m: Model
    @AppStorage("perfItem") private var item = "cpu"
    @AppStorage("perCore") private var perCore = false

    private struct Info {
        static let chip = sysctlString("machdep.cpu.brand_string") ?? "Procesor"
        static let levels: [(name: String, cores: Int, l2: Int)] = (0..<(sysctlInt("hw.nperflevels") ?? 0)).map {
            (sysctlString("hw.perflevel\($0).name") ?? "Úroveň \($0)", sysctlInt("hw.perflevel\($0).physicalcpu") ?? 0, sysctlInt("hw.perflevel\($0).l2cachesize") ?? 0)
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
            PageHeader(title: "Výkon") {
                RunButton()
                if item == "cpu" {
                    Button { perCore.toggle() } label: { Label(perCore ? "Celkové využitie" : "Logické procesory", systemImage: "square.grid.3x3") }.buttonStyle(FluentButton())
                }
            }
            HStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 2) {
                        side("cpu", "Procesor", "\(fmt(s.cpu, 0)) %", h("cpu"), W.cpu)
                        side("mem", "Pamäť", "\(gb(s.mem.used))/\(gb(s.mem.total, 0)) (\(fmt(s.mem.percent, 0)) %)", h("mem"), W.mem)
                        ForEach(Array(s.disks.enumerated()), id: \.element.id) { i, d in
                            side("disk.\(d.id)", "Disk \(i)", "\(d.ssd ? "SSD" : "Disk")\n\(fmt(d.active, 0)) %", h("disk.\(d.id)"), W.disk)
                        }
                        ForEach(s.nets) { n in
                            let a = h("down.\(n.id)"), b = h("up.\(n.id)")
                            side("net.\(n.id)", n.name, "O: \(bits(n.up))\nP: \(bits(n.down))", a, W.net, second: b, max: niceMax((a + b).max() ?? 0, floor: 12_500))
                        }
                        side("gpu", "GPU 0", "\(Info.chip)\n\(fmt(s.gpu.util, 0)) %", h("gpu"), W.gpu)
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
        return i > 0 ? "\(Int(Double(Model.points - 1) * i)) sekúnd" : "Pozastavené"
    }

    private func props(_ rows: [(String, String)]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 5) {
            ForEach(rows, id: \.0) { r in GridRow { Text(r.0 + ":").foregroundStyle(W.dim); Text(r.1).textSelection(.enabled) } }
        }.font(.system(size: 12))
    }

    @ViewBuilder private func detail(_ s: Snapshot) -> some View {
        if item == "mem" { memory(s) }
        else if item == "gpu" { gpu(s) }
        else if let d = s.disks.first(where: { "disk.\($0.id)" == item }) { disk(d, s) }
        else if let n = s.nets.first(where: { "net.\($0.id)" == item }) { net(n) }
        else { cpu(s) }
    }

    private func cpu(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            title("Procesor", Info.chip)
            caption(perCore ? "Využitie jednotlivých jadier (%)" : "% využitia", "100 %")
            if perCore {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    ForEach(s.cores.indices, id: \.self) { i in
                        Graph(values: h("core\(i)"), color: W.cpu).frame(height: 96)
                            .overlay(alignment: .topLeading) { Text("Jadro \(i) · \(fmt(s.cores[i], 0)) %").font(.system(size: 10)).foregroundStyle(W.dim).padding(4) }
                    }
                }
            } else { Graph(values: h("cpu"), color: W.cpu).frame(height: 290) }
            caption(axis, "0")
            HStack(alignment: .top, spacing: 40) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 26) {
                        Stat(label: "Využitie", value: "\(fmt(s.cpu, 0)) %")
                        Stat(label: "Používateľ", value: "\(fmt(s.cpuUser, 0)) %")
                        Stat(label: "Systém", value: "\(fmt(s.cpuSystem, 0)) %")
                    }
                    HStack(spacing: 26) {
                        Stat(label: "Procesy", value: "\(s.procs.count)")
                        Stat(label: "Vlákna", value: "\(s.threads)")
                        Stat(label: "Priem. záťaž", value: fmt(s.load[0], 2))
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { t in Stat(label: "Čas prevádzky", value: uptime(t.date)) }
                }
                props([("Jadrá", "\(s.cores.count)")]
                      + Info.levels.map { ("Jadrá \($0.name)", "\($0.cores)") }
                      + Info.levels.filter { $0.l2 > 0 }.map { ("L2 cache \($0.name)", "\($0.l2 / 1_048_576) MB") }
                      + [("Virtualizácia", sysctlInt32("kern.hv_support") == 1 ? "Podporovaná" : "Nepodporovaná")])
            }.padding(.top, 10)
        }
    }

    private func sysctlInt32(_ n: String) -> Int32 {
        var v: Int32 = 0; var z = MemoryLayout<Int32>.size
        sysctlbyname(n, &v, &z, nil, 0)
        return v
    }

    private func uptime(_ d: Date) -> String {
        let t = Int(d.timeIntervalSince(Info.boot))
        return String(format: "%d:%02d:%02d:%02d", t / 86400, t / 3600 % 24, t / 60 % 60, t % 60)
    }

    private func memory(_ s: Snapshot) -> some View {
        let x = s.mem
        let parts: [(String, UInt64, Double)] = [("Aplikácie", x.app, 0.55), ("Systémová (wired)", x.wired, 0.38), ("Komprimovaná", x.compressed, 0.24), ("Vyrovnávacia", x.cached, 0.1), ("Voľná", x.free, 0)]
        return VStack(alignment: .leading, spacing: 5) {
            title("Pamäť", gb(x.total, 0))
            caption("Využitie pamäte", gb(x.total, 0))
            Graph(values: h("mem"), color: W.mem).frame(height: 230)
            caption(axis, "0")
            caption("Zloženie pamäte", "").padding(.top, 6)
            GeometryReader { g in
                HStack(spacing: 0) {
                    ForEach(parts, id: \.0) { p in
                        Rectangle().fill(W.mem.opacity(p.2)).frame(width: g.size.width * CGFloat(Double(p.1) / Double(max(x.total, 1))))
                            .overlay(alignment: .trailing) { Rectangle().fill(W.mem.opacity(0.7)).frame(width: 1) }.help("\(p.0): \(gb(p.1))")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 48).background(W.card).clipped().overlay(Rectangle().stroke(W.mem.opacity(0.7)))
            HStack(spacing: 26) {
                Stat(label: "Používa sa", value: gb(x.used))
                Stat(label: "K dispozícii", value: gb(x.cached + x.free))
                Stat(label: "Vyrovnávacia", value: gb(x.cached))
                Stat(label: "Tlak na pamäť", value: x.pressure >= 4 ? "Kritický" : x.pressure == 2 ? "Zvýšený" : "Normálny")
            }.padding(.top, 10)
            props(parts.prefix(3).map { ($0.0, gb($0.1)) } + [("Odkladací priestor", "\(gb(x.swapUsed)) z \(gb(x.swapTotal))")]).padding(.top, 8)
        }
    }

    private func disk(_ d: DiskInfo, _ s: Snapshot) -> some View {
        let r = h("read.\(d.id)"), w = h("write.\(d.id)")
        let top = niceMax((r + w).max() ?? 0, floor: 1_000_000)
        let root = d.id == s.disks.first?.id
        let vals = root ? try? URL(fileURLWithPath: "/System/Volumes/Data").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) : nil
        return VStack(alignment: .leading, spacing: 5) {
            title("Disk (\(d.id))", d.model)
            caption("Aktívny čas", "100 %")
            Graph(values: h("disk.\(d.id)"), color: W.disk).frame(height: 200)
            caption(axis, "0")
            caption("Prenosová rýchlosť disku", rate(top)).padding(.top, 6)
            Graph(values: r, second: w, max: top, color: W.disk).frame(height: 100)
            caption(axis, "0")
            HStack(alignment: .top, spacing: 40) {
                HStack(spacing: 26) {
                    Stat(label: "Aktívny čas", value: "\(fmt(d.active, 0)) %")
                    Stat(label: "Čítanie", value: rate(d.read), dashed: false, color: W.disk)
                    Stat(label: "Zápis", value: rate(d.write), dashed: true, color: W.disk)
                }
                props([("Kapacita", gbDec(d.size))]
                      + (vals?.volumeAvailableCapacityForImportantUsage.map { [("Voľné miesto", gbDec(UInt64(max($0, 0))))] } ?? [])
                      + [("Systémový disk", root ? "Áno" : "Nie"), ("Typ", d.ssd ? "SSD" : "Neuvedený")])
            }.padding(.top, 10)
        }
    }

    private func net(_ n: NetInfo) -> some View {
        let a = h("down.\(n.id)"), b = h("up.\(n.id)")
        let top = niceMax((a + b).max() ?? 0, floor: 12_500)
        return VStack(alignment: .leading, spacing: 5) {
            title(n.name, n.id)
            caption("Priepustnosť", bits(top))
            Graph(values: a, second: b, max: top, color: W.net).frame(height: 290)
            caption(axis, "0")
            HStack(alignment: .top, spacing: 40) {
                HStack(spacing: 26) {
                    Stat(label: "Odosielanie", value: bits(n.up), dashed: true, color: W.net)
                    Stat(label: "Príjem", value: bits(n.down), dashed: false, color: W.net)
                }
                props([("Rozhranie", n.id), ("Adresa IPv4", n.ipv4), ("Adresa IPv6", n.ipv6), ("Prijaté spolu", gb(n.totalIn)), ("Odoslané spolu", gb(n.totalOut))])
            }.padding(.top, 10)
        }
    }

    private func gpu(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            title("GPU", Info.chip)
            caption("% využitia", "100 %")
            Graph(values: h("gpu"), color: W.gpu).frame(height: 200)
            caption(axis, "0")
            HStack(spacing: 12) {
                VStack(spacing: 4) { caption("Renderovanie", "\(fmt(s.gpu.renderer, 0)) %"); Graph(values: h("gpu.r"), color: W.gpu).frame(height: 90) }
                VStack(spacing: 4) { caption("Geometria (tiler)", "\(fmt(s.gpu.tiler, 0)) %"); Graph(values: h("gpu.t"), color: W.gpu).frame(height: 90) }
            }.padding(.top, 6)
            HStack(alignment: .top, spacing: 40) {
                HStack(spacing: 26) {
                    Stat(label: "Využitie", value: "\(fmt(s.gpu.util, 0)) %")
                    Stat(label: "Zdieľaná pamäť GPU", value: gb(s.gpu.mem))
                }
                props([("Jadrá GPU", s.gpu.cores > 0 ? "\(s.gpu.cores)" : "–"), ("Typ pamäte", "Zjednotená s RAM")])
            }.padding(.top, 10)
        }
    }
}
