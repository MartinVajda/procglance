import AppKit
import SwiftUI

// MARK: - launchd

struct LaunchItem: Identifiable {
    var label: String, path: String, kind: String, program: String
    var enabled: Bool, userScope: Bool
    var id: String { path }
}

struct Service: Identifiable {
    var label: String, pid: pid_t?, status: Int
    var id: String { label }
}

final class Launchd: ObservableObject {
    @Published var items: [LaunchItem] = []
    @Published var services: [Service] = []
    @Published var busy = false
    private let domain = "gui/\(getuid())"

    func loadItems() {
        busy = true
        DispatchQueue.global().async {
            func disabled(_ d: String) -> Set<String> {
                Set(runTool("/bin/launchctl", ["print-disabled", d]).out.split(separator: "\n").compactMap { l in
                    let p = l.components(separatedBy: "\"")
                    return p.count >= 3 && (p[2].contains("disabled") || p[2].contains("true")) ? p[1] : nil
                })
            }
            let user = disabled(self.domain), system = disabled("system")
            var r: [LaunchItem] = []
            for (dir, kind, scope) in [(NSHomeDirectory() + "/Library/LaunchAgents", L("User agent"), true),
                                       ("/Library/LaunchAgents", L("Agent for all users"), true),
                                       ("/Library/LaunchDaemons", L("System daemon"), false)] {
                for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".plist") {
                    let path = dir + "/" + f
                    let d = NSDictionary(contentsOfFile: path)
                    let label = d?["Label"] as? String ?? (f as NSString).deletingPathExtension
                    let prog = d?["Program"] as? String ?? (d?["ProgramArguments"] as? [String])?.first ?? d?["BundleProgram"] as? String ?? ""
                    let off = (scope ? user : system).contains(label)
                    r.append(LaunchItem(label: label, path: path, kind: kind, program: prog, enabled: !off, userScope: scope))
                }
            }
            r.sort { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
            DispatchQueue.main.async { self.items = r; self.busy = false }
        }
    }

    func setEnabled(_ i: LaunchItem, _ on: Bool, _ done: @escaping (String?) -> Void) {
        act([on ? "enable" : "disable", "\(domain)/\(i.label)"]) { done($0); self.loadItems() }
    }

    func loadServices() {
        busy = true
        DispatchQueue.global().async {
            let r = runTool("/bin/launchctl", ["list"]).out.split(separator: "\n").dropFirst().compactMap { l -> Service? in
                let f = l.split(separator: "\t")
                return f.count == 3 ? Service(label: String(f[2]), pid: pid_t(f[0]), status: Int(f[1]) ?? 0) : nil
            }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
            DispatchQueue.main.async { self.services = r; self.busy = false }
        }
    }

    enum Action { case start, stop, restart }
    func service(_ s: Service, _ a: Action, _ done: @escaping (String?) -> Void) {
        let t = "\(domain)/\(s.label)"
        let args = a == .start ? ["kickstart", t] : a == .stop ? ["kill", "SIGTERM", t] : ["kickstart", "-k", t]
        act(args) { done($0); DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.loadServices() } }
    }

    private func act(_ args: [String], _ done: @escaping (String?) -> Void) {
        DispatchQueue.global().async {
            let r = runTool("/bin/launchctl", args)
            DispatchQueue.main.async { done(r.code == 0 ? nil : r.out.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }
}

struct StartupPage: View {
    @EnvironmentObject var m: Model
    @StateObject private var l = Launchd()
    @State private var sel: String?

    var body: some View {
        let list = l.items.filter { m.search.isEmpty || $0.label.localizedStandardContains(m.search) || $0.program.localizedStandardContains(m.search) }
        let cur = l.items.first { $0.id == sel }
        VStack(spacing: 0) {
            PageHeader(title: L("Startup apps")) {
                Button { set(cur, true) } label: { Label(L("Enable"), systemImage: "checkmark") }.buttonStyle(FluentButton()).disabled(cur.map { $0.enabled || !$0.userScope } ?? true)
                Button { set(cur, false) } label: { Label(L("Disable"), systemImage: "nosign") }.buttonStyle(FluentButton()).disabled(cur.map { !$0.enabled || !$0.userScope } ?? true)
                Button { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!) } label: { Label(L("Login items"), systemImage: "arrow.up.forward.app") }.buttonStyle(FluentButton())
            }
            HStack(spacing: 0) {
                HeadCell(title: L("Name"), width: nil, active: false, asc: true) {}
                HeadCell(title: L("Type"), width: 150, active: false, asc: true) {}
                HeadCell(title: L("Status"), width: 90, active: false, asc: true) {}
                HeadCell(title: L("Program"), width: 330, active: false, asc: true) {}
            }.frame(height: 34).allowsHitTesting(false)
            Rectangle().fill(W.line).frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(list) { i in
                        HStack(spacing: 0) {
                            HStack(spacing: 8) { ProcIcon(path: i.program); Text(i.label); Spacer(minLength: 0) }.padding(.leading, 12).frame(maxWidth: .infinity)
                            Text(i.kind).foregroundStyle(W.dim).padding(.leading, 8).frame(width: 150, alignment: .leading)
                            Text(i.enabled ? L("Enabled") : L("Disabled")).padding(.leading, 8).frame(width: 90, alignment: .leading)
                            Text(i.program).foregroundStyle(W.dim).truncationMode(.middle).padding(.horizontal, 8).frame(width: 330, alignment: .leading).help(i.program)
                        }
                        .font(.system(size: 12)).lineLimit(1).frame(height: 30)
                        .modifier(RowBG(selected: sel == i.id)).onTapGesture { sel = i.id }
                        .contextMenu {
                            Button(i.enabled ? L("Disable") : L("Enable")) { set(i, !i.enabled) }.disabled(!i.userScope)
                            Button(L("Show configuration file")) { m.reveal(i.path) }
                            Button(L("Open program location")) { m.reveal(i.program) }.disabled(!i.program.hasPrefix("/"))
                        }
                    }
                }
                Text(L("Changes take effect the next time you log in. System daemons can't be changed here. Apps added in System Settings are under the Login items button."))
                    .font(.system(size: 11)).foregroundStyle(W.dim).padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.onAppear { l.loadItems() }
    }

    private func set(_ i: LaunchItem?, _ on: Bool) {
        guard let i else { return }
        l.setEnabled(i, on) { if let e = $0 { m.notice = Notice(title: L("The change failed"), text: e) } }
    }
}

struct ServicesPage: View {
    @EnvironmentObject var m: Model
    @StateObject private var l = Launchd()
    @State private var sel: String?

    var body: some View {
        let list = l.services.filter { m.search.isEmpty || $0.label.localizedStandardContains(m.search) || ($0.pid.map { String($0).hasPrefix(m.search) } ?? false) }
        let cur = l.services.first { $0.id == sel }
        VStack(spacing: 0) {
            PageHeader(title: L("Services")) {
                Button { act(cur, .start) } label: { Label(L("Start"), systemImage: "play") }.buttonStyle(FluentButton()).disabled(cur == nil || cur?.pid != nil)
                Button { act(cur, .stop) } label: { Label(L("Stop"), systemImage: "stop") }.buttonStyle(FluentButton()).disabled(cur?.pid == nil)
                Button { act(cur, .restart) } label: { Label(L("Restart"), systemImage: "arrow.clockwise") }.buttonStyle(FluentButton()).disabled(cur?.pid == nil)
                Button { l.loadServices() } label: { Label(L("Refresh"), systemImage: "arrow.triangle.2.circlepath") }.buttonStyle(FluentButton())
            }
            HStack(spacing: 0) {
                HeadCell(title: L("Name"), width: nil, active: false, asc: true) {}
                HeadCell(title: "PID", width: 80, active: false, asc: true, right: true) {}
                HeadCell(title: L("Status"), width: 130, active: false, asc: true) {}
                HeadCell(title: L("Last exit code"), width: 110, active: false, asc: true, right: true) {}
            }.frame(height: 34).allowsHitTesting(false)
            Rectangle().fill(W.line).frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(list) { s in
                        HStack(spacing: 0) {
                            HStack(spacing: 8) { Image(systemName: "gearshape.2").foregroundStyle(W.accent); Text(s.label); Spacer(minLength: 0) }.padding(.leading, 12).frame(maxWidth: .infinity)
                            Text(s.pid.map(String.init) ?? "").padding(.trailing, 8).frame(width: 80, alignment: .trailing)
                            Text(s.pid == nil ? L("Stopped") : L("Running")).foregroundStyle(s.pid == nil ? W.dim : W.text).padding(.leading, 8).frame(width: 130, alignment: .leading)
                            Text(String(s.status)).foregroundStyle(W.dim).padding(.trailing, 8).frame(width: 110, alignment: .trailing)
                        }
                        .font(.system(size: 12)).monospacedDigit().lineLimit(1).frame(height: 28)
                        .modifier(RowBG(selected: sel == s.id)).onTapGesture { sel = s.id }
                        .contextMenu {
                            Button(L("Start")) { act(s, .start) }.disabled(s.pid != nil)
                            Button(L("Stop")) { act(s, .stop) }.disabled(s.pid == nil)
                            Button(L("Restart")) { act(s, .restart) }.disabled(s.pid == nil)
                            if let p = s.pid { Divider(); Button(L("Go to details")) { m.search = ""; m.select(RowKey(pid: p, isGroup: false)); m.page = .details } }
                        }
                    }
                }
            }
        }.onAppear { l.loadServices() }
    }

    private func act(_ s: Service?, _ a: Launchd.Action) {
        guard let s else { return }
        l.service(s, a) { if let e = $0 { m.notice = Notice(title: L("Service \(s.label)"), text: e) } }
    }
}

// MARK: - Settings

struct SettingsPage: View {
    @EnvironmentObject var m: Model
    @AppStorage("theme") private var theme = "system"
    @AppStorage("interval") private var interval = 1.0
    @AppStorage("startPage") private var startPage = "processes"
    @AppStorage("windowsButtons") private var windowsButtons = false
    @AppStorage("onTop") private var onTop = false
    @AppStorage("menuBar") private var menuBar = false
    @AppStorage("menuBarTemp") private var menuBarTemp = false
    @AppStorage("cpuPerCore") private var cpuPerCore = false
    @AppStorage("checkUpdates") private var checkUpdates = true
    @ObservedObject private var update = UpdateCheck.shared

    private var updateText: String {
        if update.state == .checking { return L("Checking…") }
        if update.state == .failed { return L("The check failed. Try again later.") }
        if let v = update.available { return L("ProcGlance \(v) is available") }
        return update.state == .upToDate ? L("You have the latest version") : L("Asks GitHub for the latest version once a day")
    }

    private func card<C: View>(_ icon: String, _ t: String, _ sub: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 16)).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) { Text(t).font(.system(size: 13)); Text(sub).font(.system(size: 11)).foregroundStyle(W.dim) }
            Spacer()
            c().labelsHidden().fixedSize()
        }
        .padding(.horizontal, 16).frame(height: 62)
        .background(RoundedRectangle(cornerRadius: 5).fill(W.card)).overlay(RoundedRectangle(cornerRadius: 5).stroke(W.line))
    }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: L("Settings")) {}
            ScrollView { VStack(spacing: 5) {
                card("paintbrush", L("App theme"), L("Light, dark or match the system")) {
                    Picker(L("Theme"), selection: $theme) { Text(L("Use system setting")).tag("system"); Text(L("Light")).tag("light"); Text(L("Dark")).tag("dark") }
                }
                card("macwindow", L("Window buttons"), L("The look of close, minimize and maximize")) {
                    Picker(L("Window buttons"), selection: $windowsButtons) { Text(verbatim: "macOS").tag(false); Text(verbatim: "Windows").tag(true) }
                }
                card("house", L("Default start page"), L("The page shown when the app opens")) {
                    Picker(L("Page"), selection: $startPage) { ForEach(Page.allCases.filter { $0 != .settings }) { Text($0.title).tag($0.rawValue) } }
                }
                card("speedometer", L("Real-time update speed"), L("How often values are measured")) {
                    Picker(L("Speed"), selection: $interval) { Text(L("High (0.5 s)")).tag(0.5); Text(L("Normal (1 s)")).tag(1.0); Text(L("Low (4 s)")).tag(4.0); Text(L("Paused")).tag(0.0) }
                }
                card("pin", L("Always on top"), L("Keeps the window above others")) { Toggle(L("Always on top"), isOn: $onTop).toggleStyle(.switch) }
                card("menubar.rectangle", L("Show in menu bar"), L("CPU and memory at a glance. Closing the window then keeps the app running.")) {
                    Toggle(L("Show in menu bar"), isOn: $menuBar).toggleStyle(.switch)
                }
                if menuBar, m.snap.sensors.cpu != nil {
                    card("thermometer.medium", L("CPU temperature in menu bar"), L("The hottest sensor of the processor")) {
                        Toggle(L("CPU temperature in menu bar"), isOn: $menuBarTemp).toggleStyle(.switch)
                    }
                }
                card("cpu", L("CPU usage of processes"), L("What 100% means in the process lists")) {
                    Picker(L("CPU usage of processes"), selection: $cpuPerCore) { Text(L("Whole processor")).tag(false); Text(L("One core, as in Activity Monitor")).tag(true) }
                }
                card("arrow.down.circle", L("Notify about new versions"), updateText) {
                    HStack(spacing: 14) {
                        if update.available != nil { UpdateButton() }
                        else { Button(L("Check now")) { update.check() }.disabled(update.state == .checking) }
                        Toggle(L("Notify about new versions"), isOn: $checkUpdates).toggleStyle(.switch)
                    }
                }
                card("info.circle", "ProcGlance \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")", L("Free and open source (MIT License)")) {
                    Button(L("Open on GitHub")) { NSWorkspace.shared.open(URL(string: "https://github.com/MartinVajda/procglance")!) }
                }
            }.padding(20) }
        }
        .onChange(of: menuBar) { apply(); m.reschedule() }
        .onChange(of: menuBarTemp) { MenuBar.shared.refresh() }
        .onChange(of: checkUpdates) { update.settingChanged() }
        .onChange(of: theme) { apply() }
        .onChange(of: onTop) { apply() }
        .onChange(of: windowsButtons) { apply() }
        .onChange(of: interval) { m.reschedule() }
    }

    private func apply() { (NSApp.delegate as? AppDelegate)?.applySettings() }
}
