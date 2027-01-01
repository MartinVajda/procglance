import AppKit
import SwiftUI

final class HostView<V: View>: NSHostingView<V> {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    var window: NSWindow!

    func applicationDidFinishLaunching(_ n: Notification) {
        signal(SIGPIPE, SIG_IGN)
        buildMenu()
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--page"), i + 1 < args.count, let p = Page(rawValue: args[i + 1]) { Model.shared.page = p }
        else if let s = UserDefaults.standard.string(forKey: "startPage"), let p = Page(rawValue: s) { Model.shared.page = p }

        window = NSWindow(contentRect: NSRect(origin: .zero, size: WindowSize.normal),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "ProcGlance"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 860, height: 480)
        window.contentView = HostView(rootView: RootView().environmentObject(Model.shared).ignoresSafeArea())
        window.center()
        window.setFrameAutosaveName("main")
        applySettings()
        Model.shared.window = window
        WindowSize.shared.attach(window)
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { self.window.makeFirstResponder(nil) }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let w = self?.window, e.window === w, w.attachedSheet == nil else { return e }
            return Model.shared.handleKey(e, inText: w.firstResponder is NSText) ? nil : e
        }
        NSApp.activate(ignoringOtherApps: true)
        Model.shared.start()
        UpdateCheck.shared.start()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            // Without a window the app lives only in the menu bar, not in the Dock.
            if MenuBar.enabled { DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) } }
        }
    }

    func showWindow() {
        MenuBar.shared.close()
        NSApp.setActivationPolicy(.regular)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Model.shared.wake()
    }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows v: Bool) -> Bool {
        // macOS counts a minimized window as visible, so a click on the Dock icon would do nothing.
        if !v || !window.isVisible || window.isMiniaturized { showWindow() }
        return false
    }

    /// Switching with Cmd-Tab also brings a minimized window back. Opening the menu bar panel does not.
    func applicationDidBecomeActive(_ n: Notification) {
        if window?.isMiniaturized == true, !MenuBar.shared.isOpen { showWindow() }
    }

    func applySettings() {
        let d = UserDefaults.standard
        switch CommandLine.arguments.contains("--dark") ? "dark" : d.string(forKey: "theme") ?? "system" {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
        WindowSize.shared.layoutButtons()
        window.level = d.bool(forKey: "onTop") ? .floating : .normal
        MenuBar.shared.update()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { !MenuBar.enabled }
    func applicationWillTerminate(_ n: Notification) { Model.shared.stop() }

    private func buildMenu() {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let i = NSMenuItem(), m = NSMenu(title: title)
            items.forEach(m.addItem)
            i.submenu = m
            main.addItem(i)
        }
        func item(_ t: String, _ a: Selector, _ k: String) -> NSMenuItem { NSMenuItem(title: t, action: a, keyEquivalent: k) }
        add("ProcGlance", [item(L("Hide ProcGlance"), #selector(NSApplication.hide(_:)), "h"),
                             item(L("Quit ProcGlance"), #selector(NSApplication.terminate(_:)), "q")])
        add(L("Edit"), [item(L("Cut"), #selector(NSText.cut(_:)), "x"), item(L("Copy"), #selector(NSText.copy(_:)), "c"),
                        item(L("Paste"), #selector(NSText.paste(_:)), "v"), item(L("Select All"), #selector(NSText.selectAll(_:)), "a")])
        func own(_ t: String, _ a: Selector, _ k: String, _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let i = item(t, a, k)
            i.target = self; i.keyEquivalentModifierMask = mods; i.tag = tag
            return i
        }
        let del = "\u{8}"
        add(L("View"), Page.allCases.enumerated().map { own($1.title, #selector(showPage(_:)), $1 == .settings ? "," : "\($0 + 1)", tag: $0) }
            + [.separator(), own(L("Find"), #selector(find), "f")])
        add(L("Process"), [own(L("Run new task"), #selector(runNew), "n"), .separator(),
                           own(L("End task"), #selector(endTask), del), own(L("Force quit"), #selector(forceQuit), del, [.command, .option]), .separator(),
                           own(L("Suspend or resume"), #selector(suspend), "p"), own(L("Efficiency mode"), #selector(efficiency), "e")])
        add(L("Window"), [item(L("Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m"),
                     item(L("Close"), #selector(NSWindow.performClose(_:)), "w")])
        NSApp.mainMenu = main
    }

    @objc private func showPage(_ i: NSMenuItem) { Model.shared.page = Page.allCases[i.tag] }
    @objc private func runNew() { Model.shared.showRun = true }
    @objc private func endTask() { Model.shared.endSelected() }
    @objc private func forceQuit() { Model.shared.endSelected(force: true) }
    @objc private func suspend() { Model.shared.toggleSuspend(Model.shared.allSelectedProcs) }
    @objc private func efficiency() { Model.shared.toggleEfficiency(Model.shared.allSelectedProcs) }
    @objc private func find() { Model.shared.focusSearch += 1 }

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        guard window.attachedSheet == nil else { return false }
        switch i.action {
        case #selector(endTask), #selector(forceQuit), #selector(suspend), #selector(efficiency):
            return !(window.firstResponder is NSText) && [.processes, .details, .users].contains(Model.shared.page) && !Model.shared.selection.isEmpty
        default: return true
        }
    }
}

@main
struct Main {
    static func main() {
        if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "--helper" { AdminHelper.main(Array(CommandLine.arguments.dropFirst(2))) }
        if CommandLine.arguments.contains("--selftest") { adminSelfTest(); historySelfTest(); updateSelfTest(); installerSelfTest(); sensorSelfTest(); batterySelfTest(); translationSelfTest(); return }
        if CommandLine.arguments.contains("--dump") { dump(); return }
        let app = NSApplication.shared
        let d = AppDelegate()
        app.delegate = d
        app.setActivationPolicy(.regular)
        withExtendedLifetime(d) { app.run() }
    }

    /// Prints the measured values so they can be compared with other tools.
    static func dump() {
        let s = Sampler()
        s.nettop.start()
        var apps: [pid_t: String] = [:]
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular { apps[a.processIdentifier] = a.localizedName }
        _ = s.sample(apps: apps)
        Thread.sleep(forTimeInterval: 8)      // two passes of top
        let t0 = Date()
        let r = s.sample(apps: apps)
        print("sample took \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        s.nettop.stop()
        s.top.stop()
        print("CPU \(fmt(r.cpu)) % (user \(fmt(r.cpuUser)), sys \(fmt(r.cpuSystem))), sum of processes \(fmt(r.procs.reduce(0) { $0 + $1.cpu })) %, threads \(r.threads)")
        print("RAM \(gb(r.mem.used)) / \(gb(r.mem.total)), app \(gb(r.mem.app)), wired \(gb(r.mem.wired)), compressed \(gb(r.mem.compressed)), cache \(gb(r.mem.cached)), swap \(gb(r.mem.swapUsed)), pressure \(r.mem.pressure)")
        for d in r.disks { print("Disk \(d.id) \(d.model) \(gbDec(d.size)) ssd=\(d.ssd) active \(fmt(d.active)) % r \(rate(d.read)) w \(rate(d.write))") }
        for n in r.nets { print("Network \(n.id) \(n.name) \(n.ipv4 == "" ? "no IP" : "has IP") ↓\(bits(n.down)) ↑\(bits(n.up))") }
        print("GPU \(r.gpu.util) % cores \(r.gpu.cores) memory \(gb(r.gpu.mem))")
        print("Temperature CPU \(r.sensors.cpu.map(degrees) ?? "–") GPU \(r.sensors.gpu.map(degrees) ?? "–") battery \(r.sensors.battery.map(degrees) ?? "–") SSD \(r.sensors.ssd.map(degrees) ?? "–") Wi-Fi \(r.sensors.wifi.map(degrees) ?? "–"), fans \(r.sensors.fans.map { fmt($0, 0) })")
        if let b = r.battery {
            print("Battery \(fmt(b.percent, 0)) % \(b.state), \(b.minutes.map(duration) ?? "–"), Mac \(b.system.map(watts) ?? "–"), battery \(watts(b.watts)), capacity \(b.health ?? -1) %, cycles \(b.cycles ?? -1)/\(b.designCycles ?? -1), service \(b.service.map(String.init) ?? "?")")
            for g in r.groups.sorted(by: { $0.energy > $1.energy }).prefix(6) { print("  energy \(g.name) \(fmt(g.energy))") }
        }
        for p in r.procs where ["kernel_task", "WindowServer", "launchd"].contains(p.name) {
            print("\(p.name) (\(p.user)) cpu \(fmt(p.cpu)) mem \(mb(p.mem)) threads \(p.threads.map(String.init) ?? "?")")
        }
        for p in r.procs where p.ports?.isEmpty == false { print("port \(p.pid) \(p.portText)") }
        for c in Category.allCases {
            let g = r.groups.filter { $0.category == c }.sorted { $0.mem > $1.mem }
            print("== \(c.title) (\(g.count))")
            for x in g.prefix(6) { print("  \(x.name) [\(x.members.count)] cpu \(fmt(x.cpu)) mem \(mb(x.mem)) disk \(x.disk.map(mbs) ?? "–") net \(mbits(x.net)) gpu \(fmt(x.gpu))") }
        }
    }
}
