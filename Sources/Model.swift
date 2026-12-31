import AppKit
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case processes, performance, history, startup, users, details, services, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .processes: return L("Processes")
        case .performance: return L("Performance")
        case .history: return L("App history")
        case .startup: return L("Startup apps")
        case .users: return L("Users")
        case .details: return L("Details")
        case .services: return L("Services")
        case .settings: return L("Settings")
        }
    }
    var icon: String {
        switch self {
        case .processes: return "square.grid.2x2"
        case .performance: return "waveform.path.ecg.rectangle"
        case .history: return "clock.arrow.circlepath"
        case .startup: return "gauge.with.needle"
        case .users: return "person.2"
        case .details: return "list.bullet"
        case .services: return "puzzlepiece.extension"
        case .settings: return "gearshape"
        }
    }
}

struct Notice: Identifiable { let id = UUID(); var title: String; var text: String }

struct PendingKill: Identifiable {
    let id = UUID()
    var targets: [Proc]
    var name: String
    var force: Bool
    var system: Bool
    var several = false
}

final class Model: ObservableObject {
    static let shared = Model()
    static let points = 61

    @Published var snap = Snapshot()
    @Published var history: [String: [Double]] = [:]
    @Published var page: Page = .processes
    @Published var search = ""
    @Published var selection: Set<RowKey> = []
    @Published var openGroups: Set<pid_t> = []     // expanded tasks
    @Published var scrollTarget: RowKey?           // row the keyboard moved to
    weak var window: NSWindow?
    var cursor: RowKey?
    var anchor: RowKey?
    var visible: [RowKey] = []                     // rows of the current page in their order
    @Published var notice: Notice?
    @Published var pendingKill: PendingKill?
    @Published var showRun = false
    @Published var focusSearch = 0
    @Published var admin = false
    @Published var unlocking = false

    let appHistory = AppHistory()
    private let sampler = Sampler()
    private let queue = DispatchQueue(label: "sampler", qos: .userInitiated)
    private var timer: Timer?
    private var busy = false
    private var gap = false                        // only the total load was measured since the last snapshot
    private var icons: [String: NSImage] = [:]

    var interval: Double { UserDefaults.standard.object(forKey: "interval") as? Double ?? 1 }

    func start() {
        sampler.nettop.start()
        tick()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.tick() }
        reschedule()
    }

    func stop() {
        timer?.invalidate()
        queue.sync { sampler.nettop.stop(); sampler.top.stop() }
        AdminClient.shared.disconnect()
        appHistory.save()
    }

    /// Runs on the sampler queue.
    private func record(_ s: Snapshot, every seconds: Double) {
        guard !sampler.demo, appHistory.isDue(seconds) else { return }
        appHistory.record(s.groups, net: sampler.nettop.takeMoved())
    }

    private var runningApps: [pid_t: String] {
        var apps: [pid_t: String] = [:]
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular && a.processIdentifier > 0 {
            apps[a.processIdentifier] = a.localizedName ?? "?"
        }
        return apps
    }

    func toggleAdmin() {
        if admin { AdminClient.shared.disconnect(); admin = false; tick(); return }
        guard !unlocking else { return }
        unlocking = true
        DispatchQueue.global().async {
            let e = AdminClient.shared.unlock()
            DispatchQueue.main.async {
                self.unlocking = false
                self.admin = e == nil
                if let e, !e.isEmpty { self.notice = Notice(title: L("Administrator mode was not turned on"), text: e) }
                self.tick()
            }
        }
    }

    /// Sends a signal; for processes of other users it goes through the helper if it runs. Returns errno.
    private func send(_ p: Proc, _ sig: Int32) -> Int32 {
        guard p.pid > 1 else { return EPERM }
        if kill(p.pid, sig) == 0 { return 0 }
        let e = errno
        return e == EPERM ? AdminClient.shared.command("K", p.pid, p.start, sig) ?? e : e
    }

    private func reason(_ p: Proc, _ e: Int32) -> String {
        guard e == EPERM else { return String(cString: strerror(e)) }
        return admin ? L("macOS protects this process even from administrators") : L("the process belongs to \(p.user); turn on administrator mode")
    }

    func reschedule() {
        timer?.invalidate()
        guard interval > 0 || MenuBar.enabled else { return }
        let t = Timer(timeInterval: interval > 0 ? interval : 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.onlyMenuBar { self.tickLoad() } else { self.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Nothing but the menu bar item needs new values, so processes are not measured.
    private var onlyMenuBar: Bool {
        MenuBar.enabled && !MenuBar.shared.isOpen && (interval == 0 || window?.isVisible != true)
    }

    private func tickLoad() {
        guard !busy else { return }
        busy = true
        let apps = runningApps
        queue.async {
            var l: (cpu: Double, mem: Double, temp: Double?)
            if self.appHistory.isDue(30) {      // the app history needs processes now and then
                let s = self.sampler.sample(apps: apps, useTop: false)
                self.record(s, every: 30)
                l = (s.cpu, s.mem.percent, s.sensors.cpu)
            } else { l = self.sampler.sampleLoad() }
            DispatchQueue.main.async { MenuBar.shared.show(cpu: l.cpu, mem: l.mem, temp: l.temp); self.gap = true; self.busy = false }
        }
    }

    /// Measures at once after the window or the menu bar panel opens. Rates need a second sample.
    func wake() {
        tick()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { self.tick() }
    }

    func tick() {
        guard !busy else { return }
        busy = true
        let apps = runningApps
        let energy = page == .performance && UserDefaults.standard.string(forKey: "perfItem") == "battery"
        queue.async {
            let s = self.sampler.sample(apps: apps, energy: energy)
            self.record(s, every: 10)
            DispatchQueue.main.async { self.publish(s); self.busy = false }
        }
    }

    private func publish(_ s: Snapshot) {
        MenuBar.shared.show(cpu: s.cpu, mem: s.mem.percent, temp: s.sensors.cpu)
        var h = gap ? [:] : history     // graphs must not join values from before a gap
        gap = false
        func push(_ k: String, _ v: Double) {
            var a = h[k] ?? []
            a.append(v)
            if a.count > Self.points { a.removeFirst(a.count - Self.points) }
            h[k] = a
        }
        if s.cpu > 0 { push("cpu", s.cpu) }     // the very first sample has nothing to compare with
        for (i, c) in s.cores.enumerated() { push("core\(i)", c) }
        push("mem", s.mem.percent)
        for d in s.disks { push("disk.\(d.id)", d.active); push("read.\(d.id)", d.read); push("write.\(d.id)", d.write) }
        for n in s.nets { push("down.\(n.id)", n.down); push("up.\(n.id)", n.up) }
        push("gpu", s.gpu.util); push("gpu.r", s.gpu.renderer); push("gpu.t", s.gpu.tiler)
        for (k, v) in [("temp.cpu", s.sensors.cpu), ("temp.gpu", s.sensors.gpu), ("bat", s.battery?.system)] { if let v { push(k, v) } else { h[k] = nil } }
        history = h
        let on = AdminClient.shared.connected
        if admin != on { admin = on }
        let alive = Set(s.procs.map(\.pid))
        let kept = selection.filter { alive.contains($0.pid) }
        if kept.count != selection.count { selection = kept }
        snap = s
    }

    func icon(_ path: String) -> NSImage? {
        guard let b = appBundle(path) else { return nil }
        if let i = icons[b] { return i }
        let i = NSWorkspace.shared.icon(forFile: b)
        i.size = NSSize(width: 16, height: 16)
        icons[b] = i
        return i
    }

    // MARK: Selection and actions

    func end(group g: ProcGroup, force: Bool) {
        // Only the main process is asked to quit; it closes its own helpers.
        request(PendingKill(targets: force ? g.members : [g.leader], name: g.name, force: force, system: g.category == .system))
    }

    func end(proc p: Proc, force: Bool) {
        request(PendingKill(targets: [p], name: p.name, force: force, system: p.isSystem))
    }

    func request(_ k: PendingKill) {
        if k.targets.contains(where: { $0.pid <= 1 }) {
            notice = Notice(title: L("This process can't be ended"), text: L("\(k.name) is a core part of macOS. Your Mac would stop without it."))
        } else if k.force || k.system || k.several { pendingKill = k } else { perform(k) }
    }

    func perform(_ k: PendingKill) {
        var failed: [String] = []
        for p in k.targets {
            // The PID may belong to a different process by now.
            guard let st = currentStart(p.pid), st == p.start else { continue }
            if !k.force, let a = NSRunningApplication(processIdentifier: p.pid), a.activationPolicy == .regular {
                if !a.terminate() { failed.append(L("\(p.name): the app did not accept the request")) }
            } else {
                let e = send(p, k.force ? SIGKILL : SIGTERM)
                if e != 0, e != ESRCH { failed.append("\(p.name) (PID \(p.pid)): " + reason(p, e)) }
            }
        }
        if !failed.isEmpty { notice = Notice(title: L("The task could not be ended"), text: failed.prefix(5).joined(separator: "\n")) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.tick() }
    }

    func signal(_ p: Proc, _ sig: Int32) {
        guard currentStart(p.pid) == p.start else { return }
        let e = send(p, sig)
        if e != 0 { fail(p, e) }
        tick()
    }

    func toggleEfficiency(_ list: [Proc]) {
        guard let first = list.first else { return }
        let on = !first.efficiency
        for p in list where p.pid > 1 && currentStart(p.pid) == p.start {
            guard setpriority(PRIO_DARWIN_PROCESS, id_t(p.pid), on ? PRIO_DARWIN_BG : 0) != 0 else { continue }
            var e = errno
            if e == EPERM || e == EACCES { e = AdminClient.shared.command("E", p.pid, p.start, on ? 1 : 0) ?? EPERM }
            if e != 0 { fail(p, e); break }
        }
        tick()
    }

    private func fail(_ p: Proc, _ e: Int32) {
        notice = Notice(title: L("The action failed"), text: "\(p.name): \(reason(p, e)).")
    }

    func reveal(_ path: String) {
        guard !path.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: appBundle(path) ?? path)])
    }

    func searchOnline(_ name: String) {
        var c = URLComponents(string: "https://www.google.com/search")!
        c.queryItems = [URLQueryItem(name: "q", value: "macOS process \(name)")]
        if let u = c.url { NSWorkspace.shared.open(u) }
    }

    func runTask(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        DispatchQueue.global().async {
            let path = (t as NSString).expandingTildeInPath
            let r: (code: Int32, out: String)
            if FileManager.default.fileExists(atPath: path) || t.contains("://") { r = runTool("/usr/bin/open", [path]) }
            else {
                r = runTool("/usr/bin/open", ["-a", t])
                if r.code != 0 {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
                    p.arguments = ["-lc", t]
                    p.standardOutput = FileHandle.nullDevice
                    p.standardError = FileHandle.nullDevice
                    p.terminationHandler = { q in
                        guard q.terminationStatus == 127 else { return }
                        DispatchQueue.main.async { self.notice = Notice(title: L("Not found"), text: L("There is no app or command named “\(t)”. Check the name.")) }
                    }
                    try? p.run()
                    return
                }
            }
            if r.code != 0 { DispatchQueue.main.async { self.notice = Notice(title: L("Could not open"), text: r.out) } }
        }
    }
}

// MARK: - Formatting

/// Localized text. The English text is the key; translations are in Resources/<language>.lproj.
func L(_ key: String.LocalizationValue) -> String { String(localized: key) }
/// Percent sign, with a space before it where the language uses one.
let pc = ["cs", "de", "es", "fr", "ru", "sk"].contains(language) ? "\u{a0}%" : "%"
let language = String((Bundle.main.preferredLocalizations.first ?? "en").prefix { $0 != "-" })
let rtl = Locale.Language(identifier: language).characterDirection == .rightToLeft
/// Keeps a number in front of its unit inside right-to-left text.
func ltr(_ s: String) -> String { rtl ? "\u{2066}" + s + "\u{2069}" : s }
/// Regional number format, always with the digits 0-9, because process IDs and counts use them too.
private let numbers: Locale = {
    var c = Locale.Components(locale: .current)
    c.numberingSystem = .init("latn")
    return Locale(components: c)
}()
func fmt(_ v: Double, _ d: Int = 1) -> String { String(format: "%.\(d)f", locale: numbers, v) }
func pct(_ v: Double) -> String { (v < 0.05 ? "0" : fmt(v)) + pc }
/// Multiplier for the CPU share of a process: 1 = share of the whole processor, core count = per core.
var cpuFactor: Double { UserDefaults.standard.bool(forKey: "cpuPerCore") ? Double(ProcessInfo.processInfo.processorCount) : 1 }
func mb(_ b: UInt64) -> String { ltr(fmt(Double(b) / 1_048_576) + " MB") }
func gb(_ b: UInt64, _ d: Int = 1) -> String { ltr(fmt(Double(b) / 1_073_741_824, d) + " GB") }
func gbDec(_ b: UInt64) -> String { ltr(fmt(Double(b) / 1e9, 0) + " GB") }
func mbs(_ v: Double) -> String { ltr((v < 52_000 ? "0" : fmt(v / 1_048_576)) + " MB/s") }
func mbits(_ v: Double) -> String { ltr((v * 8 < 50_000 ? "0" : fmt(v * 8 / 1e6)) + " Mb/s") }
func rate(_ v: Double) -> String { ltr(v >= 1_048_576 ? fmt(v / 1_048_576) + " MB/s" : fmt(v / 1024, 0) + " kB/s") }
func bits(_ v: Double) -> String { ltr(v * 8 >= 1e6 ? fmt(v * 8 / 1e6) + " Mb/s" : fmt(v * 8 / 1e3, 0) + " kb/s") }
