import AppKit

/// Maximize and restore as in Windows. NSWindow.zoom forgets the original size after a relaunch,
/// so the size to return to is kept here.
final class WindowSize: ObservableObject {
    static let shared = WindowSize()
    static let normal = NSSize(width: 1120, height: 720)
    private let key = "restoreFrame"
    private weak var window: NSWindow?
    @Published private(set) var maximized = false
    /// The standard buttons stand where the title bar begins, so the app name has to make room for them.
    @Published private(set) var buttonsFirst = false

    func attach(_ w: NSWindow) {
        window = w
        for n in [NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification] {
            NotificationCenter.default.addObserver(forName: n, object: w, queue: .main) { [weak self] _ in self?.update() }
        }
        for n in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                  NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didDeminiaturizeNotification] {
            NotificationCenter.default.addObserver(forName: n, object: w, queue: .main) { [weak self] _ in self?.layoutButtons() }
        }
        // macOS puts the buttons back whenever it lays out its title bar.
        if let bar = w.standardWindowButton(.closeButton)?.superview {
            bar.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: bar, queue: .main) { [weak self] _ in self?.layoutButtons() }
        }
        update()
        layoutButtons()
    }

    // MARK: Close, minimize and zoom

    static let barHeight: CGFloat = 48
    /// Buttons as in Windows instead of the standard ones of macOS.
    static var windowsButtons: Bool { UserDefaults.standard.bool(forKey: "windowsButtons") }

    /// Shows or hides the standard buttons and centers them in the title bar, which is higher than the one of macOS.
    func layoutButtons() {
        guard let w = window else { return }
        let full = w.styleMask.contains(.fullScreen)
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { w.standardWindowButton($0) }
        for b in buttons where b.isHidden != Self.windowsButtons { b.isHidden = Self.windowsButtons }
        // In languages written from the right the title bar begins on the right, but the buttons may stay on the left.
        let first = !Self.windowsButtons && !full && (buttons.first.map { $0.frame.midX < w.frame.width / 2 } ?? true) != rtl
        if first != buttonsFirst { buttonsFirst = first }
        guard !Self.windowsButtons, !full, let bar = buttons.first?.superview, let box = bar.superview, let all = box.superview else { return }
        let place = NSRect(x: 0, y: all.isFlipped ? 0 : all.bounds.height - Self.barHeight, width: all.bounds.width, height: Self.barHeight)
        if box.frame != place { box.frame = place }
        if bar.frame != box.bounds { bar.frame = box.bounds }
        for b in buttons {
            let y = ((Self.barHeight - b.frame.height) / 2).rounded()
            if b.frame.origin.y != y { b.setFrameOrigin(NSPoint(x: b.frame.origin.x, y: y)) }
        }
    }

    private func update() {
        guard let w = window, let s = w.screen else { return }
        let now = Self.fills(w.frame, s.visibleFrame)
        if now != maximized { maximized = now }
    }

    func toggle() {
        guard let w = window, let area = (w.screen ?? NSScreen.main)?.visibleFrame else { return }
        let d = UserDefaults.standard
        if Self.fills(w.frame, area) {
            let saved = d.string(forKey: key).map(NSRectFromString)
            w.setFrame(Self.restored(saved, in: area, min: w.minSize), display: true, animate: true)
        } else {
            // A maximized window that was only moved keeps its earlier size to return to.
            if !Self.fullSize(w.frame.size, area) { d.set(NSStringFromRect(w.frame), forKey: key) }
            w.setFrame(area, display: true, animate: true)
        }
        update()
    }

    /// Taskbar replacements push a maximized window away from one edge of the screen, by up to this much.
    private static let bar: CGFloat = 120

    static func fills(_ w: NSRect, _ area: NSRect) -> Bool {
        let gaps = [w.minX - area.minX, area.maxX - w.maxX, w.minY - area.minY, area.maxY - w.maxY]
        return gaps.allSatisfy { $0 <= bar } && gaps.filter { $0 > 2 }.count <= 1
    }
    static func fullSize(_ s: NSSize, _ area: NSRect) -> Bool {
        let missing = [area.width - s.width, area.height - s.height]
        return missing.allSatisfy { $0 <= bar } && missing.contains { $0 <= 2 }
    }

    /// The saved frame when it still fits the screen, otherwise its size (or the default one) in the middle.
    static func restored(_ saved: NSRect?, in area: NSRect, min m: NSSize) -> NSRect {
        let usable = saved.flatMap { $0.width >= m.width && $0.height >= m.height && !fullSize($0.size, area) ? $0 : nil }
        if let u = usable, area.insetBy(dx: -2, dy: -2).contains(u) { return u }
        let want = usable?.size ?? normal
        // Never as large as the screen, or the next click could not tell the two sizes apart.
        let s = NSSize(width: max(min(want.width, area.width * 0.9), m.width), height: max(min(want.height, area.height * 0.9), m.height))
        return NSRect(x: area.midX - s.width / 2, y: area.midY - s.height / 2, width: s.width, height: s.height).integral
    }
}

func windowSelfTest(_ check: (String, Bool) -> Void) {
    let area = NSRect(x: 0, y: 60, width: 1600, height: 900), m = NSSize(width: 860, height: 480)
    let mine = NSRect(x: 100, y: 100, width: 900, height: 700)
    check("window returns to its original size and place", WindowSize.restored(mine, in: area, min: m) == mine)
    let far = WindowSize.restored(mine.offsetBy(dx: 5000, dy: 0), in: area, min: m), none = WindowSize.restored(nil, in: area, min: m), full = WindowSize.restored(area, in: area, min: m)
    check("window without a usable place is centered", far.size == mine.size && area.contains(far) && area.contains(none) && !WindowSize.fullSize(full.size, area))
    var bar = area; bar.origin.y += 45; bar.size.height -= 45
    let half = NSRect(x: 800, y: 105, width: 800, height: 855)
    check("maximized is recognized next to a taskbar", WindowSize.fills(area, area) && WindowSize.fills(bar, area) && !WindowSize.fills(half, area) && !WindowSize.fills(area.insetBy(dx: 20, dy: 20), area))
}
