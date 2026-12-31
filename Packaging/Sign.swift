import CryptoKit
import Foundation

// Run only on a trusted release runner. Never log the secret or put it in argv.
let archive = URL(fileURLWithPath: "dist/Harbor-macOS.zip")
let signature = archive.appendingPathExtension("sig")
let publicFile = try String(contentsOfFile: "Resources/UpdatePublicKey.txt", encoding: .utf8)
// Read the version from the archive itself, without registering another app.
let unzip = Process()
let pipe = Pipe()
unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
unzip.arguments = ["-p", archive.path, "Harbor.app/Contents/Info.plist"]
unzip.standardOutput = pipe
try unzip.run()
let info = pipe.fileHandleForReading.readDataToEndOfFile()
unzip.waitUntilExit()
guard unzip.terminationStatus == 0,
      let metadata = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
      metadata["CFBundleIdentifier"] as? String == "local.harbor.ssh",
      let version = metadata["CFBundleShortVersionString"] as? String,
      let bytes = Data(base64Encoded: publicFile.trimmingCharacters(in: .whitespacesAndNewlines)) else { exit(1) }
let key = try Curve25519.Signing.PublicKey(rawRepresentation: bytes)
let message = try Data("Harbor-update-v1\n\(version)\n".utf8) + Data(contentsOf: archive)
if CommandLine.arguments.dropFirst().first == "sign" {
    guard let value = ProcessInfo.processInfo.environment["HARBOR_UPDATE_KEY"],
          let seed = Data(base64Encoded: value) else { exit(1) }
    let signer = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    guard signer.publicKey.rawRepresentation == bytes else { exit(1) }
    try signer.signature(for: message).write(to: signature, options: .atomic)
}
guard try key.isValidSignature(Data(contentsOf: signature), for: message) else { exit(1) }
print("Harbor \(version) update signature verified")
