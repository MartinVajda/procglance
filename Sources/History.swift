import SwiftUI

/// What one app used during one day.
struct AppUsage: Codable {
    var name: String
    var path: String
    var cpu = 0.0       // seconds of processor time
    var disk: Double?   // bytes; nil when macOS never let us see it
    var net = 0.0       // bytes

    var isSmall: Bool { cpu < 1 && (disk ?? 0) < 1_048_576 && net < 100_000 }
    mutating func add(_ u: AppUsage) {
        cpu += u.cpu; net += u.net
        if let d = u.disk { disk = (disk ?? 0) + d }
    }
}

/// Usage of apps by day, kept for 30 days in a file on this Mac. Records only while the app runs.
/// The totals that macOS keeps for every process are compared between two passes, so nothing is
/// lost when passes are far apart, except for processes that start and end between them.
final class AppHistory: ObservableObject {
    static let days = 30
    private struct File: Codable { var version = 1; var days: [String: [String: AppUsage]] = [:] }
    private struct Seen { var start: Double; var cpu: Double?; var disk: UInt64?; var app: String }

    /// Changes on the main thread after every pass.
    @Published private(set) var revision = 0

    private let lock = NSLock()
    private let url: URL
    private var file = File()
    private var seen: [pid_t: Seen] = [:]
    private var lastPass = 0.0
    private var lastSave = Date().timeIntervalSince1970
    private var changed = false

    init(folder: URL? = nil) {
        let dir = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ProcGlance")
        url = dir.appendingPathComponent("history.json")
        guard let d = try? Data(contentsOf: url) else { return }
        if let f = try? JSONDecoder().decode(File.self, from: d) { file = f }
        else {      // keep an unreadable file aside instead of overwriting it
            let old = dir.appendingPathComponent("history-unreadable.json")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
    }

    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    /// Keys of the last days, today first. They sort by date.
    private static func keys(_ n: Int, _ now: Date) -> [String] {
        (0..<n).compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: now).map(format.string) }
    }

    func isDue(_ seconds: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return abs(Date().timeIntervalSince1970 - lastPass) >= seconds
    }

    /// Adds what processes used since the previous pass. `net` holds bytes transferred since then.
    func record(_ groups: [ProcGroup], net: [pid_t: UInt64], now date: Date = Date()) {
        lock.lock()
        let now = date.timeIntervalSince1970
        var today: [String: AppUsage] = [:]
        var next: [pid_t: Seen] = [:]
        for g in groups {
            let app = appBundle(g.leader.path) ?? (g.leader.path.isEmpty ? g.name : g.leader.path)
            var u = AppUsage(name: g.name, path: g.leader.path)
            for p in g.members {
                if p.diskTotal != nil, u.disk == nil { u.disk = 0 }
                next[p.pid] = Seen(start: p.start, cpu: p.cpuTime, disk: p.diskTotal, app: app)
                if let old = seen[p.pid], old.start == p.start {
                    if let a = old.cpu, let b = p.cpuTime, b > a { u.cpu += b - a }
                    if let a = old.disk, let b = p.diskTotal, b > a { u.disk! += Double(b - a) }
                } else if lastPass > 0, p.start >= lastPass {       // started since the previous pass
                    u.cpu += p.cpuTime ?? 0
                    if let d = p.diskTotal { u.disk! += Double(d) }
                }
                u.net += Double(net[p.pid] ?? 0)
            }
            if u.cpu > 0 || (u.disk ?? 0) > 0 || u.net > 0 { today[app, default: AppUsage(name: g.name, path: g.leader.path)].add(u) }
        }
        let key = Self.format.string(from: date)
        for (pid, b) in net where next[pid] == nil {       // ended meanwhile
            if let a = seen[pid]?.app { if today[a] != nil { today[a]!.net += Double(b) } else { file.days[key]?[a]?.net += Double(b) } }
        }
        if !today.isEmpty {
            var d = file.days[key] ?? [:]
            for (a, u) in today {
                if var x = d[a] { x.add(u); x.name = u.name; x.path = u.path; d[a] = x } else { d[a] = u }
            }
            file.days[key] = d
            changed = true
        }
        seen = next
        lastPass = now
        let save = abs(now - lastSave) > 300
        lock.unlock()
        if save { self.save(now: date) }
        DispatchQueue.main.async { self.revision += 1 }
    }

    func save(now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        lastSave = now.timeIntervalSince1970
        guard changed else { return }
        let keep = Set(Self.keys(Self.days, now)), today = Self.format.string(from: now)
        file.days = file.days.filter { keep.contains($0.key) }
        for k in file.days.keys where k != today { file.days[k] = file.days[k]!.filter { !$0.value.isSmall } }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(file).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            changed = false
        } catch { NSLog("ProcGlance: history was not saved: \(error.localizedDescription)") }
    }

    func clear() {
        lock.lock()
        file = File()
        changed = true
        lock.unlock()
        save()
        revision += 1
    }

    struct Row: Identifiable { var id: String; var usage: AppUsage }

    /// Totals of the last days, and the first recorded day among them.
    func rows(days: Int, now: Date = Date()) -> (list: [Row], since: Date?) {
        lock.lock(); defer { lock.unlock() }
        var r: [String: AppUsage] = [:]
        var first: String?
        for k in Self.keys(days, now) {      // from today back, so the newest name wins
            guard let d = file.days[k] else { continue }
            first = k
            for (a, u) in d { if r[a] == nil { r[a] = u } else { r[a]!.add(u) } }
        }
        return (r.filter { !$0.value.isSmall }.map { Row(id: $0.key, usage: $0.value) }, first.flatMap(Self.format.date))
    }
}

// MARK: - Page

struct HistoryPage: View {
    @EnvironmentObject var m: Model
    @ObservedObject private var history = Model.shared.appHistory
    @AppStorage("historyDays") private var days = 7
    @AppStorage("menuBar") private var menuBar = false
    @State private var sort = Col.cpuTime
    @State private var asc = false
    @State private var rows: [AppHistory.Row] = []
    @State private var since: Date?
    @State private var clearing = false

    private var list: [AppHistory.Row] {
        rows.filter { m.search.isEmpty || $0.usage.name.localizedStandardContains(m.search) }.sorted { a, b in
            let x = a.usage, y = b.usage
            switch sort {
            case .cpuTime where x.cpu != y.cpu: return order(x.cpu, y.cpu, asc)
            case .disk where x.disk != y.disk: return order(x.disk ?? -1, y.disk ?? -1, asc)
            case .net where x.net != y.net: return order(x.net, y.net, asc)
            default:
                let c = x.name.localizedStandardCompare(y.name)
                if c == .orderedSame { return a.id < b.id }
                return (c == .orderedAscending) == (sort == .name ? asc : true)
            }
        }
    }

    private func reload() { (rows, since) = history.rows(days: days) }

    var body: some View {
        let list = self.list
        let top = (cpu: max(rows.map(\.usage.cpu).max() ?? 0, 1), disk: max(rows.compactMap(\.usage.disk).max() ?? 0, 1), net: max(rows.map(\.usage.net).max() ?? 0, 1))
        VStack(spacing: 0) {
            PageHeader(title: L("App history")) {
                Button { clearing = true } label: { Label(L("Clear history"), systemImage: "trash") }.buttonStyle(FluentButton()).disabled(rows.isEmpty)
                Picker(L("Period"), selection: $days) {
                    Text(L("Today")).tag(1); Text(L("7 days")).tag(7); Text(L("30 days")).tag(AppHistory.days)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            Text(note).font(.system(size: 11)).foregroundStyle(W.dim).padding(.horizontal, 20).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            Rectangle().fill(W.line).frame(height: 1)
            ColumnTable(layout: .history, headHeight: 34, sort: $sort, asc: $asc) { cols in
                ForEach(list) { r in row(r, cols, top) }
            }
        }
        .onAppear(perform: reload)
        .onChange(of: days) { reload() }
        .onReceive(history.$revision) { _ in DispatchQueue.main.async(execute: reload) }
        .alert(L("Clear the app history?"), isPresented: $clearing) {
            Button(L("Clear"), role: .destructive) { history.clear() }
            Button(L("Cancel"), role: .cancel) {}
        } message: { Text(L("Usage recorded so far will be deleted. This can't be undone.")) }
    }

    private var note: String {
        let from = since.map { L("Recorded since \($0.formatted(date: .abbreviated, time: .omitted)).") } ?? L("Recording has just started.")
        return from + " " + (menuBar ? L("Usage is recorded while ProcGlance runs, also with the window closed.")
                                     : L("Usage is recorded only while this window is open. To record all the time, turn on Show in menu bar in Settings."))
    }

    private func row(_ r: AppHistory.Row, _ cols: [ColW], _ top: (cpu: Double, disk: Double, net: Double)) -> some View {
        let u = r.usage
        return HStack(spacing: 0) {
            ForEach(cols) { c in
                switch c.col {
                case .cpuTime: HeatCell(text: duration(u.cpu), level: heat(u.cpu / top.cpu), width: c.w)
                case .disk:
                    if let d = u.disk { HeatCell(text: size(d), level: heat(d < 52_000 ? 0 : d / top.disk), width: c.w) }
                    else { HeatCell(text: "–", level: heat(0), width: c.w).help(diskHidden) }
                case .net: HeatCell(text: size(u.net), level: heat(u.net < 52_000 ? 0 : u.net / top.net), width: c.w)
                default:
                    HStack(spacing: 8) { ProcIcon(path: u.path); Text(u.name).font(.system(size: 13)).lineLimit(1); Spacer(minLength: 0) }
                        .padding(.leading, 20).frame(width: c.w).clipped().help(u.path)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(height: 30).modifier(RowBG(selected: false))
        .contextMenu {
            Button(L("Open file location")) { m.reveal(u.path) }.disabled(u.path.isEmpty)
            Button(L("Search online")) { m.searchOnline(u.name) }
        }
    }
}

/// Processor time as hours:minutes:seconds.
func duration(_ s: Double) -> String {
    let t = Int(s)
    return String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
}
func size(_ b: Double) -> String { ltr(b >= 1_073_741_824 ? fmt(b / 1_073_741_824) + " GB" : b < 52_000 ? "0 MB" : fmt(b / 1_048_576) + " MB") }

// MARK: - Self-test

func historySelfTest() {
    func check(_ n: String, _ ok: Bool) { print((ok ? "OK    " : "FAIL  ") + n) }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("procglance-test-\(getpid())")
    defer { try? FileManager.default.removeItem(at: dir) }
    func group(_ pid: pid_t, _ start: Double, _ cpu: Double?, _ disk: UInt64?) -> ProcGroup {
        var p = Proc(pid: pid, ppid: 1, uid: 501, user: "u", name: "tool\(pid)", path: "/opt/tool\(pid)", start: start)
        p.cpuTime = cpu; p.diskTotal = disk
        return ProcGroup(leader: p, name: p.name, category: .background, members: [p])
    }
    let mega: UInt64 = 1_048_576
    let day2 = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
    let day1 = Calendar.current.date(byAdding: .day, value: -1, to: day2)!
    let old = Calendar.current.date(byAdding: .day, value: -40, to: day2)!
    let t = day1.timeIntervalSince1970
    let h = AppHistory(folder: dir)
    func get(_ h: AppHistory, _ n: Int, _ id: Int) -> AppUsage? { h.rows(days: n, now: day2).list.first { $0.id == "/opt/tool\(id)" }?.usage }
    h.record([group(9, 1, 0, 0)], net: [:], now: old)
    h.record([group(9, 1, 50, 0)], net: [:], now: old.addingTimeInterval(10))
    h.record([group(1, 5, 1000, 500 * mega), group(3, 5, nil, nil)], net: [:], now: day1)
    check("usage from before the start is not counted", get(h, 30, 1) == nil)
    h.record([group(1, 5, 1010, 503 * mega), group(2, t + 5, 7, 2 * mega), group(3, 5, 900, 900 * mega)], net: [1: 5_000_000], now: day1.addingTimeInterval(10))
    let a = get(h, 30, 1), b = get(h, 30, 2)
    check("usage between passes is counted", a?.cpu == 10 && a?.disk == Double(3 * mega) && a?.net == 5_000_000)
    check("a new process counts from its start", b?.cpu == 7 && b?.disk == Double(2 * mega))
    check("values that become readable later are not counted at once", get(h, 30, 3) == nil)
    h.record([group(1, 5, 1030, 503 * mega), group(2, t + 5000, 4, 0)], net: [3: 4_000_000], now: day2)
    check("days are separate", get(h, 1, 1)?.cpu == 20 && get(h, 7, 1)?.cpu == 30)
    check("a reused PID does not mix processes", get(h, 1, 2)?.cpu == 4)
    h.record([group(4, 5, 10, nil)], net: [:], now: day2.addingTimeInterval(10))
    h.record([group(4, 5, 20, nil)], net: [:], now: day2.addingTimeInterval(20))
    check("unknown disk use is not shown as zero", get(h, 1, 4)?.cpu == 10 && get(h, 1, 4)?.disk == nil)
    h.save(now: day2)
    let again = AppHistory(folder: dir)
    check("history survives a restart", get(again, 7, 1)?.cpu == 30 && get(again, 7, 1)?.net == 5_000_000)
    check("days older than 30 are dropped", again.rows(days: 60, now: day2).list.allSatisfy { $0.id != "/opt/tool9" })
    again.clear()
    check("clearing removes everything", AppHistory(folder: dir).rows(days: 30, now: day2).list.isEmpty)
    try? Data("broken".utf8).write(to: dir.appendingPathComponent("history.json"))
    check("an unreadable file is kept aside", AppHistory(folder: dir).rows(days: 30).list.isEmpty && FileManager.default.fileExists(atPath: dir.appendingPathComponent("history-unreadable.json").path))
}
