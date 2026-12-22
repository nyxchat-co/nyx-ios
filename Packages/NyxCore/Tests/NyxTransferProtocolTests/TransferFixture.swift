import Foundation
import NyxFixtures
import NyxFoundation

@testable import NyxTransferProtocol

/// `transfer_fixture.json`, which `scripts/fixtures/transfer/generate.sh` wrote by running
/// nyx-android's own transfer code: for every input, what the Android type answered.
struct TransferFixture: Decodable {
  struct Constants: Decodable {
    let version: Int
    let maxAddrs: Int
    let ttlMillis: Int64
    let maxLifetimeMillis: Int64
    let skewMillis: Int64
    let maxQrChars: Int
    let maxHandshakeFrame: Int
    let keySize: Int
    let confirmMillis: Int64
    let handshakeMillis: Int64
    let maxConcurrent: Int
    let maxAttempts: Int
    let maxSasTries: Int
    let connectTimeoutMillis: Int
    let idleMillis: Int
    let firstByteMillis: Int
    let qrTtlSeconds: Int
    let importAckMillis: Int64
  }

  struct PairingCase: Decodable {
    let name: String
    let qr: String
    let sid: String
    let psk: String
    let oldPrivate: String
    let newPrivate: String
    let oldPublic: String
    let newPublic: String
    let transcriptSha256: String
    let proof: String
    let key: String
    let sas: String
    let confirmTag: String
    let archiveKey: String
    let ackKey: String
    let ackTag: String
  }

  struct ManInTheMiddle: Decodable {
    let qr: String
    let sid: String
    let oldPrivate: String
    let newPrivate: String
    let attackerPrivate: String
    let newSideSas: String
    let oldSideSas: String
    let newSideConfirmTag: String
    let oldSideConfirmTag: String
  }

  struct FixedKey: Decodable {
    let key: String
    let sas: String
    let confirmTag: String
    let archiveKey: String
    let ackKey: String
    let ackTag: String
  }

  struct LowOrderPoint: Decodable {
    let name: String
    let point: String
    let refused: Bool
  }

  struct Pairing: Decodable {
    let cases: [PairingCase]
    let mitm: ManInTheMiddle
    let fromFixedKey: FixedKey
    let lowOrder: [LowOrderPoint]
  }

  struct QrEncode: Decodable {
    let name: String
    let addrs: [String]
    let pk: String
    let sid: String
    let psk: String
    let exp: Int64
    let text: String
  }

  struct ParsedQr: Decodable {
    let addrs: [String]
    let pk: String
    let sid: String
    let psk: String
    let exp: Int64
  }

  struct QrParse: Decodable {
    let name: String
    let text: String
    let now: Int64
    let policy: String
    let expected: ParsedQr?
  }

  struct FrameWrite: Decodable {
    let payload: String
    let frame: String
  }

  struct FrameRead: Decodable {
    let name: String
    let bytes: String
    let payload: String?
    let failure: String?
  }

  struct Frames: Decodable {
    let write: [FrameWrite]
    let read: [FrameRead]
  }

  struct PrivateLanSample: Decodable {
    let address: String
    let allowed: Bool
  }

  struct PrivateLan: Decodable {
    let allowedPrefixes: [String]
    let samples: [PrivateLanSample]
  }

  /// The session of the scripted-peer tests: every byte each side writes.
  struct Wire: Decodable {
    let now: Int64
    let qr: String
    let addrs: [String]
    let oldPrivate: String
    let newPrivate: String
    let oldPublic: String
    let newPublic: String
    let sid: String
    let psk: String
    let sas: String
    let archiveKey: String
    let newToOld: String
    let confirmFrame: String
    let archive: String
    let ackFrame: String
    let wrongAckFrame: String
  }

  let constants: Constants
  let pairing: Pairing
  let qrEncode: [QrEncode]
  let qrParse: [QrParse]
  let frames: Frames
  let privateLan: PrivateLan
  let wire: Wire

  static func load() throws -> TransferFixture {
    try JSONDecoder().decode(TransferFixture.self, from: Fixtures.data("transfer_fixture.json"))
  }
}

/// Hex text and the bytes it stands for.
enum Hex {
  static func bytes(_ text: String) -> [UInt8] {
    precondition(text.utf8.count.isMultiple(of: 2), "odd hex text")
    let digits = Array(text.utf8)
    return stride(from: 0, to: digits.count, by: 2).map { index in
      let pair = String(decoding: digits[index..<(index + 2)], as: UTF8.self)
      guard let byte = UInt8(pair, radix: 16) else { preconditionFailure("not hex: \(pair)") }
      return byte
    }
  }

  static func text(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }
}

extension SecretBytes {
  /// The bytes as an array, for a test to compare.
  var array: [UInt8] { withUnsafeBytes { Array($0) } }
}
