import SwiftUI

struct ProcessesPage: View {
    @EnvironmentObject var m: Model
    @AppStorage("grouped") private var grouped = true
    @AppStorage("memPercent") private var memPercent = false
    @State private var sort = Col.name
    @State private var asc = true
    @AppStorage("cpuPerCore") private var cpuPerCore = false
    @State private var closed: Set<Category> = []

    private enum Row: Identifiable {
        case header(Category, Int), group(ProcGroup), child(Proc)
        var id: String {
            switch self {
            case .header(let c, _): return "h\(c.rawValue)"
            case .group(let g): return "g\(g.id)"
            case .child(let p): return "c\(p.pid)"
            }
        }
        var key: RowKey? {
            switch self {
            case .header: return nil
            case .group(let g): return RowKey(pid: g.id, isGroup: true)
            case .child(let p): return RowKey(pid: p.pid, isGroup: false)
            }
        }
    }

    private func sorted(_ g: [ProcGroup]) -> [ProcGroup] {
        g.sorted { a, b in
            switch sort {
            case .cpu where a.cpu != b.cpu: return order(a.cpu, b.cpu, asc)
            case .mem where a.mem != b.mem: return order(a.mem, b.mem, asc)
            case .disk where a.disk != b.disk: return order(a.disk ?? -1, b.disk ?? -1, asc)
            case .net where a.net != b.net: return order(a.net, b.net, asc)
            case .gpu where a.gpu != b.gpu: return order(a.gpu, b.gpu, asc)
            case .pid: return order(a.id, b.id, asc)
            case .user where a.leader.user != b.leader.user: return order(a.leader.user, b.leader.user, asc)
            case .status where a.leader.status != b.leader.status: return order(a.leader.status, b.leader.status, asc)
            default:
                let c = a.name.localizedStandardCompare(b.name)
                if c == .orderedSame { return a.id < b.id }
                return (c == .orderedAscending) == (sort == .name ? asc : true)
            }
        }
    }

    private var rows: [Row] {
        let q = m.search
        let all = m.snap.groups.filter { g in q.isEmpty || g.name.localizedStandardContains(q) || g.members.contains { $0.matches(q) } }
        func expand(_ list: [ProcGroup]) -> [Row] {
            sorted(list).flatMap { g -> [Row] in
                guard g.members.count > 1, m.openGroups.contains(g.id) else { return [.group(g)] }
                return [.group(g)] + g.members.sorted { $0.pid == g.id ? $1.pid != g.id : ($1.pid != g.id && ($0.name, $0.pid) < ($1.name, $1.pid)) }.map { .child($0) }
            }
        }
        // Sorting by load uses one flat list, so the heaviest processes come first whatever their type.
        guard grouped, !sort.isLoad else { return expand(all) }
        return Category.allCases.flatMap { c -> [Row] in
            let g = all.filter { $0.category == c }
            return g.isEmpty ? [] : [.header(c, g.count)] + (closed.contains(c) ? [] : expand(g))
        }
    }

    private func memText(_ b: UInt64) -> String { memPercent ? pct(Double(b) / Double(max(m.snap.mem.total, 1)) * 100) : mb(b) }

    var body: some View {
        let s = m.snap
        let rows = self.rows
        let _ = m.visible = rows.compactMap(\.key)
        let disk = s.disks.map(\.active).max() ?? 0
        let net = s.nets.reduce(0) { $0 + $1.down + $1.up }
        VStack(spacing: 0) {
            PageHeader(title: L("Processes")) {
                AdminButton()
                RunButton()
                EndButton()
                Button { m.toggleEfficiency(m.allSelectedProcs) } label: { Label(L("Efficiency mode"), systemImage: "leaf") }
                    .buttonStyle(FluentButton()).disabled(m.selection.isEmpty).help(L("Efficiency mode"))
                Menu {
                    Toggle(L("Group by type"), isOn: $grouped)
                    Toggle(L("Memory as percentage"), isOn: $memPercent)
                    Toggle(L("CPU per core, as in Activity Monitor"), isOn: $cpuPerCore)
                    Menu(L("Columns")) { ColumnChoices(layout: .processes) }
                    Divider()
                    Button(L("Expand all")) { m.openGroups = Set(s.groups.map(\.id)); closed = [] }
                    Button(L("Collapse all")) { m.openGroups = [] }
                } label: { Label(L("View"), systemImage: "list.bullet.indent") }
                    .menuStyle(.button).buttonStyle(FluentButton()).fixedSize()
            }
            ColumnTable(layout: .processes, headHeight: 62, sort: $sort, asc: $asc, summary: { c in
                switch c {
                case .cpu: return (fmt(s.cpu, 0) + pc, heat(s.cpu / 100))
                case .mem: return (fmt(s.mem.percent, 0) + pc, heat(s.mem.percent / 100))
                case .disk: return (fmt(disk, 0) + pc, heat(disk / 100))
                case .net: return (fmt(net * 8 / 1e6, 0) + " Mb/s", heat(net / 12_500_000))
                case .gpu: return (fmt(s.gpu.util, 0) + pc, heat(s.gpu.util / 100))
                default: return nil
                }
            }) { cols in
                ForEach(rows) { r in
                    switch r {
                    case .header(let c, let n): header(c, n)
                    case .group(let g): groupRow(g, cols)
                    case .child(let p): childRow(p, cols)
                    }
                }
            }
        }
    }

    private func header(_ c: Category, _ n: Int) -> some View {
        Button { if closed.remove(c) == nil { closed.insert(c) } } label: {
            HStack(spacing: 8) {
                Image(systemName: closed.contains(c) ? "chevron.forward" : "chevron.down").font(.system(size: 9)).frame(width: 12)
                Text(verbatim: "\(c.title) (\(n))").font(.system(size: 13, weight: .semibold)).foregroundStyle(W.accent)
                Spacer()
            }.padding(.leading, 10).frame(height: 38).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func cells(_ cols: [ColW], _ p: Proc, _ cpu: Double, _ mem: UInt64, _ disk: Double?, _ net: Double, _ gpu: Double) -> some View {
        ForEach(cols.dropFirst()) { c in
            switch c.col {
            case .cpu: HeatCell(text: pct(cpu * cpuFactor), level: heat(cpu < 0.05 ? 0 : cpu / 100), width: c.w)
            case .mem: HeatCell(text: memText(mem), level: heat(Double(mem) / Double(max(m.snap.mem.total, 1))), width: c.w)
            case .disk: DiskCell(disk: disk, width: c.w)
            case .net: HeatCell(text: mbits(net), level: heat(net * 8 < 50_000 ? 0 : net / 12_500_000), width: c.w)
            case .gpu: HeatCell(text: pct(gpu), level: heat(gpu < 0.05 ? 0 : gpu / 100), width: c.w)
            case .pid: Text(String(p.pid)).font(.system(size: 12)).monospacedDigit().padding(.trailing, 8).frame(width: c.w, alignment: .trailing)
            case .user: Text(p.user).font(.system(size: 12)).lineLimit(1).padding(.leading, 8).frame(width: c.w, alignment: .leading)
            default:
                HStack(spacing: 4) {
                    if p.status == L("Efficiency mode") { Image(systemName: "leaf.fill").foregroundStyle(.green) }
                    if p.status == L("Suspended") { Image(systemName: "pause.circle").foregroundStyle(.orange) }
                    Text(p.status).lineLimit(1)
                }.font(.system(size: 11)).foregroundStyle(W.dim).padding(.leading, 8).frame(width: c.w, alignment: .leading)
            }
        }
    }

    private func groupRow(_ g: ProcGroup, _ cols: [ColW]) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                if g.members.count > 1 {
                    Button { if m.openGroups.remove(g.id) == nil { m.openGroups.insert(g.id) } } label: {
                        Image(systemName: m.openGroups.contains(g.id) ? "chevron.down" : "chevron.forward").font(.system(size: 9)).frame(width: 20, height: 30).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(m.openGroups.contains(g.id) ? L("Collapse") : L("Expand"))
                } else { Color.clear.frame(width: 20, height: 1) }
                ProcIcon(path: g.leader.path)
                Text(g.name + (g.members.count > 1 ? " (\(g.members.count))" : "")).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 0)
            }.padding(.leading, 14).frame(width: cols[0].w)
            cells(cols, g.leader, g.cpu, g.mem, g.disk, g.net, g.gpu)
            Spacer(minLength: 0)
        }
        .frame(height: 30)
        .modifier(RowBG(selected: m.isSelected(RowKey(pid: g.id, isGroup: true))))
        .onTapGesture { m.click(RowKey(pid: g.id, isGroup: true)) }
        .contextMenu { ProcMenu(proc: g.leader, group: g) }
    }

    private func childRow(_ p: Proc, _ cols: [ColW]) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                ProcIcon(path: p.path)
                Text(p.name).font(.system(size: 13)).lineLimit(1)
                Text(verbatim: "\(String(p.pid))").font(.system(size: 11)).foregroundStyle(W.dim)
                Spacer(minLength: 0)
            }.padding(.leading, 64).frame(width: cols[0].w).clipped()
            cells(cols, p, p.cpu, p.mem, p.disk, p.net, p.gpu)
            Spacer(minLength: 0)
        }
        .frame(height: 30)
        .modifier(RowBG(selected: m.isSelected(RowKey(pid: p.pid, isGroup: false))))
        .onTapGesture { m.click(RowKey(pid: p.pid, isGroup: false)) }
        .contextMenu { ProcMenu(proc: p) }
    }
}

// MARK: - Details

struct DetailsPage: View {
    @EnvironmentObject var m: Model
    @State private var sort = Col.name
    @State private var asc = true

    private var list: [Proc] {
        m.snap.procs.filter { $0.matches(m.search) }.sorted { a, b in
            switch sort {
            case .pid: return order(a.pid, b.pid, asc)
            case .cpu where a.cpu != b.cpu: return order(a.cpu, b.cpu, asc)
            case .mem where a.mem != b.mem: return order(a.mem, b.mem, asc)
            case .disk where a.disk != b.disk: return order(a.disk ?? -1, b.disk ?? -1, asc)
            case .net where a.net != b.net: return order(a.net, b.net, asc)
            case .gpu where a.gpu != b.gpu: return order(a.gpu, b.gpu, asc)
            case .threads where a.threads != b.threads: return order(a.threads ?? -1, b.threads ?? -1, asc)
            case .ports where a.ports?.first != b.ports?.first:     // processes with a port always come first
                guard let x = a.ports?.first, let y = b.ports?.first else { return a.ports?.first != nil }
                return order(x, y, asc)
            case .user where a.user != b.user: return order(a.user, b.user, asc)
            case .status where a.status != b.status: return order(a.status, b.status, asc)
            case .path where a.path != b.path: return order(a.path, b.path, asc)
            default:
                let c = a.name.localizedStandardCompare(b.name)
                if c == .orderedSame { return a.pid < b.pid }
                return (c == .orderedAscending) == (sort == .name ? asc : true)
            }
        }
    }

    var body: some View {
        let list = self.list
        let _ = m.visible = list.map { RowKey(pid: $0.pid, isGroup: false) }
        VStack(spacing: 0) {
            PageHeader(title: L("Details")) {
                AdminButton(); RunButton(); EndButton()
                Menu { ColumnChoices(layout: .details) } label: { Label(L("Columns"), systemImage: "rectangle.split.3x1") }
                    .menuStyle(.button).buttonStyle(FluentButton()).fixedSize()
            }
            ColumnTable(layout: .details, headHeight: 34, sort: $sort, asc: $asc) { cols in
                ForEach(list, id: \.rowID) { row($0, cols) }
            }
        }
    }

    @ViewBuilder private func text(_ c: Col, _ p: Proc) -> some View {
        switch c {
        case .pid: Text(String(p.pid))
        case .status: Text(p.status.isEmpty ? L("Running") : p.status).foregroundStyle(W.dim)
        case .user: Text(p.user)
        case .cpu: Text(fmt(p.cpu * cpuFactor))
        case .mem: Text(mb(p.mem))
        case .threads: Text(p.threads.map(String.init) ?? "–")
        case .disk: Text(p.disk.map(mbs) ?? "–").help(p.disk == nil ? diskHidden : "")
        case .net: Text(mbits(p.net))
        case .gpu: Text(pct(p.gpu))
        case .ports: Text(p.portText).help(p.ports == nil ? L("Ports of this process are visible only in administrator mode") : p.portText)
        case .path: Text(p.path).foregroundStyle(W.dim).truncationMode(.middle).help(p.path)
        case .name: HStack(spacing: 8) { ProcIcon(path: p.path); Text(p.name) }
        case .cpuTime: EmptyView()      // only in the app history
        }
    }

    private func row(_ p: Proc, _ cols: [ColW]) -> some View {
        HStack(spacing: 0) {
            ForEach(cols) { c in
                text(c.col, p).padding(c.col.right ? .trailing : .leading, 8).frame(width: c.w, alignment: c.col.right ? .trailing : .leading)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12)).monospacedDigit().lineLimit(1).frame(height: 26)
        .modifier(RowBG(selected: m.isSelected(RowKey(pid: p.pid, isGroup: false))))
        .onTapGesture { m.click(RowKey(pid: p.pid, isGroup: false)) }
        .contextMenu { ProcMenu(proc: p) }
    }
}

// MARK: - Users

struct UsersPage: View {
    @EnvironmentObject var m: Model
    @State private var open: Set<String> = []

    var body: some View {
        let users = self.users
        let _ = m.visible = users.filter { open.contains($0.name) }.flatMap { $0.procs.map { RowKey(pid: $0.pid, isGroup: false) } }
        VStack(spacing: 0) {
            PageHeader(title: L("Users")) { RunButton(); EndButton() }
            HStack(spacing: 0) {
                HeadCell(title: L("User"), width: nil, active: false, asc: true) {}
                HeadCell(title: L("CPU"), width: 90, active: false, asc: true, right: true) {}
                HeadCell(title: L("Memory"), width: 110, active: false, asc: true, right: true) {}
                HeadCell(title: L("Disk"), width: 100, active: false, asc: true, right: true) {}
                HeadCell(title: L("Network"), width: 100, active: false, asc: true, right: true) {}
            }.frame(height: 34).allowsHitTesting(false)
            Rectangle().fill(W.line).frame(height: 1)
            KeyScroll {
                ForEach(users, id: \.name) { u in
                    userRow(u)
                    if open.contains(u.name) { ForEach(u.procs, id: \.rowID) { procRow($0) } }
                }
            }
        }
    }

    private struct User { var name: String; var procs: [Proc]; var cpu = 0.0, net = 0.0; var disk: Double?; var mem: UInt64 = 0 }

    private var users: [User] {
        var d: [String: User] = [:]
        for p in m.snap.procs where p.matches(m.search) {
            var u = d[p.user] ?? User(name: p.user, procs: [])
            u.procs.append(p)
            u.cpu += p.cpu; if let d = p.disk { u.disk = (u.disk ?? 0) + d }; u.net += p.net; u.mem += p.mem
            d[p.user] = u
        }
        return d.values.map { u in
            var u = u
            u.procs.sort { (a: Proc, b: Proc) -> Bool in
                let c = a.name.localizedStandardCompare(b.name)
                return c == .orderedSame ? a.pid < b.pid : c == .orderedAscending
            }
            return u
        }.sorted { (a: User, b: User) -> Bool in a.mem == b.mem ? a.name < b.name : a.mem > b.mem }
    }

    private func userRow(_ u: User) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: open.contains(u.name) ? "chevron.down" : "chevron.forward").font(.system(size: 9)).frame(width: 12)
                Image(systemName: u.name.hasPrefix("_") || u.name == "root" ? "gearshape" : "person.crop.circle").foregroundStyle(W.accent)
                Text(verbatim: "\(u.name) (\(u.procs.count))").font(.system(size: 13))
                Spacer(minLength: 0)
            }.padding(.leading, 12).frame(maxWidth: .infinity)
            cells(u.cpu, u.mem, u.disk, u.net)
        }
        .frame(height: 30).modifier(RowBG(selected: false))
        .onTapGesture { if open.remove(u.name) == nil { open.insert(u.name) } }
    }

    private func procRow(_ p: Proc) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) { ProcIcon(path: p.path); Text(p.name).font(.system(size: 13)).lineLimit(1); Spacer(minLength: 0) }
                .padding(.leading, 56).frame(maxWidth: .infinity)
            cells(p.cpu, p.mem, p.disk, p.net)
        }
        .frame(height: 30).modifier(RowBG(selected: m.isSelected(RowKey(pid: p.pid, isGroup: false))))
        .onTapGesture { m.click(RowKey(pid: p.pid, isGroup: false)) }.contextMenu { ProcMenu(proc: p) }
    }

    private func cells(_ cpu: Double, _ mem: UInt64, _ disk: Double?, _ net: Double) -> some View {
        HStack(spacing: 0) {
            HeatCell(text: pct(cpu * cpuFactor), level: heat(cpu < 0.05 ? 0 : cpu / 100), width: 90)
            HeatCell(text: mb(mem), level: heat(Double(mem) / Double(max(m.snap.mem.total, 1))), width: 110)
            DiskCell(disk: disk, width: 100)
            HeatCell(text: mbits(net), level: heat(net * 8 < 50_000 ? 0 : net / 12_500_000), width: 100)
        }
    }
}
