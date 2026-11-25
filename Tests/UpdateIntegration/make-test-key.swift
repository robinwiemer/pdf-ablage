// Synthetic fixture key only. Never reads or exports the real signing key.
import Foundation
import CryptoKit
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let key = Curve25519.Signing.PrivateKey()
try Data(key.rawRepresentation.base64EncodedString().utf8).write(to: folder.appendingPathComponent("fixture-key"))
try Data(key.publicKey.rawRepresentation.base64EncodedString().utf8).write(to: folder.appendingPathComponent("fixture-public-key"))
