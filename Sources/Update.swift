import AppKit
import SwiftUI

/// Looks for a newer release on GitHub, at most once a day, and only tells the user about it.
final class UpdateCheck: ObservableObject {
    static let shared = UpdateCheck()
    static let feed = URL(string: "https://api.github.com/repos/MartinVajda/procglance/releases/latest")!
    static let page = URL(string: "https://github.com/MartinVajda/procglance/releases/latest")!
    static let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    static var enabled: Bool { UserDefaults.standard.object(forKey: "checkUpdates") == nil || UserDefaults.standard.bool(forKey: "checkUpdates") }

    enum State { case idle, checking, upToDate, failed }
    enum Answer: Equatable { case version(String), noRelease, invalid }

    @Published private(set) var state = State.idle
    @Published private(set) var updating = false
    @Published private(set) var available: String?          // newer version than this one
    @Published private var skipped = UserDefaults.standard.string(forKey: "skippedUpdate")

    /// Version to announce, unless the user has already dismissed it.
    var announced: String? { Self.enabled && available != skipped ? available : nil }

    private var timer: Timer?

    func start() {
        // Found earlier; without this the message would disappear until the next daily check.
        if let v = UserDefaults.standard.string(forKey: "latestVersion"), Self.isNewer(v, than: Self.current) { available = v }
        checkIfDue()
        let t = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in self?.checkIfDue() }
        t.tolerance = 600
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func checkIfDue() {
        let last = UserDefaults.standard.double(forKey: "lastUpdateCheck")
        if Self.enabled, Self.isDue(last: last, now: Date().timeIntervalSince1970) { check() }
    }

    func settingChanged() { objectWillChange.send(); checkIfDue() }

    func check() {
        guard state != .checking else { return }
        state = .checking
        var r = URLRequest(url: Self.feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        r.setValue("ProcGlance", forHTTPHeaderField: "User-Agent")
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let s = URLSession(configuration: .ephemeral)
        s.dataTask(with: r) { data, response, _ in
            let a = Self.parse(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
            DispatchQueue.main.async { self.finish(a) }
        }.resume()
        s.finishTasksAndInvalidate()
    }

    private func finish(_ a: Answer) {
        let d = UserDefaults.standard
        switch a {
        case .invalid: state = .failed; return              // tried again in an hour
        case .noRelease: available = nil; d.removeObject(forKey: "latestVersion")
        case .version(let v):
            available = Self.isNewer(v, than: Self.current) ? v : nil
            d.set(v, forKey: "latestVersion")
        }
        d.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")
        state = .upToDate
    }

    func skip() {
        skipped = available
        UserDefaults.standard.set(skipped, forKey: "skippedUpdate")
    }

    func openPage() { NSWorkspace.shared.open(Self.page) }

    /// One click: installs the new version and opens it. Where that is not possible, opens the page with the download.
    func update() {
        guard let v = available, !updating else { return }
        guard Installer.possible else { openPage(); return }
        updating = true
        Task { @MainActor in
            do {
                try await Installer.install(v)
                Installer.relaunch()
            } catch {
                NSLog("ProcGlance update failed: %@", (error as? Installer.Failure)?.reason ?? error.localizedDescription)
                updating = false
                (NSApp.delegate as? AppDelegate)?.showWindow()
                Model.shared.notice = Notice(title: L("The update failed"), text: L("Your current version was not changed. Try again later, or download the new version from GitHub."))
            }
        }
    }

    static func isDue(last: Double, now: Double) -> Bool { last > now || now - last >= 86_400 }

    static func parse(_ data: Data?, status: Int) -> Answer {
        if status == 404 { return .noRelease }
        guard status == 200, let data, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = o["tag_name"] as? String else { return .invalid }
        let v = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return numbers(v) == nil ? .invalid : .version(v)
    }

    /// "1.2.0" as [1, 2, 0]; nil for anything else.
    private static func numbers(_ v: String) -> [Int]? {
        let p = v.split(separator: ".", omittingEmptySubsequences: false).map { $0.allSatisfy(\.isASCII) ? UInt16($0).map(Int.init) : nil }
        return p.count > 4 || p.contains(nil) ? nil : p.compactMap { $0 }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        guard let x = numbers(a), let y = numbers(b) else { return false }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}

struct UpdateButton: View {
    @ObservedObject private var u = UpdateCheck.shared
    var body: some View {
        Button(u.updating ? L("Updating…") : Installer.possible ? L("Update") : L("Download")) { u.update() }.disabled(u.updating)
    }
}

/// Strip above the page that announces a new version.
struct UpdateBanner: View {
    @ObservedObject private var u = UpdateCheck.shared
    var body: some View {
        if let v = u.announced {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 15)).foregroundStyle(W.accent)
                Text(L("ProcGlance \(v) is available")).font(.system(size: 13, weight: .semibold))
                Text(L("You have version \(UpdateCheck.current)")).font(.system(size: 12)).foregroundStyle(W.dim)
                Spacer()
                Button(L("What's new")) { u.openPage() }.buttonStyle(FluentButton())
                UpdateButton().buttonStyle(FluentButton(primary: true))
                Button { u.skip() } label: { Image(systemName: "xmark").font(.system(size: 11)) }
                    .buttonStyle(FluentButton()).help(L("Hide until the next version")).accessibilityLabel(L("Hide until the next version"))
            }
            .lineLimit(1).padding(.leading, 20).padding(.trailing, 12).frame(height: 48)
            .background(W.accent.opacity(0.1))
            .overlay(alignment: .bottom) { Rectangle().fill(W.line).frame(height: 1) }
        }
    }
}

/// The same message in the menu bar panel.
struct UpdateRow: View {
    @ObservedObject private var u = UpdateCheck.shared
    var body: some View {
        if let v = u.announced {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(W.accent)
                Text(L("New version \(v)")).lineLimit(1)
                Spacer(minLength: 4)
                UpdateButton().buttonStyle(FluentButton(primary: true))
            }.font(.system(size: 12))
            Divider()
        }
    }
}

func updateSelfTest() {
    func check(_ t: String, _ ok: Bool) { print(ok ? "OK   " : "FAIL ", t) }
    typealias U = UpdateCheck
    check("newer versions are recognized", U.isNewer("1.0.1", than: "1.0.0") && U.isNewer("1.10", than: "1.9.9") && U.isNewer("2", than: "1.9"))
    check("same and older versions are not announced", !U.isNewer("1.0", than: "1.0.0") && !U.isNewer("1.0.0", than: "1.0.0") && !U.isNewer("0.9.9", than: "1.0.0"))
    check("release answer is read", U.parse(Data(#"{"tag_name":"v1.2.0"}"#.utf8), status: 200) == .version("1.2.0"))
    check("no published release is not an error", U.parse(nil, status: 404) == .noRelease)
    check("unusable answers are refused", U.parse(Data(#"{"tag_name":"v1.2 now"}"#.utf8), status: 200) == .invalid
        && U.parse(Data("<html>".utf8), status: 200) == .invalid && U.parse(nil, status: 0) == .invalid && U.parse(Data(#"{"tag_name":"v2"}"#.utf8), status: 403) == .invalid)
    check("one check a day", !U.isDue(last: 1000, now: 80_000) && U.isDue(last: 1000, now: 87_400) && U.isDue(last: 90_000, now: 1000))
}
