import AppKit
import SwiftUI

// MARK: - Colors, Windows 11 (Fluent)

func dyn(_ light: UInt32, _ dark: UInt32, _ la: Double = 1, _ da: Double = 1) -> Color {
    func c(_ h: UInt32, _ a: Double) -> NSColor {
        NSColor(srgbRed: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255, alpha: a)
    }
    return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? c(dark, da) : c(light, la) })
}

enum W {
    static let mica = dyn(0xF3F3F3, 0x202020)
    static let panel = dyn(0xFBFBFB, 0x272727)
    static let card = dyn(0xFFFFFF, 0x2D2D2D)
    static let line = dyn(0x000000, 0xFFFFFF, 0.08, 0.08)
    static let hover = dyn(0x000000, 0xFFFFFF, 0.04, 0.06)
    static let press = dyn(0x000000, 0xFFFFFF, 0.065, 0.09)
    static let text = dyn(0x1A1A1A, 0xFFFFFF)
    static let dim = dyn(0x5D5D5D, 0xC5C5C5)
    static let accent = dyn(0x0067C0, 0x4CC2FF)
    static let onAccent = dyn(0xFFFFFF, 0x000000)
    static let heat = dyn(0x0078D4, 0x2B88D8)
    static let cpu = dyn(0x117DBB, 0x4FB3E8)
    static let mem = dyn(0x8B12AE, 0xC56BE0)
    static let disk = dyn(0x4DA60C, 0x7BC943)
    static let net = dyn(0xA74F01, 0xE08B3E)
    static let gpu = dyn(0x0F7B7B, 0x3FC1C1)
    static let battery = dyn(0x9A6B00, 0xE3B341)
}

private struct CompactKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues { var compact: Bool { get { self[CompactKey.self] } set { self[CompactKey.self] = newValue } } }

struct FluentButton: ButtonStyle {
    var primary = false
    @State private var hover = false
    @Environment(\.isEnabled) private var on
    @Environment(\.compact) private var compact
    func makeBody(configuration c: Configuration) -> some View {
        c.label
            .font(.system(size: compact ? 12 : 13)).lineLimit(1)
            .foregroundStyle(primary ? W.onAccent : W.text)
            .padding(.horizontal, compact ? 7 : 11).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 4).fill(primary ? W.accent.opacity(c.isPressed ? 0.8 : hover ? 0.9 : 1) : c.isPressed ? W.press : hover ? W.hover : .clear))
            .opacity(on ? 1 : 0.4)
            .contentShape(Rectangle())
            .onHover { hover = $0 && on }
    }
}

// MARK: - Window frame

struct DragArea: NSViewRepresentable {
    final class V: NSView {
        override func mouseDown(with e: NSEvent) {
            if e.clickCount == 2 { WindowSize.shared.toggle() } else { window?.performDrag(with: e) }
        }
    }
    func makeNSView(context: Context) -> V { V() }
    func updateNSView(_ v: V, context: Context) {}
}

struct CaptionButton: View {
    var icon: String, label: String, close = false, action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(hover && close ? .white : W.text)
                .frame(width: 46, height: 44)
                .background(hover ? (close ? Color(red: 0.77, green: 0.17, blue: 0.11) : W.press) : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }.accessibilityLabel(label).help(label)
    }
}

struct TitleBar: View {
    @EnvironmentObject var m: Model
    @ObservedObject private var size = WindowSize.shared
    @AppStorage("windowsButtons") private var windowsButtons = false
    @FocusState private var focused: Bool
    var body: some View {
        ZStack {
            DragArea()
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 20, height: 20)
                Text("ProcGlance").font(.system(size: 12))
                Spacer()
            }.padding(.leading, size.buttonsFirst ? 88 : 15).allowsHitTesting(false)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(W.dim)
                TextField(L("Type a name, user, PID or :port to search"), text: $m.search)
                    .textFieldStyle(.plain).font(.system(size: 13)).focused($focused)
                if !m.search.isEmpty {
                    Button { m.search = "" } label: { Image(systemName: "xmark").font(.system(size: 10)) }.buttonStyle(.plain).accessibilityLabel(L("Clear search"))
                }
            }
            .padding(.horizontal, 10).frame(width: 360, height: 32)
            .background(RoundedRectangle(cornerRadius: 4).fill(W.card))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(W.line))
            .overlay(alignment: .bottom) { Rectangle().fill(focused ? W.accent : W.dim.opacity(0.5)).frame(height: focused ? 2 : 1).padding(.horizontal, 2) }
            if windowsButtons {
                HStack(spacing: 0) {
                    Spacer()
                    CaptionButton(icon: "minus", label: L("Minimize")) { m.window?.miniaturize(nil) }
                    CaptionButton(icon: size.maximized ? "square.on.square" : "square", label: size.maximized ? L("Restore") : L("Maximize")) { size.toggle() }
                    CaptionButton(icon: "xmark", label: L("Close"), close: true) { m.window?.close() }
                }
            }
        }
        .frame(height: WindowSize.barHeight)
        .onChange(of: m.focusSearch) { focused = true }
    }
}

struct NavItem: View {
    var page: Page, open: Bool
    @EnvironmentObject var m: Model
    @State private var hover = false
    var body: some View {
        let sel = m.page == page
        Button { m.page = page } label: {
            HStack(spacing: 14) {
                Image(systemName: page.icon).font(.system(size: 15)).frame(width: 20)
                if open { Text(page.title).font(.system(size: 13)).lineLimit(1); Spacer(minLength: 0) }
            }
            .padding(.horizontal, 10).frame(width: open ? 230 : 40, height: 36, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 4).fill(sel ? W.press : hover ? W.hover : .clear))
            .overlay(alignment: .leading) { if sel { Capsule().fill(W.accent).frame(width: 3, height: 16) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }.help(page.title).accessibilityLabel(page.title)
        .accessibilityAddTraits(sel ? .isSelected : [])
    }
}

struct RootView: View {
    @EnvironmentObject var m: Model
    @AppStorage("navOpen") private var navOpen = false
    var body: some View {
        VStack(spacing: 0) {
            TitleBar()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Button { withAnimation(.easeOut(duration: 0.15)) { navOpen.toggle() } } label: {
                        Image(systemName: "line.3.horizontal").font(.system(size: 15)).frame(width: 40, height: 36).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(L("Navigation"))
                    ForEach(Page.allCases.filter { $0 != .settings }) { NavItem(page: $0, open: navOpen) }
                    Spacer()
                    NavItem(page: .settings, open: navOpen)
                }
                .padding(.horizontal, 5).padding(.bottom, 6)
                VStack(spacing: 0) {
                    UpdateBanner()
                    Group {
                        switch m.page {
                        case .processes: ProcessesPage()
                        case .performance: PerformancePage()
                        case .history: HistoryPage()
                        case .startup: StartupPage()
                        case .users: UsersPage()
                        case .details: DetailsPage()
                        case .services: ServicesPage()
                        case .settings: SettingsPage()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(W.panel)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 8))
                .overlay(UnevenRoundedRectangle(topLeadingRadius: 8).stroke(W.line))
            }
        }
        .foregroundStyle(W.text)
        .background(W.mica)
        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
        .sheet(isPresented: $m.showRun) { RunSheet() }
        .alert(m.notice?.title ?? "", isPresented: Binding(get: { m.notice != nil }, set: { if !$0 { m.notice = nil } })) {
            Button("OK") {}
        } message: { Text(m.notice?.text ?? "") }
        .confirmationDialog(killTitle, isPresented: Binding(get: { m.pendingKill != nil }, set: { if !$0 { m.pendingKill = nil } }), presenting: m.pendingKill) { k in
            Button(k.force ? L("Force quit") : L("End"), role: .destructive) { m.perform(k) }
            Button(L("Cancel"), role: .cancel) {}
        } message: { k in
            Text([k.force ? L("Unsaved data will be lost.") + (k.targets.count > 1 ? " " + L("This ends all \(String(k.targets.count)) processes that belong to the task.") : "") : "",
                  k.system ? L("This is a macOS system process. Ending it may cause instability or log you out.") : ""].filter { !$0.isEmpty }.joined(separator: " "))
        }
    }
    private var killTitle: String { m.pendingKill.map { $0.force ? L("Force quit \($0.name)?") : L("End \($0.name)?") } ?? "" }
}

struct RunSheet: View {
    @EnvironmentObject var m: Model
    @AppStorage("lastRun") private var text = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Create new task")).font(.system(size: 18, weight: .semibold))
            Text(L("Type the name of an app, folder, web address or command, and macOS will open it.")).font(.system(size: 13)).foregroundStyle(W.dim)
            HStack { Text(L("Open:")); TextField(L("e.g. Safari"), text: $text).textFieldStyle(.roundedBorder).onSubmit(go) }
            HStack {
                Spacer()
                Button(L("Browse…")) {
                    let p = NSOpenPanel()
                    p.directoryURL = URL(fileURLWithPath: "/Applications")
                    if p.runModal() == .OK, let u = p.url { text = u.path }
                }.buttonStyle(FluentButton())
                Button(L("Cancel")) { m.showRun = false }.buttonStyle(FluentButton()).keyboardShortcut(.cancelAction)
                Button("OK", action: go).buttonStyle(FluentButton(primary: true)).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }.padding(22).frame(width: 470).background(W.panel)
    }
    private func go() { m.showRun = false; m.runTask(text) }
}

struct PageHeader<C: View>: View {
    var title: String
    @ViewBuilder var actions: C
    private var row: some View {
        HStack(spacing: 4) {
            Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 8)
            actions
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            // Long translations get tighter buttons, and only icons when even that is too wide.
            ViewThatFits(in: .horizontal) {
                row
                row.environment(\.compact, true)
                row.environment(\.compact, true).labelStyle(.iconOnly)
            }.padding(.leading, 20).padding(.trailing, 12).frame(height: 52)
            Rectangle().fill(W.line).frame(height: 1)
        }
    }
}

struct RunButton: View {
    @EnvironmentObject var m: Model
    var body: some View { Button { m.showRun = true } label: { Label(L("Run new task"), systemImage: "plus.square.on.square") }.buttonStyle(FluentButton()).help(L("Run new task")) }
}

struct AdminButton: View {
    @EnvironmentObject var m: Model
    var body: some View {
        Button { m.toggleAdmin() } label: {
            Label(m.admin ? L("Administrator on") : L("Administrator mode"), systemImage: m.admin ? "checkmark.shield.fill" : "shield")
        }
        .buttonStyle(FluentButton()).disabled(m.unlocking)
        .help(m.admin ? L("Turn off administrator mode") : L("Full details and control of system processes (asks for your password)"))
    }
}

struct EndButton: View {
    @EnvironmentObject var m: Model
    var body: some View {
        Button { m.endSelected() } label: { Label(L("End task"), systemImage: "nosign") }
            .buttonStyle(FluentButton()).disabled(m.selection.isEmpty).help(L("End task"))
    }
}

// MARK: - Shared table parts

/// Lazy list that follows the keyboard cursor.
struct KeyScroll<C: View>: View {
    @EnvironmentObject var m: Model
    @ViewBuilder var rows: C
    var body: some View {
        ScrollViewReader { sv in
            ScrollView { LazyVStack(spacing: 0) { rows } }
                .onChange(of: m.scrollTarget) { if let k = m.scrollTarget { sv.scrollTo(k.id) } }
                .onAppear { if let k = m.cursor { DispatchQueue.main.async { sv.scrollTo(k.id, anchor: .center) } } }
        }
    }
}

struct ProcIcon: View {
    var path: String
    @EnvironmentObject var m: Model
    var body: some View {
        if let i = m.icon(path) { Image(nsImage: i).resizable().frame(width: 16, height: 16) }
        else { Image(systemName: "macwindow").font(.system(size: 11)).foregroundStyle(W.accent).frame(width: 16, height: 16) }
    }
}

struct RowBG: ViewModifier {
    var selected: Bool
    @State private var hover = false
    func body(content: Content) -> some View {
        content.background(selected ? W.accent.opacity(0.18) : hover ? W.hover : .clear)
            .contentShape(Rectangle()).onHover { hover = $0 }
    }
}

struct HeadLabel: View {
    var title: String, active: Bool, asc: Bool
    var big: String? = nil, heat: Double = 0, right = false
    var body: some View {
        VStack(alignment: right ? .trailing : .leading, spacing: 1) {
            Image(systemName: asc ? "chevron.up" : "chevron.down").font(.system(size: 7)).opacity(active ? 1 : 0).frame(maxWidth: .infinity)
            if let big { Text(big).font(.system(size: 16)).monospacedDigit().lineLimit(1) }
            Text(title).font(.system(size: 12)).foregroundStyle(W.dim).lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: right ? .bottomTrailing : .bottomLeading)
        .background(heat > 0 ? W.heat.opacity(heat) : .clear)
        .overlay(alignment: .trailing) { Rectangle().fill(W.line).frame(width: 1) }
    }
}

struct HeadCell: View {
    var title: String, width: CGFloat?, active: Bool, asc: Bool, right = false
    var action: () -> Void
    var body: some View {
        Button(action: action) { HeadLabel(title: title, active: active, asc: asc, right: right).frame(width: width).contentShape(Rectangle()) }.buttonStyle(.plain)
    }
}

struct HeatCell: View {
    var text: String, level: Double, width: CGFloat
    var body: some View {
        Text(text).font(.system(size: 12)).monospacedDigit().lineLimit(1)
            .padding(.trailing, 8).frame(width: width, height: 30, alignment: .trailing)
            .background(W.heat.opacity(level))
    }
}

var diskHidden: String { L("Disk activity of this process is visible only in administrator mode") }

/// Disk activity, with a dash when macOS does not let us see it.
struct DiskCell: View {
    let disk: Double?
    let width: CGFloat
    var body: some View {
        if let disk { HeatCell(text: mbs(disk), level: heat(disk < 52_000 ? 0 : disk / 200_000_000), width: width) }
        else { HeatCell(text: "–", level: heat(0), width: width).help(diskHidden) }
    }
}

/// Opacity of the cell tint for a load of 0–1.
func heat(_ x: Double) -> Double { x <= 0 ? 0.05 : x < 0.02 ? 0.09 : x < 0.1 ? 0.18 : x < 0.3 ? 0.3 : x < 0.6 ? 0.42 : 0.6 }

struct ProcMenu: View {
    @EnvironmentObject var m: Model
    var proc: Proc
    var group: ProcGroup? = nil
    /// The menu acts on the whole selection when it was opened on one of several selected rows.
    private var several: Bool { m.selection.count > 1 && m.isSelected(RowKey(pid: proc.pid, isGroup: group != nil)) }
    private var targets: [Proc] { several ? m.allSelectedProcs : group?.members ?? [proc] }
    private func end(_ force: Bool) {
        if several { m.endSelected(force: force) } else if let group { m.end(group: group, force: force) } else { m.end(proc: proc, force: force) }
    }
    var body: some View {
        Button(L("End task")) { end(false) }
        Button(L("Force quit")) { end(true) }
        Divider()
        Button(proc.efficiency ? L("Turn off efficiency mode") : L("Efficiency mode")) { m.toggleEfficiency(targets) }
        Button(proc.suspended ? L("Resume process") : L("Suspend process")) { m.toggleSuspend(targets) }
        Divider()
        Button(L("Go to details")) { m.search = ""; m.select(RowKey(pid: proc.pid, isGroup: false)); m.page = .details }
        Button(L("Open file location")) { m.reveal(proc.path) }.disabled(proc.path.isEmpty)
        Button(L("Search online")) { m.searchOnline(proc.name) }
        Button(L("Copy path")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(proc.path, forType: .string) }.disabled(proc.path.isEmpty)
    }
}

extension Proc {
    var portText: String { ports.map { $0.map(String.init).joined(separator: ", ") } ?? "–" }

    /// ":3000" finds the process listening on that port, ":" alone finds everything that listens.
    func matches(_ q: String) -> Bool {
        if q.hasPrefix(":") {
            let n = q.dropFirst().trimmingCharacters(in: .whitespaces)
            return n.isEmpty ? ports?.isEmpty == false : UInt16(n).map { ports?.contains($0) == true } ?? false
        }
        return q.isEmpty || name.localizedStandardContains(q) || user.localizedStandardContains(q) || String(pid).hasPrefix(q)
    }
}

func order<T: Comparable>(_ a: T, _ b: T, _ asc: Bool) -> Bool { asc ? a < b : a > b }
