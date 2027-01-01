import AppKit
import Darwin
import IOKit
import SystemConfiguration

// MARK: - Data types

struct Proc: Identifiable {
    var pid: pid_t
    var ppid: pid_t
    var uid: uid_t
    var user: String
    var name: String
    var path: String
    var start: Double
    var suspended = false
    var zombie = false
    var efficiency = false
    var cpu = 0.0            // % of the whole CPU (0–100), as in Windows
    var mem: UInt64 = 0
    var disk: Double? = nil  // B/s; nil when macOS does not let us see it
    var net = 0.0            // B/s
    var gpu = 0.0            // %
    var energy = 0.0         // relative energy use from top, average of about a minute
    var threads: Int? = nil  // unknown until top reports
    var ports: [UInt16]? = nil  // listening TCP ports; nil when macOS does not let us see them
    var cpuTime: Double? = nil  // seconds since the process started
    var diskTotal: UInt64? = nil
    var leader: pid_t = 0
    var id: pid_t { pid }

    var status: String { zombie ? "Zombie" : suspended ? L("Suspended") : efficiency ? L("Efficiency mode") : "" }
}

enum Category: Int, CaseIterable {
    case app, background, system
    var title: String {
        switch self {
        case .app: return L("Apps")
        case .background: return L("Background processes")
        case .system: return L("macOS processes")
        }
    }
}

struct ProcGroup: Identifiable {
    var leader: Proc
    var name: String
    var category: Category
    var members: [Proc]      // including the leader
    var cpu = 0.0, net = 0.0, gpu = 0.0, energy = 0.0
    var disk: Double? = nil  // sum of the members we can see
    var mem: UInt64 = 0
    var id: pid_t { leader.pid }
}

struct MemInfo {
    var total: UInt64 = 0, app: UInt64 = 0, wired: UInt64 = 0, compressed: UInt64 = 0
    var cached: UInt64 = 0, free: UInt64 = 0, swapUsed: UInt64 = 0, swapTotal: UInt64 = 0
    var pressure = 1
    var used: UInt64 { app + wired + compressed }
    var percent: Double { total == 0 ? 0 : Double(used) / Double(total) * 100 }
}

struct DiskInfo: Identifiable {
    var id: String           // BSD name, e.g. disk0
    var model = "", size: UInt64 = 0, ssd = false
    var builtIn: Bool { model.hasPrefix("APPLE SSD") }     // the one the temperature sensor belongs to
    var active = 0.0, read = 0.0, write = 0.0
}

struct NetInfo: Identifiable {
    var id: String           // en0
    var name = "", ipv4 = "", ipv6 = "", wifi = false
    var down = 0.0, up = 0.0
    var totalIn: UInt64 = 0, totalOut: UInt64 = 0
}

struct GpuInfo { var util = 0.0, renderer = 0.0, tiler = 0.0; var temp: Double? = nil; var mem: UInt64 = 0; var cores = 0 }

struct Snapshot {
    var procs: [Proc] = []
    var groups: [ProcGroup] = []
    var cpu = 0.0, cpuUser = 0.0, cpuSystem = 0.0
    var cores: [Double] = []
    var threads = 0
    var mem = MemInfo()
    var disks: [DiskInfo] = []
    var nets: [NetInfo] = []
    var gpu = GpuInfo()
    var sensors = SensorValues()
    var battery: BatteryInfo? = nil
}

// MARK: - Helpers

func sysctlString(_ n: String) -> String? {
    var size = 0
    guard sysctlbyname(n, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var b = [CChar](repeating: 0, count: size)
    guard sysctlbyname(n, &b, &size, nil, 0) == 0 else { return nil }
    return String(cString: b)
}

func sysctlInt(_ n: String) -> Int? {
    var v: Int64 = 0
    var size = MemoryLayout<Int64>.size
    guard sysctlbyname(n, &v, &size, nil, 0) == 0 else { return nil }
    return Int(v)
}

@discardableResult
func runTool(_ path: String, _ args: [String]) -> (code: Int32, out: String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, error.localizedDescription) }
    let d = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: d, as: UTF8.self))
}

private func kinfoList(_ mib: [Int32]) -> [kinfo_proc] {
    var mib = mib
    var size = 0
    guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0 else { return [] }
    size += size / 8 + 4096
    let stride = MemoryLayout<kinfo_proc>.stride
    var buf = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 1)
    size = buf.count * stride
    guard sysctl(&mib, UInt32(mib.count), &buf, &size, nil, 0) == 0 else { return [] }
    return Array(buf.prefix(size / stride))
}

private func startTime(_ k: kinfo_proc) -> Double {
    let t = k.kp_proc.p_un.__p_starttime
    return Double(t.tv_sec) + Double(t.tv_usec) / 1e6
}

/// Start time of a process, used to verify that the PID was not reused.
func currentStart(_ pid: pid_t) -> Double? {
    guard let k = kinfoList([CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]).first(where: { $0.kp_proc.p_pid == pid }) else { return nil }
    return startTime(k)
}

/// TCP ports the process listens on, sorted. Nil without permission: other users' processes need root.
func listeningPorts(_ pid: pid_t) -> [UInt16]? {
    let stride = MemoryLayout<proc_fdinfo>.stride
    let need = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard need > 0 else { return nil }
    var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(need) / stride + 16)
    let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
    guard got > 0 else { return nil }
    var r: Set<UInt16> = []
    let size = Int32(MemoryLayout<socket_fdinfo>.size)
    for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
        var i = socket_fdinfo()
        guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &i, size) == size,
              i.psi.soi_kind == Int32(SOCKINFO_TCP), i.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
        r.insert(UInt16(truncatingIfNeeded: i.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport).byteSwapped)
    }
    return r.sorted()
}

// MARK: - Continuously running system tools

/// Runs a system tool in the background and reads its output line by line.
class ToolStream {
    fileprivate let lock = NSLock()
    private let command: String
    private var input: Pipe?
    private var pending = Data()

    init(_ command: String) { self.command = command }

    func start() {
        lock.lock(); defer { lock.unlock() }
        guard input == nil else { return }
        // nettop reads keys from stdin, and with a closed one (/dev/null) it spins at 130% CPU.
        // So the tool gets an open pipe. However the app ends, the pipe closes and the shell kills the tool at once.
        // Into a pipe the tools write in large blocks, so several measurements would arrive at once and
        // late. Into a terminal they write every line immediately.
        var master: Int32 = -1, slave: Int32 = -1
        var mode = termios()
        cfmakeraw(&mode)
        guard openpty(&master, &slave, nil, &mode, nil) == 0 else { return }
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        let p = Process(), stdin = Pipe(), out = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "exec 3<&0; LC_ALL=C \(command) <&3 & read x <&3; kill -9 $!"]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = stdin
        pending = Data()
        do { try p.run() } catch { close(master); return }
        try? out.close()        // only the tool keeps it, so reading ends when the tool does
        input = stdin
        Thread.detachNewThread { [weak self] in
            var buf = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = read(master, &buf, buf.count)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { break }
                self?.feed(Data(buf[0..<n]), from: stdin)
            }
            close(master)
        }
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        try? input?.fileHandleForWriting.close()
        input = nil
    }

    private func feed(_ d: Data, from source: Pipe) {
        lock.lock(); defer { lock.unlock() }
        guard source === input else { return }      // late output of a stopped run
        pending.append(d)
        while let nl = pending.firstIndex(of: 10) {
            let l = String(decoding: pending[pending.startIndex..<nl], as: UTF8.self)
            pending.removeSubrange(pending.startIndex...nl)
            line(l)
        }
    }

    /// Called with the lock held.
    fileprivate func line(_ l: String) {}
}

/// Network per process.
final class NetTop: ToolStream {
    private var last: [pid_t: UInt64] = [:]
    private var block: [pid_t: UInt64] = [:]
    private var blockTime = 0.0
    private var lastTime = 0.0
    private var current: [pid_t: Double] = [:]
    private var moved: [pid_t: UInt64] = [:]

    var rates: [pid_t: Double] { lock.lock(); defer { lock.unlock() }; return current }

    /// Bytes transferred since the previous call. The running nettop also counts connections closed meanwhile.
    func takeMoved() -> [pid_t: UInt64] { lock.lock(); defer { moved = [:]; lock.unlock() }; return moved }

    init() { super.init("/usr/bin/nettop -P -x -L 0 -s 2 -J bytes_in,bytes_out") }

    fileprivate override func line(_ l: String) {
        if l.hasPrefix(",bytes_in") { finish(); blockTime = ProcessInfo.processInfo.systemUptime; return }
        var f = l.split(separator: ",", omittingEmptySubsequences: false)
        if f.last?.isEmpty == true { f.removeLast() }
        guard f.count >= 3, let i = UInt64(f[f.count - 2]), let o = UInt64(f[f.count - 1]),
              let ps = f[f.count - 3].split(separator: ".").last, let pid = pid_t(ps) else { return }
        block[pid, default: 0] += i + o
    }

    private func finish() {
        guard !block.isEmpty else { return }
        let dt = blockTime - lastTime
        var r: [pid_t: Double] = [:]
        if lastTime > 0 {
            for (pid, b) in block {
                if dt > 0.1, let l = last[pid], b > l { r[pid] = Double(b - l) / dt }
                let l = last[pid] ?? 0
                let n = b >= l ? b - l : b      // a lower count belongs to a new process with the same PID
                if n > 0 { moved[pid, default: 0] += n }
            }
        }
        current = r
        last = block
        lastTime = blockTime
        block = [:]
    }
}

/// Memory, threads and energy use of all processes, and the CPU of kernel_task. Unlike this app, top may read
/// them without root. One pass costs about 0.3 s of CPU time, hence the 5 s period.
final class Top: ToolStream {
    struct Row { var mem: UInt64; var threads: Int; var cpu: Double; var energy: Double?; var time: Double }     // cpu: 100 = one core
    private var current: [pid_t: Row] = [:]
    private var passes = 0, lastPass = 0.0

    var rows: [pid_t: Row] {
        lock.lock(); defer { lock.unlock() }
        let now = Date().timeIntervalSince1970
        return current.filter { now - $0.value.time < 15 }
    }

    init() { super.init("/usr/bin/top -l 0 -s 5 -stats pid,th,mem,cpu,power") }

    fileprivate override func line(_ l: String) {
        let now = Date().timeIntervalSince1970
        if l.hasPrefix("PID") {
            current = current.filter { now - $0.value.time < 15 }
            passes = now - lastPass < 15 ? passes + 1 : 1
            lastPass = now
            return
        }
        // For example: 615    28/1   1775M-  39.9  41.2
        let f = l.split(separator: " ")
        guard f.count == 5, let pid = pid_t(f[0]), let th = Int(f[1].prefix { $0.isNumber }),
              let mem = Self.bytes(f[2]), let cpu = Double(f[3]), let power = Double(f[4]) else { return }
        // The first pass of top has nothing to compare with. Later values are smoothed, because they jump a lot.
        let old = current[pid]?.energy
        let energy = passes < 2 ? nil : old.map { $0 + (power - $0) * (1 - exp(-5.0 / 60)) } ?? power
        current[pid] = Row(mem: mem, threads: th, cpu: cpu, energy: energy, time: now)
    }

    private static func bytes(_ t: Substring) -> UInt64? {
        let digits = t.prefix { $0.isNumber }
        guard let n = UInt64(digits), let unit = t.dropFirst(digits.count).first,
              let i = Array("BKMGT").firstIndex(of: unit) else { return nil }
        return n << (10 * UInt64(i))
    }
}

// MARK: - Sampling

final class Sampler {
    private struct Prev { var start: Double; var cpu: Double; var disk: UInt64; var hasDisk: Bool }
    private var prev: [pid_t: Prev] = [:]
    private var prevGPU: [pid_t: UInt64] = [:]
    private var prevTicks: [[UInt32]] = []
    private var prevDisk: [String: (r: UInt64, w: UInt64, t: UInt64)] = [:]
    private var prevNet: [String: (i: UInt64, o: UInt64)] = [:]
    private var lastTime = 0.0
    private var paths: [pid_t: (start: Double, path: String)] = [:]
    private var users: [uid_t: String] = [:]
    private let ncpu = Double(ProcessInfo.processInfo.processorCount)
    private let tick: Double
    private var ifNames: [String: String] = [:]
    private var wifi: Set<String> = []
    private var ifNamesAge = 0
    private var ifConnected: Set<String> = []
    let nettop = NetTop()
    let top = Top()
    private let sensors = Sensors()
    private let battery = BatteryReader()
    /// For screenshots: shows only processes that ship with macOS.
    let demo = CommandLine.arguments.contains("--demo")

    private typealias RespFn = @convention(c) (pid_t) -> pid_t
    private let responsible: RespFn? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: RespFn.self) }

    init() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        tick = Double(tb.numer) / Double(tb.denom) / 1e9
    }

    /// Only the total CPU and memory load, for the menu bar while nothing else is visible.
    func sampleLoad() -> (cpu: Double, mem: Double, temp: Double?) {
        top.stop()
        var s = Snapshot()
        sampleCPU(&s)
        sampleMemory(&s)
        return (s.cpu, s.mem.percent, MenuBar.showsTemperature ? sensors.readCPU() : nil)
    }

    /// energy: measure energy use of processes even in administrator mode, where top is not needed otherwise.
    func sample(apps: [pid_t: String], useTop: Bool = true, energy: Bool = false) -> Snapshot {
        nettop.start()
        let now = ProcessInfo.processInfo.systemUptime
        let dt = lastTime > 0 ? max(now - lastTime, 0.05) : 0
        lastTime = now
        var s = Snapshot()
        sampleCPU(&s)
        sampleMemory(&s)
        sampleDisks(&s, dt)
        sampleNets(&s, dt)
        let gpuTimes = sampleGPU(&s)
        s.sensors = sensors.read()
        if s.sensors.gpu == nil { s.sensors.gpu = s.gpu.temp }
        s.battery = battery.read(system: s.sensors.power)
        s.procs = sampleProcs(dt, gpuTimes, useTop, energy)
        s.groups = group(&s.procs, apps)
        return s
    }

    // CPU time of other users' processes, which only ps may read without root.
    private func psTable() -> [pid_t: (rss: UInt64, cpu: Double)] {
        var r: [pid_t: (rss: UInt64, cpu: Double)] = [:]
        for line in runTool("/bin/ps", ["-axo", "pid=,rss=,time="]).out.split(separator: "\n") {
            let f = line.split(separator: " ")
            guard f.count == 3, let pid = pid_t(f[0]), let kb = UInt64(f[1]) else { continue }
            var secs = 0.0
            for part in f[2].replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "-", with: ":").split(separator: ":") {
                secs = secs * 60 + (Double(part) ?? 0)
            }
            r[pid] = (kb * 1024, secs)
        }
        return r
    }

    private func sampleProcs(_ dt: Double, _ gpuTimes: [pid_t: UInt64], _ useTop: Bool, _ energy: Bool) -> [Proc] {
        let list = kinfoList([CTL_KERN, KERN_PROC, KERN_PROC_ALL])
        let admin = AdminClient.shared.sample()
        let ps = admin == nil ? psTable() : [:]
        if admin == nil && useTop || energy { top.start() } else { top.stop() }     // the helper measures all but energy itself
        let all = top.rows
        let tops = admin == nil ? all : [:]
        let net = nettop.rates
        var out: [Proc] = []
        out.reserveCapacity(list.count)
        var next: [pid_t: Prev] = [:]
        var nextPaths: [pid_t: (start: Double, path: String)] = [:]
        var buf = [CChar](repeating: 0, count: 4096)

        for k in list {
            let pid = k.kp_proc.p_pid
            guard pid > 0 else { continue }
            let start = startTime(k)
            let uid = k.kp_eproc.e_ucred.cr_uid
            var path = ""
            if let c = paths[pid], c.start == start, !c.path.isEmpty { path = c.path }
            else if proc_pidpath(pid, &buf, 4096) > 0 { path = String(cString: buf) }
            nextPaths[pid] = (start, path)

            var comm = k.kp_proc.p_comm
            let short = withUnsafePointer(to: &comm) { $0.withMemoryRebound(to: CChar.self, capacity: 17) { String(cString: $0) } }
            var p = Proc(pid: pid, ppid: k.kp_eproc.e_ppid, uid: uid, user: userName(uid),
                         name: path.isEmpty ? short : (path as NSString).lastPathComponent, path: path, start: start)
            p.suspended = Int32(k.kp_proc.p_stat) == SSTOP
            p.zombie = Int32(k.kp_proc.p_stat) == SZOMB

            var cpuTime = 0.0
            var disk: UInt64 = 0
            var hasDisk = false, hasCPU = false
            var ri = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &ri) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            } == 0
            if let a = admin?[pid] {
                cpuTime = a.cpu; disk = a.disk; hasDisk = true
                p.mem = a.mem; p.threads = a.threads; p.efficiency = a.efficiency; p.ports = a.ports
            } else if ok {
                hasDisk = true
                cpuTime = Double(ri.ri_user_time + ri.ri_system_time) * tick
                disk = ri.ri_diskio_bytesread + ri.ri_diskio_byteswritten
                p.mem = ri.ri_phys_footprint
                var ti = proc_taskinfo()
                let sz = Int32(MemoryLayout<proc_taskinfo>.size)
                if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, sz) == sz { p.threads = Int(ti.pti_threadnum) }
                p.efficiency = isBackground(pid)
                p.ports = listeningPorts(pid)
            } else if let v = ps[pid] {
                hasCPU = true
                cpuTime = v.cpu
                p.mem = v.rss       // approximate, until top reports
                if let t = tops[pid], t.time >= start { p.mem = t.mem; p.threads = t.threads }
            }
            if hasDisk { p.disk = 0; p.diskTotal = disk; hasCPU = true }
            if hasCPU { p.cpuTime = cpuTime }
            if dt > 0, let old = prev[pid], old.start == start {
                p.cpu = min(max(0, (cpuTime - old.cpu) / dt / ncpu * 100), 100)
                if hasDisk { p.disk = old.hasDisk && disk > old.disk ? Double(disk - old.disk) / dt : 0 }
            }
            next[pid] = Prev(start: start, cpu: cpuTime, disk: disk, hasDisk: hasDisk)
            p.net = net[pid] ?? 0
            if let t = all[pid], t.time >= start { p.energy = t.energy ?? 0 }
            if dt > 0, let g = gpuTimes[pid], let old = prevGPU[pid], g > old {
                p.gpu = min(Double(g - old) / 1e9 / dt * 100, 100)
            }
            out.append(p)
        }
        // Only root can read the kernel directly.
        if let t = tops[0] {
            var p = Proc(pid: 0, ppid: 0, uid: 0, user: "root", name: "kernel_task", path: "", start: 0)
            p.mem = t.mem; p.threads = t.threads; p.energy = t.energy ?? 0
            p.cpu = min(t.cpu / ncpu, 100)
            out.append(p)
        } else if let a = admin?[0] {
            var p = Proc(pid: 0, ppid: 0, uid: 0, user: "root", name: "kernel_task", path: "", start: 0)
            p.mem = a.mem; p.threads = a.threads; p.disk = 0; p.cpuTime = a.cpu; p.diskTotal = a.disk; p.energy = all[0]?.energy ?? 0
            if dt > 0, let old = prev[0] {
                p.cpu = min(max(0, (a.cpu - old.cpu) / dt / ncpu * 100), 100)
                p.disk = a.disk > old.disk ? Double(a.disk - old.disk) / dt : 0
            }
            next[0] = Prev(start: 0, cpu: a.cpu, disk: a.disk, hasDisk: true)
            out.append(p)
        }
        prev = next
        prevGPU = gpuTimes
        paths = nextPaths
        return out
    }

    private func group(_ procs: inout [Proc], _ apps: [pid_t: String]) -> [ProcGroup] {
        let alive = Set(procs.map(\.pid))
        var members: [pid_t: [Proc]] = [:]
        for i in procs.indices {
            let pid = procs[i].pid
            var lead = pid
            if pid > 0, apps[pid] == nil, let r = responsible?(pid), r > 1, alive.contains(r) { lead = r }
            procs[i].leader = lead
            members[lead, default: []].append(procs[i])
        }
        return members.compactMap { lead, list in
            guard let l = list.first(where: { $0.pid == lead }) ?? list.first else { return nil }
            if demo, !l.path.hasPrefix("/System/"), !l.path.hasPrefix("/usr/") { return nil }
            let cat: Category
            if apps[lead] != nil { cat = .app }
            else if l.pid == 0 || ["/System/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/sbin/", "/Library/Apple/"].contains(where: l.path.hasPrefix) { cat = .system }
            else { cat = .background }
            var g = ProcGroup(leader: l, name: apps[lead] ?? displayName(l), category: cat, members: list)
            for p in list { g.cpu += p.cpu; g.mem += p.mem; if let d = p.disk { g.disk = (g.disk ?? 0) + d }; g.net += p.net; g.gpu += p.gpu; g.energy += p.energy }
            g.gpu = min(g.gpu, 100)
            return g
        }
    }

    private func displayName(_ p: Proc) -> String {
        if let b = appBundle(p.path) { return ((b as NSString).lastPathComponent as NSString).deletingPathExtension }
        return p.name
    }

    private func userName(_ uid: uid_t) -> String {
        if let u = users[uid] { return u }
        let n = getpwuid(uid).map { String(cString: $0.pointee.pw_name) } ?? "\(uid)"
        users[uid] = n
        return n
    }

    // MARK: CPU

    private func sampleCPU(_ s: inout Snapshot) {
        var count: natural_t = 0, infoCount: mach_msg_type_number_t = 0
        var info: processor_info_array_t?
        let host = mach_host_self()
        if host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS, let info {
            var ticks: [[UInt32]] = []
            for c in 0..<Int(count) { ticks.append((0..<4).map { UInt32(bitPattern: info[c * 4 + $0]) }) }
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
            if prevTicks.count == ticks.count {
                var u = 0.0, sy = 0.0, all = 0.0
                for c in ticks.indices {
                    let d = (0..<4).map { Double(ticks[c][$0] &- prevTicks[c][$0]) }   // user, system, idle, nice
                    let t = d.reduce(0, +)
                    s.cores.append(t > 0 ? (t - d[2]) / t * 100 : 0)
                    u += d[0] + d[3]; sy += d[1]; all += t
                }
                if all > 0 { s.cpuUser = u / all * 100; s.cpuSystem = sy / all * 100; s.cpu = s.cpuUser + s.cpuSystem }
            } else { s.cores = ticks.map { _ in 0 } }
            prevTicks = ticks
        }
        var pset: processor_set_name_t = 0
        if processor_set_default(host, &pset) == KERN_SUCCESS {
            var li = processor_set_load_info()
            var n = mach_msg_type_number_t(MemoryLayout<processor_set_load_info>.size / MemoryLayout<integer_t>.size)
            _ = withUnsafeMutablePointer(to: &li) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { processor_set_statistics(pset, PROCESSOR_SET_LOAD_INFO, $0, &n) }
            }
            s.threads = Int(li.thread_count)
            mach_port_deallocate(mach_task_self_, pset)
        }
        mach_port_deallocate(mach_task_self_, host)
    }

    // MARK: Memory

    private func sampleMemory(_ s: inout Snapshot) {
        var vm = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let ok = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(host, HOST_VM_INFO64, $0, &n) }
        }
        s.mem.total = ProcessInfo.processInfo.physicalMemory
        guard ok == KERN_SUCCESS else { return }
        let page = UInt64(getpagesize())
        let internalP = UInt64(vm.internal_page_count), purge = UInt64(vm.purgeable_count)
        s.mem.app = (internalP > purge ? internalP - purge : 0) * page
        s.mem.wired = UInt64(vm.wire_count) * page
        s.mem.compressed = UInt64(vm.compressor_page_count) * page
        s.mem.cached = (UInt64(vm.external_page_count) + purge) * page
        s.mem.free = s.mem.total > s.mem.used + s.mem.cached ? s.mem.total - s.mem.used - s.mem.cached : 0
        var sw = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &sw, &size, nil, 0) == 0 { s.mem.swapUsed = sw.xsu_used; s.mem.swapTotal = sw.xsu_total }
        s.mem.pressure = sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1
    }

    // MARK: IOKit

    private func services(_ cls: String, _ body: (io_registry_entry_t) -> Void) {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls), &it) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(it) }
        while case let e = IOIteratorNext(it), e != 0 { body(e); IOObjectRelease(e) }
    }

    private func prop(_ e: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(e, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private func search(_ e: io_registry_entry_t, _ key: String, up: Bool) -> Any? {
        IORegistryEntrySearchCFProperty(e, kIOServicePlane, key as CFString, kCFAllocatorDefault,
            IOOptionBits(up ? kIORegistryIterateRecursively | kIORegistryIterateParents : kIORegistryIterateRecursively))
    }

    private func sampleDisks(_ s: inout Snapshot, _ dt: Double) {
        services("IOBlockStorageDriver") { e in
            let link = (search(e, "Protocol Characteristics", up: true) as? [String: Any])?["Physical Interconnect"] as? String
            guard link != "Virtual Interface", let st = prop(e, "Statistics") as? [String: Any],
                  let bsd = search(e, "BSD Name", up: false) as? String else { return }
            func num(_ k: String) -> UInt64 { (st[k] as? NSNumber)?.uint64Value ?? 0 }
            let chars = search(e, "Device Characteristics", up: true) as? [String: Any]
            var d = DiskInfo(id: bsd)
            d.model = (chars?["Product Name"] as? String ?? "Disk").trimmingCharacters(in: .whitespaces)
            d.ssd = (chars?["Medium Type"] as? String) == "Solid State"
            d.size = (search(e, "Size", up: false) as? NSNumber)?.uint64Value ?? 0
            let r = num("Bytes (Read)"), w = num("Bytes (Write)"), t = num("Total Time (Read)") &+ num("Total Time (Write)")
            if dt > 0, let p = prevDisk[bsd] {
                d.read = r > p.r ? Double(r - p.r) / dt : 0
                d.write = w > p.w ? Double(w - p.w) / dt : 0
                d.active = t > p.t ? min(Double(t - p.t) / 1e9 / dt * 100, 100) : 0
            }
            prevDisk[bsd] = (r, w, t)
            s.disks.append(d)
        }
        s.disks.sort { $0.id < $1.id }
    }

    private func sampleGPU(_ s: inout Snapshot) -> [pid_t: UInt64] {
        var times: [pid_t: UInt64] = [:]
        services("IOAccelerator") { e in
            if let st = prop(e, "PerformanceStatistics") as? [String: Any] {
                func num(_ k: String) -> Double { (st[k] as? NSNumber)?.doubleValue ?? 0 }
                s.gpu.util = num("Device Utilization %")
                s.gpu.renderer = num("Renderer Utilization %")
                s.gpu.tiler = num("Tiler Utilization %")
                s.gpu.mem = UInt64(num("In use system memory"))
                // Reported by AMD graphics cards in Intel Macs.
                let t = num("Temperature(C)")
                if t > 1, t < 130 { s.gpu.temp = t }
            }
            s.gpu.cores = (prop(e, "gpu-core-count") as? NSNumber)?.intValue ?? 0
            var it: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(e, kIOServicePlane, &it) == KERN_SUCCESS else { return }
            defer { IOObjectRelease(it) }
            while case let c = IOIteratorNext(it), c != 0 {
                defer { IOObjectRelease(c) }
                guard let who = prop(c, "IOUserClientCreator") as? String, who.hasPrefix("pid "),
                      let pid = pid_t(who.dropFirst(4).prefix { $0.isNumber }),
                      let usage = prop(c, "AppUsage") as? [[String: Any]] else { continue }
                for u in usage { times[pid, default: 0] &+= (u["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0 }
            }
        }
        return times
    }

    // MARK: Network

    private func sampleNets(_ s: inout Snapshot, _ dt: Double) {
        var addr4: [String: String] = [:], addr6: [String: String] = [:]
        var ifa: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifa) == 0 {
            var cur = ifa
            while let a = cur?.pointee {
                cur = a.ifa_next
                guard let sa = a.ifa_addr else { continue }
                let fam = Int32(sa.pointee.sa_family)
                guard fam == AF_INET || fam == AF_INET6 else { continue }
                var h = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &h, socklen_t(h.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
                let n = String(cString: a.ifa_name)
                if fam == AF_INET { addr4[n] = addr4[n] ?? String(cString: h) } else { addr6[n] = addr6[n] ?? String(cString: h) }
            }
            freeifaddrs(ifa)
        }

        // Read the names again as soon as an adapter comes or goes, otherwise a new one would show only as "en7" at first.
        let connected = Set(addr4.keys)
        if ifNamesAge % 30 == 0 || connected != ifConnected {
            for i in (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface]) ?? [] {
                if let b = SCNetworkInterfaceGetBSDName(i) as String?, let n = SCNetworkInterfaceGetLocalizedDisplayName(i) as String? {
                    ifNames[b] = n
                    if SCNetworkInterfaceGetInterfaceType(i) == kSCNetworkInterfaceTypeIEEE80211 { wifi.insert(b) }
                }
            }
        }
        ifConnected = connected
        ifNamesAge += 1

        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0 else { return }
        len += 4096
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return }
        buf.withUnsafeBytes { raw in
            var off = 0
            while off + MemoryLayout<if_msghdr>.size <= len {
                let msgLen = Int(raw.loadUnaligned(fromByteOffset: off, as: UInt16.self))
                guard msgLen > 0 else { break }
                if Int32(raw[off + 3]) == RTM_IFINFO2, off + MemoryLayout<if_msghdr2>.size <= len {
                    let m = raw.loadUnaligned(fromByteOffset: off, as: if_msghdr2.self)
                    var nb = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(m.ifm_index), &nb) != nil {
                        let n = String(cString: nb)
                        if n.hasPrefix("en"), let ip = addr4[n] {
                            var i = NetInfo(id: n, name: ifNames[n] ?? n, ipv4: ip, ipv6: addr6[n] ?? "–", wifi: wifi.contains(n))
                            i.totalIn = m.ifm_data.ifi_ibytes
                            i.totalOut = m.ifm_data.ifi_obytes
                            if dt > 0, let p = prevNet[n] {
                                i.down = i.totalIn > p.i ? Double(i.totalIn - p.i) / dt : 0
                                i.up = i.totalOut > p.o ? Double(i.totalOut - p.o) / dt : 0
                            }
                            prevNet[n] = (i.totalIn, i.totalOut)
                            s.nets.append(i)
                        }
                    }
                }
                off += msgLen
            }
        }
        s.nets.sort { $0.id < $1.id }
    }
}

/// Efficiency mode. getpriority() always returns 0 for another process, so read the process flags.
func isBackground(_ pid: pid_t) -> Bool {
    var b = proc_bsdinfo()
    let n = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &b, n) == n && b.pbi_flags & 0x18000 != 0   // PROC_FLAG_DARWINBG | PROC_FLAG_EXT_DARWINBG
}

/// The nearest enclosing .app bundle of an executable path.
func appBundle(_ path: String) -> String? {
    guard let r = path.range(of: ".app/", options: .backwards) else { return nil }
    return String(path[..<r.lowerBound]) + ".app"
}
