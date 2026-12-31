// Signs disk images for the built-in update. Used only by the maintainer:
//   swift update-key.swift create        makes the key, stores it in the keychain and prints its public part
//   swift update-key.swift sign <file>   writes <file>.sig and checks it against the key in Sources/Installer.swift
// The private key never leaves the keychain in readable form. macOS asks before every use of it.
// UPDATE_KEY_FILE=<file> uses a key from a file instead, for tests.
import CryptoKit
import Foundation

let service = "ProcGlance update key"

func fail(_ t: String) -> Never { FileHandle.standardError.write(Data((t + "\n").utf8)); exit(1) }

func security(_ args: [String], input: String? = nil) -> (status: Int32, out: String) {
    let p = Process(), o = Pipe(), i = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = args
    p.standardOutput = o
    p.standardError = FileHandle.nullDevice
    if input != nil { p.standardInput = i }
    do { try p.run() } catch { fail("security: \(error.localizedDescription)") }
    if let input { i.fileHandleForWriting.write(Data(input.utf8)); try? i.fileHandleForWriting.close() }
    let d = o.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
}

func privateKey() -> Curve25519.Signing.PrivateKey {
    let text: String
    if let f = ProcessInfo.processInfo.environment["UPDATE_KEY_FILE"] {
        text = ((try? String(contentsOfFile: f, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    } else {
        text = security(["find-generic-password", "-s", service, "-w"]).out
    }
    guard let d = Data(base64Encoded: text), let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: d) else {
        fail("The update key is not available. Allow access to it, or restore it from your backup.")
    }
    return k
}

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "create":
    let k = Curve25519.Signing.PrivateKey()
    let secret = k.rawRepresentation.base64EncodedString()
    if let f = ProcessInfo.processInfo.environment["UPDATE_KEY_FILE"] {
        guard !FileManager.default.fileExists(atPath: f) else { fail("\(f) already exists.") }
        try! Data(secret.utf8).write(to: URL(fileURLWithPath: f))
    } else {
        // Replacing the key would cut off every installed copy from updates.
        guard security(["find-generic-password", "-s", service]).status != 0 else { fail("The key already exists in the keychain.") }
        // Through stdin, so that the key is not visible among process arguments. -T "" = no app may read it without asking.
        _ = security(["-i"], input: "add-generic-password -a ProcGlance -s \"\(service)\" -T \"\" -w \(secret)\n")
        guard security(["find-generic-password", "-s", service]).status == 0 else { fail("The key could not be stored in the keychain.") }
    }
    print(k.publicKey.rawRepresentation.base64EncodedString())

case "sign" where args.count > 2:
    let file = URL(fileURLWithPath: args[2])
    guard let data = try? Data(contentsOf: file) else { fail("Can't read \(args[2])") }
    guard let source = try? String(contentsOfFile: "Sources/Installer.swift", encoding: .utf8),
          let r = source.range(of: #"(?<=publicKey = ")[A-Za-z0-9+/=]+"#, options: .regularExpression),
          let raw = Data(base64Encoded: String(source[r])), let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    else { fail("The public key was not found in Sources/Installer.swift") }
    guard let s = try? privateKey().signature(for: data), pub.isValidSignature(s, for: data) else {
        fail("The key in the keychain does not belong to the public key in Sources/Installer.swift")
    }
    try! Data((s.base64EncodedString() + "\n").utf8).write(to: file.appendingPathExtension("sig"))
    print("Signed \(args[2])")

default:
    fail("Usage: swift update-key.swift create | sign <file>")
}
