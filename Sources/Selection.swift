import AppKit

/// A selectable row: a whole task (group) or a single process.
struct RowKey: Hashable {
    var pid: pid_t
    var isGroup: Bool
    /// Identifier of the row in the scroll view.
    var id: String { (isGroup ? "g" : "c") + "\(pid)" }
}

extension Proc {
    var rowID: String { RowKey(pid: pid, isGroup: false).id }
    var isSystem: Bool { pid <= 1 || ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/"].contains(where: path.hasPrefix) }
}

// MARK: - Selection

extension Model {
    /// Selected tasks. Groups first; a process already covered by its group is left out.
    var selectedGroups: [ProcGroup] { snap.groups.filter { selection.contains(RowKey(pid: $0.id, isGroup: true)) } }
    var selectedProcs: [Proc] {
        let covered = Set(selectedGroups.flatMap { $0.members.map(\.pid) })
        return snap.procs.filter { selection.contains(RowKey(pid: $0.pid, isGroup: false)) && !covered.contains($0.pid) }
    }
    var allSelectedProcs: [Proc] { selectedGroups.flatMap(\.members) + selectedProcs }

    func isSelected(_ k: RowKey) -> Bool { selection.contains(k) }

    func select(_ k: RowKey) { selection = [k]; anchor = k; cursor = k }

    /// Mouse click: plain selects one row, Command toggles it, Shift extends the range.
    func click(_ k: RowKey) {
        window?.makeFirstResponder(nil)
        let f = NSEvent.modifierFlags
        if f.contains(.shift) { extend(to: k) }
        else if f.contains(.command) {
            if selection.remove(k) == nil { selection.insert(k) }
            anchor = k; cursor = k
        } else { select(k) }
    }

    private func extend(to k: RowKey) {
        guard let a = anchor, let i = visible.firstIndex(of: a), let j = visible.firstIndex(of: k) else { select(k); return }
        selection = Set(visible[min(i, j)...max(i, j)])
        cursor = k
    }

    // MARK: Keyboard

    /// Returns true when the key was used.
    func handleKey(_ e: NSEvent, inText: Bool) -> Bool {
        let f = e.modifierFlags.intersection([.command, .option, .control, .shift])
        guard [.processes, .details, .users].contains(page), f.isSubset(of: [.shift]) else { return false }
        let shift = f.contains(.shift)
        if inText {     // from the search field only down arrow, Return and Escape lead to the list
            switch e.keyCode {
            case 125, 36: window?.makeFirstResponder(nil); move(to: 0, extend: false); return true
            case 53 where !search.isEmpty: search = ""; return true
            default: return false
            }
        }
        let now = cursor.flatMap { visible.firstIndex(of: $0) }
        switch e.keyCode {
        case 125: move(to: now.map { $0 + 1 } ?? 0, extend: shift)
        case 126: move(to: now.map { $0 - 1 } ?? visible.count - 1, extend: shift)
        case 121: move(to: (now ?? 0) + 15, extend: shift)
        case 116: move(to: (now ?? 0) - 15, extend: shift)
        case 115: move(to: 0, extend: shift)
        case 119: move(to: visible.count - 1, extend: shift)
        case 124: expand(true)
        case 123: expand(false)
        case 51, 117: endSelected(force: shift)
        case 53: if selection.isEmpty { search = "" } else { selection = []; cursor = nil; anchor = nil }
        default: return false
        }
        return true
    }

    private func move(to i: Int, extend ext: Bool) {
        guard !visible.isEmpty else { return }
        let k = visible[min(max(i, 0), visible.count - 1)]
        if ext { extend(to: k) } else { select(k) }
        scrollTarget = k
    }

    private func expand(_ on: Bool) {
        guard page == .processes, let c = cursor else { return }
        if c.isGroup {
            guard let g = snap.groups.first(where: { $0.id == c.pid }), g.members.count > 1 else { return }
            if on { openGroups.insert(c.pid) } else { openGroups.remove(c.pid) }
        } else if !on, let p = snap.procs.first(where: { $0.pid == c.pid }) {
            let k = RowKey(pid: p.leader, isGroup: true)
            select(k); scrollTarget = k
        }
    }

    // MARK: Actions on the selection

    func endSelected(force: Bool = false) {
        let groups = selectedGroups, procs = selectedProcs
        let count = groups.count + procs.count
        guard count > 0 else { return }
        if count == 1 {
            if let g = groups.first { end(group: g, force: force) } else { end(proc: procs[0], force: force) }
            return
        }
        request(PendingKill(targets: groups.flatMap { force ? $0.members : [$0.leader] } + procs, name: L("\(String(count)) tasks"), force: force,
                            system: groups.contains { $0.category == .system } || procs.contains(where: \.isSystem), several: true))
    }

    /// Suspends or resumes processes. System processes are refused, a stopped one can freeze the whole Mac.
    func toggleSuspend(_ list: [Proc]) {
        let list = list.filter { $0.pid != getpid() }
        guard let first = list.first else { return }
        if !first.suspended, let s = list.first(where: \.isSystem) {
            notice = Notice(title: L("This process can't be suspended"), text: L("\(s.name) belongs to macOS. Suspending it could freeze your Mac."))
            return
        }
        for p in list { signal(p, first.suspended ? SIGCONT : SIGSTOP) }
    }
}
