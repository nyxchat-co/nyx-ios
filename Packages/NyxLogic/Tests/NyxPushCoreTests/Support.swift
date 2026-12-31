import CryptoKit
import Foundation
import NyxFoundation
import Testing

@testable import NyxPushCore

/// The root of the nyx-ios repository, for the files the tests read from the source tree through
/// `#filePath`, like `Fixtures`.
let repositoryRoot = URL(filePath: #filePath)
  .deletingLastPathComponent()  // Tests/NyxPushCoreTests
  .deletingLastPathComponent()  // Tests
  .deletingLastPathComponent()  // Packages/NyxLogic
  .deletingLastPathComponent()  // Packages
  .deletingLastPathComponent()  // the repository

/// The text of the file at `path`, relative to the repository.
func sourceText(_ path: String) throws -> String {
  try String(contentsOf: repositoryRoot.appending(path: path), encoding: .utf8)
}

/// The property list at `path`, relative to the repository.
func propertyList(_ path: String) throws -> [String: Any] {
  let data = try Data(contentsOf: repositoryRoot.appending(path: path))
  return try #require(
    try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
  )
}

/// `nonce ‖ ciphertext ‖ tag` of `plaintext` under `key` with `nonce` and the wake AAD
/// `nyx-push/1`, as the mediator seals a wake's `p`.
func sealAsMediator(key: [UInt8], nonce: [UInt8], plaintext: [UInt8]) throws -> Data {
  let box = try AES.GCM.seal(
    plaintext,
    using: SymmetricKey(data: key),
    nonce: AES.GCM.Nonce(data: nonce),
    authenticating: WakePayload.aad
  )
  return try #require(box.combined)
}

/// A version 1 wake's custom keys, `p` sealed under `key` as the mediator seals it, with `kinds`
/// `format`, the `ringId` of a ring or a cancel and the dismiss `secret` of a ring.
func wake(
  key: [UInt8], kinds: UInt8, format: UInt8 = 0x01,
  ringId: [UInt8] = [UInt8](repeating: 0, count: 8),
  secret: [UInt8] = [UInt8](repeating: 0, count: 8)
) throws -> [String: String] {
  let plaintext = [format, kinds] + ringId + secret
  let sealed = try sealAsMediator(
    key: key, nonce: (0..<12).map { UInt8(truncatingIfNeeded: $0 * 7) }, plaintext: plaintext)
  return ["v": "1", "p": Base64Url.encode(sealed)]
}
