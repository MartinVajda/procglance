import CryptoKit
import Darwin
import Foundation
import LocalAuthentication

// Administrator mode. The app opens a private socket and, after the user authenticates, starts a copy
// of itself as root. The copy connects back and exits together with the app. Because root connects to
// the app and not the other way round, no other program can send commands to the helper.

struct AdminRow { var cpu: Double; var disk: UInt64; var mem: UInt64; var threads: Int; var efficiency: Bool; var ports: [UInt16]? }

private func writeAll(_ fd: Int32, _ s: String) -> Bool {
    let b = Array(s.utf8)
    var off = 0
    while off < b.count {
        let n = b[off...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        if n < 0, errno == EINTR { continue }
        if n <= 0 { return false }
        off += n
    }
    return true
}

private final class LineReader {
    let fd: Int32
    private var buf: [UInt8] = []
    private var pos = 0
    init(_ fd: Int32) { self.fd = fd }
    func next() -> String? {
        while true {
            if let nl = buf[pos...].firstIndex(of: 10) {
                defer { pos = nl + 1 }
                return String(decoding: buf[pos..<nl], as: UTF8.self)
            }
            buf.removeFirst(pos); pos = 0
            var tmp = [UInt8](repeating: 0, count: 65536)
            let n = read(fd, &tmp, tmp.count)
            if n < 0, errno == EINTR { continue }
            if n <= 0 { return nil }
            buf += tmp[0..<n]
        }
    }
}

private func address(_ path: String) -> sockaddr_un? {
    var a = sockaddr_un()
    a.sun_family = sa_family_t(AF_UNIX)
    let b = Array(path.utf8)
    guard b.count < MemoryLayout.size(ofValue: a.sun_path) else { return nil }
    withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: b) }
    return a
}

// MARK: - Root side

enum AdminHelper {
    static func main(_ args: [String]) -> Never {
        signal(SIGPIPE, SIG_IGN)
        guard getuid() == 0 || geteuid() == 0, args.count == 3, let uid = uid_t(args[1]), let pid = pid_t(args[2]),
              var a = address(args[0]) else { exit(2) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        var pu: uid_t = 0, pg: gid_t = 0, pp: pid_t = 0
        var n = socklen_t(MemoryLayout<pid_t>.size)
        guard ok == 0, getpeereid(fd, &pu, &pg) == 0, pu == uid,
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pp, &n) == 0, pp == pid else { exit(3) }
        serve(fd)
        exit(0)
    }

    /// Knows only three commands: S (sample), K (signal), E (efficiency mode).
    static func serve(_ fd: Int32) {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        let tick = Double(tb.numer) / Double(tb.denom) / 1e9
        let r = LineReader(fd)
        while let line = r.next() {
            let f = line.split(separator: " ")
            var reply = "R \(EINVAL)\n"
            if f.first == "S" { reply = sample(tick) }
            else if f.count == 4, let pid = pid_t(f[1]), let start = Double(f[2]), let v = Int32(f[3]) {
                if pid <= 1 { reply = "R \(EPERM)\n" }
                else if currentStart(pid) != start { reply = "R \(ESRCH)\n" }
                else if f[0] == "K", [SIGTERM, SIGKILL, SIGSTOP, SIGCONT].contains(v) { reply = "R \(kill(pid, v) == 0 ? 0 : errno)\n" }
                else if f[0] == "E" { reply = "R \(setpriority(PRIO_DARWIN_PROCESS, id_t(pid), v != 0 ? PRIO_DARWIN_BG : 0) == 0 ? 0 : errno)\n" }
            }
            if !writeAll(fd, reply) { return }
        }
    }

    private static func sample(_ tick: Double) -> String {
        var pids = [pid_t](repeating: 0, count: 8192)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var out = ""
        for pid in Set(pids.prefix(max(n, 0))).union([0]) {
            var ti = proc_taskinfo(), ri = rusage_info_v4()
            let sz = Int32(MemoryLayout<proc_taskinfo>.size)
            let hasTask = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, sz) == sz
            let hasUsage = withUnsafeMutablePointer(to: &ri) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            } == 0
            guard hasTask || hasUsage else { continue }
            let cpu = Double(hasUsage ? ri.ri_user_time + ri.ri_system_time : ti.pti_total_user + ti.pti_total_system) * tick
            let mem = hasUsage && ri.ri_phys_footprint > 0 ? ri.ri_phys_footprint : ti.pti_resident_size
            let eff = pid > 0 && isBackground(pid)
            let ports = listeningPorts(pid).map { "p" + $0.map(String.init).joined(separator: ",") } ?? "-"
            out += "\(pid) \(cpu) \(ri.ri_diskio_bytesread + ri.ri_diskio_byteswritten) \(mem) \(ti.pti_threadnum) \(eff ? 1 : 0) \(ports)\n"
        }
        return out + ".\n"
    }
}

// MARK: - App side

final class AdminClient {
    static let shared = AdminClient()
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var reader: LineReader?

    var connected: Bool { lock.lock(); defer { lock.unlock() }; return fd >= 0 }

    func attach(_ f: Int32) {
        lock.lock(); defer { lock.unlock() }
        var t = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(f, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        drop()
        fd = f
        reader = LineReader(f)
    }

    func disconnect() { lock.lock(); drop(); lock.unlock() }
    private func drop() { if fd >= 0 { close(fd) }; fd = -1; reader = nil }

    func sample() -> [pid_t: AdminRow]? {
        lock.lock(); defer { lock.unlock() }
        guard fd >= 0, let reader else { return nil }
        guard writeAll(fd, "S\n") else { drop(); return nil }
        var r: [pid_t: AdminRow] = [:]
        while let l = reader.next() {
            if l == "." { return r }
            let f = l.split(separator: " ")
            guard f.count == 7, let pid = pid_t(f[0]), let c = Double(f[1]), let d = UInt64(f[2]), let m = UInt64(f[3]), let t = Int(f[4]) else { continue }
            r[pid] = AdminRow(cpu: c, disk: d, mem: m, threads: t, efficiency: f[5] == "1",
                               ports: f[6] == "-" ? nil : f[6].dropFirst().split(separator: ",").compactMap { UInt16($0) })
        }
        drop()
        return nil
    }

    /// Returns errno (0 = success), or nil when the helper is not running.
    func command(_ c: String, _ pid: pid_t, _ start: Double, _ v: Int32) -> Int32? {
        lock.lock(); defer { lock.unlock() }
        guard fd >= 0, let reader else { return nil }
        guard writeAll(fd, "\(c) \(pid) \(start) \(v)\n"), let l = reader.next(), l.hasPrefix("R ") else { drop(); return nil }
        return Int32(l.dropFirst(2))
    }

    /// Authenticates the user and starts the helper. Call off the main thread.
    /// Uses Touch ID when sudo allows it and the sensor is available, otherwise the macOS password dialog.
    /// Returns an error text, "" when cancelled, nil on success.
    func unlock() -> String? {
        guard let exe = Bundle.main.executablePath, let data = FileManager.default.contents(atPath: exe) else { return L("The app file was not found.") }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        var tmpl = Array((NSTemporaryDirectory() + "su.XXXXXX").utf8CString)
        guard mkdtemp(&tmpl) != nil else { return String(cString: strerror(errno)) }
        let dir = String(cString: tmpl), path = dir + "/s"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        guard var a = address(path) else { return L("The path to the temporary folder is too long.") }
        let l = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(l) }
        let bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(l, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard bound == 0, listen(l, 4) == 0 else { return String(cString: strerror(errno)) }

        // Root runs its own copy with a verified hash, not a file that could be swapped in the meantime.
        let sh = """
        set -e; trap '' HUP; T=$(/usr/bin/mktemp -d /private/var/root/procglance.XXXXXX); /bin/cp "$1" "$T/ProcGlance-helper"; \
        [ "$(/usr/bin/shasum -a 256 "$T/ProcGlance-helper" | /usr/bin/cut -d' ' -f1)" = "$2" ] || { /bin/rm -rf "$T"; exit 9; }; \
        ( "$T/ProcGlance-helper" --helper "$3" "$4" "$5"; /bin/rm -rf "$T" ) >/dev/null 2>&1 </dev/null &
        """
        let args = [exe, hash, path, String(getuid()), String(getpid())]
        var started = false
        if TouchID.ready {
            // -k: always authenticate again. Without a terminal sudo cannot ask for a password, so on failure it exits and the password dialog follows.
            started = runTool("/usr/bin/sudo", ["-k", "/bin/sh", "-c", sh, "sh"] + args).code == 0
        }
        if !started, let e = runAsAdmin(sh, args,
                                        prompt: L("ProcGlance wants to read system process details and end system processes.")) { return e }

        let end = Date().addingTimeInterval(10)
        while Date() < end {
            var p = pollfd(fd: l, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 1000) > 0 else { continue }
            let c = accept(l, nil, nil)
            var u: uid_t = 1, g: gid_t = 0
            if c >= 0, getpeereid(c, &u, &g) == 0, u == 0 { attach(c); return nil }
            if c >= 0 { close(c) }
        }
        return L("The helper did not connect.")
    }
}

/// Runs a script as root through the macOS password dialog. Returns an error text, "" when cancelled, nil on success.
func runAsAdmin(_ sh: String, _ args: [String], prompt: String) -> String? {
    let script = """
    on run argv
    set c to "/bin/sh -c " & quoted form of (item 1 of argv) & " sh"
    repeat with i from 3 to count of argv
    set c to c & " " & quoted form of (item i of argv)
    end repeat
    do shell script c with prompt (item 2 of argv) with administrator privileges
    end run
    """
    let r = runTool("/usr/bin/osascript", ["-e", script, sh, prompt] + args)
    if r.code == 0 { return nil }
    return r.out.contains("-128") ? "" : r.out.trimmingCharacters(in: .whitespacesAndNewlines)
}

// MARK: - Touch ID

/// If the user already allows Touch ID for sudo (pam_tid.so in /etc/pam.d/sudo_local), the app uses it.
/// It never changes that setting: macOS protects the file even from root started by an app.
enum TouchID {
    static let file = "/etc/pam.d/sudo_local"
    /// The sensor can be used right now (not with the lid closed or when locked out).
    static var available: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) }
    static var enabled: Bool {
        ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").components(separatedBy: "\n")
            .contains { $0.hasPrefix("auth") && $0.contains("pam_tid.so") }
    }
    static var ready: Bool { enabled && available }
}

// MARK: - Self-test without root

func adminSelfTest() {
    signal(SIGPIPE, SIG_IGN)
    var s: [Int32] = [0, 0]
    socketpair(AF_UNIX, SOCK_STREAM, 0, &s)
    let far = s[1]
    Thread.detachNewThread { AdminHelper.serve(far); close(far) }
    let c = AdminClient()
    c.attach(s[0])
    func check(_ n: String, _ ok: Bool) { print((ok ? "OK    " : "FAIL  ") + n) }
    columnSelfTest(check)
    windowSelfTest(check)
    func spawn() -> (Process, pid_t, Double) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["60"]
        try! p.run()
        return (p, p.processIdentifier, currentStart(p.processIdentifier)!)
    }
    let t = Date()
    let r = c.sample() ?? [:]
    print("rows \(r.count), \(Int(Date().timeIntervalSince(t) * 1000)) ms")
    check("sample contains this app", (r[getpid()]?.mem ?? 0) > 0)
    let l = socket(AF_INET, SOCK_STREAM, 0)      // listens on a free port chosen by the system
    var a = sockaddr_in(), n = socklen_t(MemoryLayout<sockaddr_in>.size)
    a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = UInt32(INADDR_LOOPBACK).bigEndian
    withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(l, $0, n); listen(l, 1); getsockname(l, $0, &n) } }
    check("listening port is found", a.sin_port != 0 && c.sample()?[getpid()]?.ports?.contains(a.sin_port.byteSwapped) == true)
    close(l)
    check("closed port is gone", c.sample()?[getpid()]?.ports?.contains(a.sin_port.byteSwapped) == false)
    let (p, pid, st) = spawn()
    check("wrong start time is refused", c.command("K", pid, st + 1, SIGKILL) == ESRCH && p.isRunning)
    check("launchd is refused", c.command("K", 1, currentStart(1) ?? 0, SIGTERM) == EPERM)
    check("kernel_task is refused", c.command("K", 0, 0, SIGTERM) == EPERM)
    check("signal outside the allowlist is refused", c.command("K", pid, st, SIGHUP) == EINVAL && p.isRunning)
    check("efficiency mode", c.command("E", pid, st, 1) == 0 && c.sample()?[pid]?.efficiency == true)
    check("ending a process", c.command("K", pid, st, SIGTERM) == 0)
    p.waitUntilExit()
    check("the process really ended", p.terminationReason == .uncaughtSignal)
    check("the connection is still alive", c.sample() != nil)
    c.disconnect()
    check("returns nil after disconnecting", c.sample() == nil && !c.connected)

    print("Touch ID: available \(TouchID.available), allowed for sudo \(TouchID.enabled)")
}
