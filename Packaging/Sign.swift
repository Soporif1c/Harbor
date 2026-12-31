import CryptoKit
import Foundation

// Run only on a trusted release runner. Never log the secret or put it in argv.
let archive = URL(fileURLWithPath: "dist/Harbor-macOS.zip")
let signature = archive.appendingPathExtension("sig")
let publicFile = try String(contentsOfFile: "Resources/UpdatePublicKey.txt", encoding: .utf8)
guard let bytes = Data(base64Encoded: publicFile.trimmingCharacters(in: .whitespacesAndNewlines)),
      let version = Bundle(url: URL(fileURLWithPath: "dist/Harbor.app"))?.object(
        forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { exit(1) }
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
