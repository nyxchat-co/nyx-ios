import CryptoKit
import Foundation
import NyxDomain
import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxPushCore

/// Pins the wake payload of `docs/protocols/push.md`, "The push" against fixed vectors: the
/// envelope `{v, p}`, the 46 sealed bytes under a device push key with the AAD `nyx-push/1`, and
/// the 18-byte plaintext `format ‖ kinds ‖ 16 bytes of padding`. The port of nyx-android's
/// `WakePayloadTest`, with its vectors as they are.
///
/// The vectors were computed outside both code bases, with Apple CryptoKit's AES-GCM, from the
/// design's shape: the device push key is the bytes 0x00 to 0x1f and the nonce the bytes 0x00 to
/// 0x0b, the convention of navia-server's `push/keys.rs` vectors.
///
/// A ring (`0x04`) is not a kind this app reads while calls are not built: it reads like any other
/// bit it does not know.
struct WakePayloadTests {
  private let keystore = InMemoryPushKeyStore()
  private let keys: DevicePushKeys

  init() {
    keystore.importRaw(Self.vectorKey, at: .a)
    keys = DevicePushKeys(store: keystore)
  }

  // MARK: - The vectors

  @Test("should read the chat vector as chat")
  func chatVector() throws {
    #expect(try kindsOf(Self.chat) == [.chat])
  }

  @Test("should not read a whistle wake, since a whistle has no push")
  func whistleVector() throws {
    #expect(try kindsOf(Self.whistle) == nil)
    #expect(try kindsOf(Self.allThree) == nil)
  }

  @Test("should read the connection vector as connection")
  func connectionVector() throws {
    #expect(try kindsOf(Self.connection) == [.connection])
  }

  @Test("should read a coalesced wake as every kind it names, in a fixed order")
  func coalesced() throws {
    #expect(try kindsOf(Self.vector(kinds: 0x09)) == [.chat, .connection])
  }

  @Test("should ignore the padding")
  func padding() throws {
    #expect(try kindsOf(Self.chatNonzeroPadding) == [.chat])
  }

  @Test(
    "should not read a ring, zero kinds, an unknown bit or an unknown format",
    arguments: [
      WakePayloadTests.ring, WakePayloadTests.zeroKinds, WakePayloadTests.unknownBit,
      WakePayloadTests.unknownFormat,
    ]
  )
  func unreadable(vector: String) throws {
    #expect(try kindsOf(vector) == nil)
  }

  @Test("should open each vector to the plaintext it was sealed from")
  func opens() throws {
    let plaintext = keys.open(current: .a, sealed: try sealed(Self.chat))

    #expect(plaintext.map { Array($0) } == [0x01, 0x01] + [UInt8](repeating: 0, count: 16))
  }

  @Test(
    "should give every vector the constant size of 62 characters",
    arguments: [
      WakePayloadTests.chat, WakePayloadTests.whistle, WakePayloadTests.connection,
      WakePayloadTests.allThree, WakePayloadTests.ring, WakePayloadTests.zeroKinds,
      WakePayloadTests.unknownBit, WakePayloadTests.unknownFormat,
      WakePayloadTests.chatNonzeroPadding,
    ]
  )
  func constantSize(vector: String) {
    #expect(vector.utf8.count == 62)
    #expect(Base64Url.decode(vector)?.count == 46)
  }

  @Test("should match a sealing done here with the same key and nonce")
  func sealsAlike() throws {
    // Given - CryptoKit's own AES-GCM, with the vectors' key and nonce
    let local = try sealAsMediator(
      key: Self.vectorKey,
      nonce: Self.vectorNonce,
      plaintext: [0x01, 0x08] + [UInt8](repeating: 0, count: 16)
    )

    // Then - byte for byte the vector, so both implementations seal alike
    #expect(Base64Url.encode(local) == Self.connection)
  }

  // MARK: - What does not open

  @Test("should open nothing sealed under another AAD")
  func otherAAD() throws {
    #expect(keys.open(current: .a, sealed: try sealed(Self.otherAAD)) == nil)
  }

  @Test("should open nothing sealed under another key")
  func otherKey() throws {
    #expect(keys.open(current: .a, sealed: try sealed(Self.otherKey)) == nil)
  }

  @Test("should open nothing with a flipped bit")
  func flippedBit() throws {
    var bytes = try #require(Base64Url.decode(Self.chat))
    bytes[20] ^= 0x01

    let envelope = WakePayload.envelope(of: wake(Base64Url.encode(bytes)))

    guard case .sealed(let sealed) = envelope else {
      Issue.record("a flipped bit is still a well-formed p")
      return
    }
    #expect(keys.open(current: .a, sealed: sealed) == nil)
  }

  @Test("should open under the other slot when the current one holds another key")
  func otherSlot() throws {
    // Given - the vector key sits in A, and B is current with a key of its own
    keystore.importRaw([UInt8](repeating: 0x55, count: 32), at: .b)

    // Then - B first, then A
    let plaintext = keys.open(current: .b, sealed: try sealed(Self.chat))
    #expect(plaintext.flatMap(WakePayload.kinds(of:)) == [.chat])
  }

  @Test("should try both slots when no key is current")
  func noCurrentSlot() throws {
    // Given - the vector key moved to B, with nothing current
    try keystore.deleteKey(at: .a)
    keystore.importRaw(Self.vectorKey, at: .b)

    // Then
    let plaintext = keys.open(current: nil, sealed: try sealed(Self.chat))
    #expect(plaintext.flatMap(WakePayload.kinds(of:)) == [.chat])
  }

  @Test("should open nothing once both slots are deleted")
  func bothDeleted() throws {
    try keys.deleteAll()

    #expect(keys.open(current: .a, sealed: try sealed(Self.chat)) == nil)
    #expect(keystore.deletions == [.a, .b])
  }

  // MARK: - The envelope

  @Test("should read a version 1 envelope with a well-formed p as sealed")
  func sealedEnvelope() throws {
    let sealed = try sealed(Self.chat)

    #expect(Array(sealed.nonce) == Self.vectorNonce)
    #expect(sealed.ciphertext.count == 34)
  }

  @Test("should ignore a message of another version or with no version")
  func notAWake() {
    for data in [["v": "2", "p": Self.chat], ["p": Self.chat], [:]] {
      guard case .notAWake = WakePayload.envelope(of: data) else {
        Issue.record("\(data.keys.sorted()) reads as a wake")
        continue
      }
    }
  }

  @Test("should read a version 1 envelope whose p is missing or malformed as damaged")
  func damaged() {
    let cases: [[String: String]] = [
      ["v": "1"],
      wake(""),
      wake(String(Self.chat.dropLast(1))),
      wake(Self.chat + "A"),
      wake(String(Self.chat.dropLast(2)) + "=="),
      wake(Self.chat.replacingOccurrences(of: "-", with: "+")),
      wake(String(repeating: "!", count: 62)),
    ]
    for (index, data) in cases.enumerated() {
      guard case .damaged = WakePayload.envelope(of: data) else {
        Issue.record("case \(index) is not damaged")
        continue
      }
    }
  }

  @Test("should keep the sealed bytes out of its string form")
  func stringForm() throws {
    let sealed = try sealed(Self.chat)

    #expect(String(describing: sealed) == "Sealed")
    #expect(String(reflecting: sealed) == "Sealed")
    var dumped = ""
    dump(WakePayload.Envelope.sealed(sealed), to: &dumped)
    #expect(!dumped.contains("bytes"))
    #expect(!dumped.contains("nonce"))
  }

  @Test("should read only an 18-byte plaintext")
  func plaintextSize() {
    #expect(WakePayload.kinds(of: Data([0x01, 0x01] + [UInt8](repeating: 0, count: 15))) == nil)
    #expect(WakePayload.kinds(of: Data([0x01, 0x01] + [UInt8](repeating: 0, count: 17))) == nil)
    #expect(WakePayload.kinds(of: Data([0x01, 0x02] + [UInt8](repeating: 0, count: 16))) == nil)
  }

  // MARK: - iOS

  @Test("should ignore the unused low bits of the last character, as Java's decoder does")
  func lenientLastCharacter() throws {
    // Given - the chat vector ends in "w" (48); "x" (49) sets one of the four unused bits, which
    // Base64Url refuses and java.util.Base64 ignores
    #expect(Self.chat.hasSuffix("w"))
    let lenient = String(Self.chat.dropLast()) + "x"
    #expect(Base64Url.decode(lenient) == nil)

    // Then - the same bytes as the vector
    let sealed = try sealed(lenient)
    #expect(try kindsOf(lenient) == [.chat])
    #expect(sealed.nonce + sealed.ciphertext == Base64Url.decode(Self.chat))
  }

  @Test("should read only text values of v and p from an APNs payload")
  func apnsPayload() {
    let userInfo: [AnyHashable: Any] = [
      "aps": ["alert": ["loc-key": "notification_new_message"], "mutable-content": 1],
      "v": "1",
      "p": Self.chat,
      "other": "x",
    ]
    #expect(WakePayload.data(of: userInfo) == ["v": "1", "p": Self.chat])

    // A number is not the text "1": not a wake this app reads.
    let numbered: [AnyHashable: Any] = ["v": 1, "p": Self.chat]
    #expect(WakePayload.data(of: numbered) == ["p": Self.chat])
    guard case .notAWake = WakePayload.envelope(of: WakePayload.data(of: numbered)) else {
      Issue.record("a numeric v reads as a wake")
      return
    }
  }

  // MARK: - Ring and cancel (the server's vectors, ring id a0 a1 a2 a3 a4 a5 a6 a7)

  @Test("should read the ring id of a ring and the id and woken kinds of a cancel")
  func ringAndCancelVectors() throws {
    let ring = try keys.open(
      current: .a,
      sealed: sealed("AAECAwQFBgcICQoLRgZ2umdGZr4r5peLsel4bYPWOCbQPEdUOC8St5iKw26whw"))
    #expect(ring.flatMap(WakePayload.ringId(of:)) == "a0a1a2a3a4a5a6a7")
    #expect(ring.flatMap(WakePayload.cancel(of:)) == nil)

    let cancels: [(String, [NotificationKind])] = [
      ("AAECAwQFBgcICQoLRhJ2umdGZr4r5peLsel4bYPW2UFjx7YuRbttt1xcFGQS5w", []),
      ("AAECAwQFBgcICQoLRhN2umdGZr4r5peLsel4bYPWagb_9NCXlqWUIgatMA4wYA", [.chat]),
      ("AAECAwQFBgcICQoLRht2umdGZr4r5peLsel4bYPWvjoeb-VZDlJYiNEkE18kXw", [.chat, .connection]),
    ]
    for (vector, woken) in cancels {
      let plaintext = try #require(keys.open(current: .a, sealed: try sealed(vector)))
      #expect(
        WakePayload.cancel(of: plaintext)
          == WakePayload.Cancel(id: "a0a1a2a3a4a5a6a7", woken: woken))
      #expect(WakePayload.ringId(of: plaintext) == nil)
      #expect(WakePayload.kinds(of: plaintext) == nil)
    }
  }

  @Test("should read a message wake as neither a ring nor a cancel")
  func messageWakeIsNoRingOrCancel() throws {
    let plaintext = try #require(keys.open(current: .a, sealed: try sealed(Self.chat)))
    #expect(WakePayload.ringId(of: plaintext) == nil)
    #expect(WakePayload.cancel(of: plaintext) == nil)
  }

  @Test("should make a dismiss token of a ring's id and secret, and of nothing else")
  func dismissToken() {
    let id: [UInt8] = (0xa0...0xa7).map(UInt8.init)
    let secret: [UInt8] = (0xb0...0xb7).map(UInt8.init)
    let zeros = [UInt8](repeating: 0, count: 8)
    func plaintext(_ format: UInt8, _ kinds: UInt8, _ secret: [UInt8]) -> Data {
      Data([format, kinds] + id + secret)
    }

    #expect(
      WakePayload.dismissToken(of: plaintext(1, 0x04, secret)) == DismissToken(id + secret))
    let none: [(String, Data)] = [
      ("a secret of zeros", plaintext(1, 0x04, zeros)),
      ("a cancel", plaintext(1, 0x10, secret)),
      ("a message wake", plaintext(1, 0x01, secret)),
      ("a ring with another bit", plaintext(1, 0x05, secret)),
      ("another format", plaintext(2, 0x04, secret)),
      ("a short plaintext", Data([1, 0x04] + id)),
    ]
    for (name, plaintext) in none {
      #expect(WakePayload.dismissToken(of: plaintext) == nil, "\(name)")
    }
  }

  @Test("should refuse a cancel that names a bit it does not know")
  func cancelWithUnknownBit() {
    let ids = [UInt8](repeating: 0, count: 16)
    #expect(WakePayload.cancel(of: Data([0x01, 0x12] + ids)) == nil)
    #expect(WakePayload.cancel(of: Data([0x01, 0x10] + ids[1...])) == nil)
  }

  // MARK: - Helpers

  private func kindsOf(_ vector: String) throws -> [NotificationKind]? {
    keys.open(current: .a, sealed: try sealed(vector)).flatMap(WakePayload.kinds(of:))
  }

  private func sealed(_ vector: String) throws -> WakePayload.Sealed {
    guard case .sealed(let sealed) = WakePayload.envelope(of: wake(vector)) else {
      throw VectorError.notSealed
    }
    return sealed
  }

  private func wake(_ p: String) -> [String: String] {
    ["v": "1", "p": p]
  }

  private enum VectorError: Error {
    case notSealed
  }

  /// The device push key of the vectors: the bytes 0x00 to 0x1f.
  static let vectorKey: [UInt8] = (0..<32).map(UInt8.init)

  /// The nonce of the vectors: the bytes 0x00 to 0x0b.
  static let vectorNonce: [UInt8] = (0..<12).map(UInt8.init)

  /// `p` for format 0x01 and `kinds`, sealed under the vectors' key and nonce as the server seals.
  static func vector(kinds: UInt8) throws -> String {
    let plaintext = Data([0x01, kinds] + [UInt8](repeating: 0, count: 16))
    let box = try AES.GCM.seal(
      plaintext, using: SymmetricKey(data: Data(vectorKey)),
      nonce: try AES.GCM.Nonce(data: Data(vectorNonce)), authenticating: WakePayload.aad)
    return try #require(box.combined).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  // `p` for format 0x01, the kinds byte named, and 16 zero bytes of padding.
  static let chat = "AAECAwQFBgcICQoLRgPWG8XlwhuNQZeLsel4bYPWRk182N0t4QwlbdU3NFnI-w"
  static let whistle = "AAECAwQFBgcICQoLRgDWG8XlwhuNQZeLsel4bYPWUYXYjXbnlC8v0jokWOevcw"
  static let connection = "AAECAwQFBgcICQoLRgrWG8XlwhuNQZeLsel4bYPWITYBcI5aquUQUlhPM2L-Qw"

  /// Kinds 0x0b: chat, whistle and connection. The whistle bit is no longer read, so this wake reads
  /// as none.
  static let allThree = "AAECAwQFBgcICQoLRgnWG8XlwhuNQZeLsel4bYPWNv6lJSWQ38Ya7bdcX9yZyw"

  /// Kinds 0x04: a ring.
  static let ring = "AAECAwQFBgcICQoLRgbWG8XlwhuNQZeLsel4bYPWfhSQJiFzfmk6reQCgZtgYw"

  /// Kinds 0x00.
  static let zeroKinds = "AAECAwQFBgcICQoLRgLWG8XlwhuNQZeLsel4bYPW9Qrg67uUMhLc-I_GEDPqfA"

  /// Kinds 0x10, a bit no kind uses.
  static let unknownBit = "AAECAwQFBgcICQoLRhLWG8XlwhuNQZeLsel4bYPWn3Mj3dAJA_1FrSDUVpHCAw"

  /// Format 0x02 with kinds 0x01.
  static let unknownFormat = "AAECAwQFBgcICQoLRQPWG8XlwhuNQZeLsel4bYPW8OkpcxdYwgaagsZbij5A5A"

  /// Kinds 0x01 with every padding byte 0xff.
  static let chatNonzeroPadding = "AAECAwQFBgcICQoLRgMp5DoaPeRyvmh0ThaHknwprZ00iSzJwRa_YNj--2vdyQ"

  /// The chat plaintext sealed with the AAD `nyx-push/2`.
  static let otherAAD = "AAECAwQFBgcICQoLRgPWG8XlwhuNQZeLsel4bYPWaKkoZnaUykkZOzpe5MUVSg"

  /// The chat plaintext sealed under the key 0x20 to 0x3f.
  static let otherKey = "AAECAwQFBgcICQoLXVNdp0o16-y8-cnGJnNePBNwW7ldP529YpBGsV8fQOmV4A"
}
