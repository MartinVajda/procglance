import SwiftUI

enum Col: String {
    case name, status, cpu, mem, disk, net, gpu, pid, user, threads, ports, path, cpuTime

    var title: String {
        switch self {
        case .name: return L("Name")
        case .status: return L("Status")
        case .cpu: return L("CPU")
        case .mem: return L("Memory")
        case .disk: return L("Disk")
        case .net: return L("Network")
        case .gpu: return "GPU"
        case .pid: return "PID"
        case .user: return L("User")
        case .threads: return L("Threads")
        case .ports: return L("Ports")
        case .path: return L("Path")
        case .cpuTime: return L("CPU time")
        }
    }
    /// Columns with a load: the first click sorts them from the highest value.
    var isLoad: Bool { [.cpu, .mem, .disk, .net, .gpu, .threads, .cpuTime].contains(self) }
    var right: Bool { isLoad || self == .pid }
}

/// A visible column with its current width.
struct ColW: Identifiable {
    var col: Col, w: CGFloat
    var id: Col { col }
}

/// Order, visibility and widths of the columns of one table, remembered between launches.
/// The name column is always first and always visible.
final class ColumnLayout: ObservableObject {
    struct Spec { var col: Col, width: CGFloat, shown = true }
    private struct Saved: Codable { var order: [String] = [], shown: [String: Bool] = [:], widths: [String: Double] = [:] }

    static let minWidth: CGFloat = 44, maxWidth: CGFloat = 1200

    static let processes = ColumnLayout("columns.processes", flex: .name, [
        Spec(col: .name, width: 240), Spec(col: .status, width: 120), Spec(col: .pid, width: 68, shown: false), Spec(col: .user, width: 104, shown: false),
        Spec(col: .cpu, width: 82), Spec(col: .mem, width: 98), Spec(col: .disk, width: 92), Spec(col: .net, width: 92), Spec(col: .gpu, width: 78)])
    static let details = ColumnLayout("columns.details", flex: .path, [
        Spec(col: .name, width: 180), Spec(col: .pid, width: 68), Spec(col: .status, width: 112), Spec(col: .user, width: 104),
        Spec(col: .cpu, width: 70), Spec(col: .mem, width: 92), Spec(col: .threads, width: 66),
        Spec(col: .disk, width: 92, shown: false), Spec(col: .net, width: 92, shown: false), Spec(col: .gpu, width: 78, shown: false),
        Spec(col: .ports, width: 96), Spec(col: .path, width: 260)])

    static let history = ColumnLayout("columns.history", flex: .name, [
        Spec(col: .name, width: 280), Spec(col: .cpuTime, width: 130), Spec(col: .net, width: 130), Spec(col: .disk, width: 130)])

    private let key: String?, flex: Col, specs: [Spec]
    @Published private(set) var order: [Col] = []
    @Published private var shown: [Col: Bool] = [:]
    @Published private var widths: [Col: CGFloat] = [:]     // only widths set by the user

    init(_ key: String?, flex: Col, _ specs: [Spec]) {
        self.key = key; self.flex = flex; self.specs = specs
        let s = key.flatMap { UserDefaults.standard.data(forKey: $0) }.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        load(s)
    }

    private func load(_ s: Saved) {
        let known = specs.map(\.col)
        var o: [Col] = []
        for c in s.order.compactMap(Col.init(rawValue:)) where known.contains(c) && !o.contains(c) && c != .name { o.append(c) }
        // Columns the saved order does not know yet go behind their default neighbour.
        for (i, c) in known.enumerated() where c != .name && !o.contains(c) {
            let prev = known[..<i].last { o.contains($0) }
            o.insert(c, at: prev.flatMap { o.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        }
        order = [.name] + o
        shown = [:]; widths = [:]
        for c in o { if let v = s.shown[c.rawValue] { shown[c] = v } }
        for c in known { if let w = s.widths[c.rawValue], w.isFinite { widths[c] = Self.clamp(w) } }
    }

    private static func clamp(_ w: CGFloat) -> CGFloat { min(max(w, minWidth), maxWidth) }

    func save() {
        guard let key else { return }
        var s = Saved()
        s.order = order.map(\.rawValue)
        for (c, v) in shown { s.shown[c.rawValue] = v }
        for (c, w) in widths { s.widths[c.rawValue] = w }
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: key) }
    }

    func isShown(_ c: Col) -> Bool { c == .name || shown[c] ?? specs.first { $0.col == c }?.shown ?? false }
    var visible: [Col] { order.filter(isShown) }

    /// Visible columns with widths. Free space goes to the flexible column until the user sets its width.
    func resolve(_ available: CGFloat) -> [ColW] {
        var r = visible.map { c in ColW(col: c, w: widths[c] ?? specs.first { $0.col == c }!.width) }
        let free = available - r.reduce(0) { $0 + $1.w }
        let f = isShown(flex) ? flex : .name
        if free > 0, widths[f] == nil, let i = r.firstIndex(where: { $0.col == f }) { r[i].w += free }
        return r
    }

    func setWidth(_ c: Col, _ w: CGFloat) { widths[c] = Self.clamp(w) }
    func resetWidth(_ c: Col) { widths[c] = nil; save() }
    func toggle(_ c: Col) {
        guard c != .name else { return }
        shown[c] = !isShown(c); save()
    }

    /// Puts a column at a position among the visible ones. Position 0 belongs to the name.
    func move(_ c: Col, to i: Int) {
        guard c != .name, isShown(c) else { return }
        let others = visible.filter { $0 != c }
        let i = min(max(i, 1), others.count)
        var o = order.filter { $0 != c }
        o.insert(c, at: o.firstIndex(of: others[i - 1])! + 1)
        if o != order { order = o; save() }
    }
    func shift(_ c: Col, _ by: Int) { if let i = visible.firstIndex(of: c) { move(c, to: i + by) } }
    func reset() { load(Saved()); if let key { UserDefaults.standard.removeObject(forKey: key) } }
}

// MARK: - Views

/// Checkable list of columns, used in the View menu and in the menu of the header.
struct ColumnChoices: View {
    @ObservedObject var layout: ColumnLayout
    var body: some View {
        ForEach(layout.order.filter { $0 != .name }, id: \.self) { c in
            Toggle(c.title, isOn: Binding(get: { layout.isShown(c) }, set: { _ in layout.toggle(c) }))
        }
        Divider()
        Button(L("Reset columns")) { layout.reset() }
    }
}

/// Table with a header and rows sharing the columns. Scrolls sideways when they do not fit.
struct ColumnTable<Rows: View>: View {
    @ObservedObject var layout: ColumnLayout
    var headHeight: CGFloat
    @Binding var sort: Col
    @Binding var asc: Bool
    var summary: (Col) -> (String, Double)? = { _ in nil }
    @ViewBuilder var rows: ([ColW]) -> Rows

    var body: some View {
        GeometryReader { geo in
            let cols = layout.resolve(geo.size.width)
            ScrollView(.horizontal) {
                VStack(spacing: 0) {
                    ColumnHeads(layout: layout, cols: cols, sort: $sort, asc: $asc, summary: summary).frame(height: headHeight)
                    Rectangle().fill(W.line).frame(height: 1)
                    KeyScroll { rows(cols) }
                }
                .frame(width: max(geo.size.width, cols.reduce(0) { $0 + $1.w }))
                .frame(maxHeight: .infinity)
            }
        }
        .onChange(of: layout.visible) { if !layout.isShown(sort) { sort = .name; asc = true } }
    }
}

private struct ColumnHeads: View {
    @ObservedObject var layout: ColumnLayout
    var cols: [ColW]
    @Binding var sort: Col
    @Binding var asc: Bool
    var summary: (Col) -> (String, Double)?
    @State private var dragged: Col?
    @State private var dx: CGFloat = 0
    @State private var startWidth: CGFloat?
    @Environment(\.layoutDirection) private var direction
    /// Columns run from the right in Arabic, so a drag to the left moves forward.
    private var sign: CGFloat { direction == .rightToLeft ? -1 : 1 }

    private func left(_ i: Int) -> CGFloat { cols[..<i].reduce(0) { $0 + $1.w } }

    /// Position among the other columns where the dragged one would land.
    private var target: Int? {
        guard let dragged, let i = cols.firstIndex(where: { $0.col == dragged }) else { return nil }
        let mid = left(i) + cols[i].w / 2 + dx
        let n = cols.indices.filter { $0 != i && left($0) + cols[$0].w / 2 < mid }.count
        return max(n, 1)
    }

    private func click(_ c: Col) { if sort == c { asc.toggle() } else { sort = c; asc = !c.isLoad } }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(cols) { c in head(c) }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .leading) {
            if let t = target, let dragged {
                let x = cols.filter { $0.col != dragged }[..<t].reduce(0) { $0 + $1.w }
                let i = cols.firstIndex { $0.col == dragged }!
                Rectangle().fill(W.accent).frame(width: 2).offset(x: x + (t > i ? cols[i].w : 0) - 1).allowsHitTesting(false)
            }
        }
    }

    private func head(_ c: ColW) -> some View {
        let s = summary(c.col)
        return HeadLabel(title: c.col.title, active: sort == c.col, asc: asc, big: s?.0, heat: s?.1 ?? 0, right: c.col.right)
            .frame(width: c.w)
            .contentShape(Rectangle())
            .onTapGesture { click(c.col) }
            .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
                .onChanged { if c.col != .name { dragged = c.col; dx = $0.translation.width * sign } }
                .onEnded { _ in
                    if let t = target { layout.move(c.col, to: t) }
                    dragged = nil; dx = 0
                })
            .opacity(dragged == c.col ? 0.75 : 1)
            .offset(x: dragged == c.col ? dx : 0)
            .overlay(alignment: .trailing) { handle(c) }
            .zIndex(dragged == c.col ? 1 : 0)
            .contextMenu {
                if c.col != .name {
                    Button(sign > 0 ? L("Move left") : L("Move right")) { layout.shift(c.col, -1) }.disabled(cols.count < 3 || cols[1].col == c.col)
                    Button(sign > 0 ? L("Move right") : L("Move left")) { layout.shift(c.col, 1) }.disabled(cols.last?.col == c.col)
                    Button(L("Hide column")) { layout.toggle(c.col) }
                    Divider()
                }
                ColumnChoices(layout: layout)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { click(c.col) }
    }

    /// Right edge of a header: drag changes the width, double-click restores it.
    private func handle(_ c: ColW) -> some View {
        Color.clear.frame(width: 9).contentShape(Rectangle())
            .onHover { if $0 { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged {
                    if startWidth == nil { startWidth = c.w }
                    layout.setWidth(c.col, startWidth! + $0.translation.width * sign)
                }
                .onEnded { _ in startWidth = nil; layout.save() })
            .onTapGesture(count: 2) { layout.resetWidth(c.col) }
    }
}

// MARK: - Self-test

func columnSelfTest(_ check: (String, Bool) -> Void) {
    let l = ColumnLayout(nil, flex: .path, [.init(col: .name, width: 100), .init(col: .pid, width: 50), .init(col: .cpu, width: 50, shown: false), .init(col: .path, width: 100)])
    check("free space goes to the flexible column", l.resolve(400).map(\.w) == [100, 50, 250] && l.resolve(200).map(\.w) == [100, 50, 100])
    l.move(.path, to: 0); let first = l.visible
    l.shift(.path, 1); l.toggle(.cpu); l.toggle(.name)
    check("columns move and the name stays first", first == [.name, .path, .pid] && l.visible.first == .name && l.isShown(.cpu) && Set(l.order).count == 4)
    l.setWidth(.path, 1); let narrow = l.resolve(400).last { $0.col == .path }?.w
    l.reset()
    check("column width has a limit and reset restores", narrow == ColumnLayout.minWidth && l.visible == [.name, .pid, .path] && l.resolve(400).map(\.w) == [100, 50, 250])
}
