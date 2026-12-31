import AppKit
import SwiftUI

/// Optional menu bar item with the CPU and memory load; a click opens the heaviest processes.
final class MenuBar: NSObject {
    static let shared = MenuBar()
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "menuBar") }
    static var showsTemperature: Bool { UserDefaults.standard.bool(forKey: "menuBarTemp") }

    private var item: NSStatusItem?
    private var shown = ""
    private let popover = NSPopover()
    var isOpen: Bool { popover.isShown }

    /// Creates or removes the item according to the setting.
    func update() {
        if Self.enabled, item == nil {
            let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            i.button?.target = self
            i.button?.action = #selector(toggle)
            item = i
            shown = ""
            popover.behavior = .transient
            refresh()
        } else if !Self.enabled, let i = item {
            popover.close()
            NSStatusBar.system.removeStatusItem(i)
            item = nil
        }
    }

    func refresh() {
        let s = Model.shared.snap
        show(cpu: s.cpu, mem: s.mem.percent, temp: s.sensors.cpu)
    }

    func show(cpu: Double, mem: Double, temp: Double?) {
        guard let b = item?.button else { return }
        let rows = [("CPU", fmt(cpu, 0) + pc), ("RAM", fmt(mem, 0) + pc)]
        let t = Self.showsTemperature ? temp.map(degrees) : nil
        let text = (rows.map { "\($0.0) \($0.1)" } + (t.map { [$0] } ?? [])).joined(separator: ", ")
        guard text != shown else { return }
        shown = text
        b.image = Self.image(rows, t)
        b.setAccessibilityLabel("ProcGlance, " + text)
    }

    /// Two short lines, so the item stays narrow next to the notch.
    static func image(_ rows: [(String, String)], _ temp: String? = nil) -> NSImage {
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium), .foregroundColor: NSColor.black]
        let big: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.black]
        let extra = temp.map { ($0 as NSString).size(withAttributes: big) } ?? .zero
        let i = NSImage(size: NSSize(width: 54 + (temp == nil ? 0 : ceil(extra.width) + 7), height: 22), flipped: true) { _ in
            temp.map { ($0 as NSString).draw(at: NSPoint(x: 61, y: (22 - extra.height) / 2), withAttributes: big) }
            for (n, row) in rows.enumerated() {
                let y = CGFloat(n) * 10 + 0.5
                (row.0 as NSString).draw(at: NSPoint(x: 0, y: y), withAttributes: a)
                let v = row.1 as NSString
                v.draw(at: NSPoint(x: 54 - v.size(withAttributes: a).width, y: y), withAttributes: a)
            }
            return true
        }
        i.isTemplate = true
        return i
    }

    @objc private func toggle() {
        guard let b = item?.button else { return }
        if popover.isShown { popover.close(); return }
        popover.contentViewController = NSHostingController(rootView: MenuBarPanel().environmentObject(Model.shared))
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        Model.shared.wake()
    }

    func close() { popover.close() }
}

struct MenuBarPanel: View {
    @EnvironmentObject var m: Model

    private func load(_ t: String, _ v: Double, _ c: Color, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text(t); Spacer(); Text(detail).foregroundStyle(W.dim); Text(fmt(v, 0) + pc).frame(width: 44, alignment: .trailing) }
                .font(.system(size: 12)).monospacedDigit()
            GeometryReader { g in
                Capsule().fill(W.press)
                Capsule().fill(c).frame(width: g.size.width * min(max(v / 100, 0), 1))
            }.frame(height: 4)
        }
    }

    private func top(_ title: String, _ list: [ProcGroup], _ value: @escaping (ProcGroup) -> String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(W.dim).padding(.bottom, 3)
            ForEach(list) { g in
                Button { open(g) } label: {
                    HStack(spacing: 8) {
                        ProcIcon(path: g.leader.path)
                        Text(g.name).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(value(g)).monospacedDigit()
                    }.font(.system(size: 12)).frame(height: 23).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    private func open(_ g: ProcGroup) {
        m.search = ""
        m.select(RowKey(pid: g.id, isGroup: false))
        m.page = .details
        (NSApp.delegate as? AppDelegate)?.showWindow()
    }

    var body: some View {
        let s = m.snap
        VStack(alignment: .leading, spacing: 12) {
            UpdateRow()
            load(L("CPU"), s.cpu, W.cpu, s.sensors.cpu.map(degrees) ?? "")
            load(L("Memory"), s.mem.percent, W.mem, "\(gb(s.mem.used)) / \(gb(s.mem.total, 0))")
            Divider()
            top(L("Most CPU"), Array(s.groups.sorted { $0.cpu > $1.cpu }.prefix(5))) { pct($0.cpu * cpuFactor) }
            top(L("Most memory"), Array(s.groups.sorted { $0.mem > $1.mem }.prefix(5))) { mb($0.mem) }
            Divider()
            HStack {
                Button(L("Open ProcGlance")) { (NSApp.delegate as? AppDelegate)?.showWindow() }
                Spacer()
                Button(L("Quit")) { NSApp.terminate(nil) }
            }.buttonStyle(FluentButton())
        }
        .foregroundStyle(W.text).padding(14).frame(width: 300)
        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
    }
}
