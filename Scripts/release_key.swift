// release_key.swift — the key behind "Update Now".
//
//   swift Scripts/release_key.swift make                          makes the key, once
//   swift Scripts/release_key.swift public                        prints the public half (it is in Updater.swift)
//   swift Scripts/release_key.swift sign <dmg> <version> <build>  prints what version.json needs, as JSON
//
// The secret half lives in ~/Library/Application Support/Phone Mirror Release/update-key, on this Mac
// only: never in the repository, never printed. Every copy of the app checks an update against the
// public half before installing it, so an update can only come from whoever has this file.
//   - Keep a copy somewhere safe (a password manager, a USB stick). If it is lost, installed copies can no
//     longer update with one click; people then download the new version by hand, as before.
//   - If somebody else gets it, make a new one, put its public half into the app and publish a new version.
import CryptoKit
import Foundation

func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let folder = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Phone Mirror Release", isDirectory: true)
let file = folder.appendingPathComponent("update-key")

func loadKey() -> Curve25519.Signing.PrivateKey {
    guard let text = try? String(contentsOf: file, encoding: .utf8),
          let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) else {
        stop("There is no update key on this Mac. Make one with: swift Scripts/release_key.swift make")
    }
    return key
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "make":
    guard !FileManager.default.fileExists(atPath: file.path) else { stop("There already is an update key. Nothing was changed.") }
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let key = Curve25519.Signing.PrivateKey()
        guard FileManager.default.createFile(atPath: file.path, contents: Data((key.rawRepresentation.base64EncodedString() + "\n").utf8),
                                             attributes: [.posixPermissions: 0o600]) else { stop("The key couldn't be saved.") }
        print(key.publicKey.rawRepresentation.base64EncodedString())
    } catch { stop("The key couldn't be saved: \(error.localizedDescription)") }

case "public":
    print(loadKey().publicKey.rawRepresentation.base64EncodedString())

case "sign" where arguments.count == 4:
    guard let dmg = try? Data(contentsOf: URL(fileURLWithPath: arguments[1])), !dmg.isEmpty else { stop("Can't read \(arguments[1])") }
    let hash = SHA256.hash(data: dmg).map { String(format: "%02x", $0) }.joined()
    // The same words, in the same order, as UpdatePackage.signedText in the app.
    let text = "phone-mirror-update\n\(arguments[2])\n\(arguments[3])\n\(dmg.count)\n\(hash)"
    guard let signature = try? loadKey().signature(for: Data(text.utf8)) else { stop("Signing failed.") }
    print("{\"size\": \(dmg.count), \"sha256\": \"\(hash)\", \"signature\": \"\(signature.base64EncodedString())\"}")

default:
    stop("Usage: swift Scripts/release_key.swift make | public | sign <dmg> <version> <build>")
}
