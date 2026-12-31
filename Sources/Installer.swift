import AppKit
import CryptoKit
import Security

/// Replaces the running app with a newer release. Runs only after a click on Update.
/// The disk image must be signed with the maintainer's key, so access to GitHub alone is not enough to ship an update.
enum Installer {
    /// Public part of the key made by update-key.swift.
    static let publicKey = "3OYMtbQMs/u++S5mymbi5P0H1zBhKXBeEyBrWFy18LU="
    static let base = "https://github.com/MartinVajda/procglance/releases/download"
    private static let maxSize = 100_000_000

    struct Failure: Error { var reason: String; init(_ r: String) { reason = r } }

    /// False where the app can't be replaced: opened from a disk image, moved aside by macOS, or in a folder of another user.
    static var possible: Bool { canReplace(Bundle.main.bundleURL) }
    static func canReplace(_ app: URL) -> Bool {
        let f = FileManager.default
        return app.pathExtension == "app" && !app.path.contains("/AppTranslocation/")
            && f.isWritableFile(atPath: app.path) && f.isWritableFile(atPath: app.deletingLastPathComponent().path)
    }

    /// Downloads, checks and swaps the app. The old one stays in place unless everything succeeds.
    static func install(_ version: String) async throws {
        let name = "ProcGlance-\(version).dmg"
        guard let url = URL(string: "\(base)/v\(version)/\(name)"), let sigURL = URL(string: "\(base)/v\(version)/\(name).sig") else { throw Failure("address") }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let signature = try await fetch(sigURL, session, limit: 1000)
        let image = try await fetch(url, session, limit: maxSize)
        guard isSigned(image, signature) else { throw Failure("signature") }
        try await Task.detached { try replace(Bundle.main.bundleURL, with: image, version: version) }.value
    }

    private static func fetch(_ url: URL, _ session: URLSession, limit: Int) async throws -> Data {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        r.setValue("ProcGlance", forHTTPHeaderField: "User-Agent")
        let (file, response) = try await session.download(for: r)
        defer { try? FileManager.default.removeItem(at: file) }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        guard (response as? HTTPURLResponse)?.statusCode == 200, size > 0, size <= limit else { throw Failure("download") }
        return try Data(contentsOf: file)
    }

    static func isSigned(_ data: Data, _ signature: Data, key: String = publicKey) -> Bool {
        guard let k = Data(base64Encoded: key), let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: k),
              let s = Data(base64Encoded: String(decoding: signature, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return pub.isValidSignature(s, for: data)
    }

    private static func replace(_ app: URL, with image: Data, version: String) throws {
        let f = FileManager.default
        // On the same volume as the app, so that the swap is a single step.
        let folder = try f.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? f.removeItem(at: folder) }
        let dmg = folder.appendingPathComponent("update.dmg"), mount = folder.appendingPathComponent("mount")
        try image.write(to: dmg)
        try f.createDirectory(at: mount, withIntermediateDirectories: false)
        guard run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-noautoopen", "-readonly", "-mountpoint", mount.path, dmg.path]) else { throw Failure("disk image") }
        let new = folder.appendingPathComponent("ProcGlance.app")
        let copied = run("/usr/bin/ditto", [mount.appendingPathComponent("ProcGlance.app").path, new.path])
        if !run("/usr/bin/hdiutil", ["detach", "-quiet", mount.path]) { _ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount.path]) }
        guard copied else { throw Failure("copy") }
        try check(new, version: version)
        // Swaps the two apps at once, so there is no moment without a working one. The old one is deleted with the folder.
        guard renamex_np(new.path, app.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure("swap: " + String(cString: strerror(errno))) }
    }

    /// A signed but older or different app must not get in either.
    static func check(_ app: URL, version: String) throws {
        guard let i = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              i["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              i["CFBundleShortVersionString"] as? String == version, UpdateCheck.isNewer(version, than: UpdateCheck.current) else { throw Failure("version") }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        guard let min = i["LSMinimumSystemVersion"] as? String, !UpdateCheck.isNewer(min, than: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)") else { throw Failure("macOS version") }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), nil) == errSecSuccess else { throw Failure("damaged app") }
    }

    /// Opens the app again as soon as this process ends.
    static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\"", "sh", String(getpid()), Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }

    private static func run(_ tool: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}

func installerSelfTest() {
    func check(_ t: String, _ ok: Bool) { print((ok ? "OK    " : "FAIL  ") + t) }
    let k = Curve25519.Signing.PrivateKey(), other = Curve25519.Signing.PrivateKey(), d = Data("update".utf8)
    let pub = k.publicKey.rawRepresentation.base64EncodedString()
    func sig(_ k: Curve25519.Signing.PrivateKey) -> Data { Data((try! k.signature(for: d).base64EncodedString() + "\n").utf8) }
    check("update with the right signature is accepted", Installer.isSigned(d, sig(k), key: pub))
    check("changed update, foreign key and no signature are refused", !Installer.isSigned(d + [0], sig(k), key: pub)
        && !Installer.isSigned(d, sig(other), key: pub) && !Installer.isSigned(d, Data(), key: pub) && !Installer.isSigned(d, sig(k), key: ""))
    check("public update key is valid", Data(base64Encoded: Installer.publicKey).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) } != nil)
    check("app in a read-only place is not replaced", !Installer.canReplace(URL(fileURLWithPath: "/System/Applications/Calculator.app"))
        && !Installer.canReplace(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/d/ProcGlance.app")))
}
