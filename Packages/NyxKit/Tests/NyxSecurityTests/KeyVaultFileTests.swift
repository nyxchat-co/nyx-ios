import CryptoKit
import Foundation
import Testing

@testable import NyxSecurity

/// The vault's file layout, with no Keychain and no file system in it: the round trip, the
/// associated data that binds the cost and the salt to the PIN block, and the flags that do not
/// need the PIN, the duress block and its mark, and the PIN format flags. Ported from nyx-android's
/// `KeyVaultFileTest`.
///
/// Not ported, as the vault file has no biometric block between the PIN block and the duress
/// block:
/// - `the biometric block survives a PIN re-wrap, since its associated data excludes the salt and
///   the flags`
/// - `the biometric block of a vault without one is all zero bytes`
@Suite
struct KeyVaultFileTests {
  private let kek = SymmetricKey(data: (0..<32).map { UInt8($0 + 1) })
  private let keys = (0..<64).map { UInt8($0) }

  private func header(flags: UInt8 = 0, salt: [UInt8] = [UInt8](repeating: 9, count: 16))
    -> VaultHeader
  {
    VaultHeader(flags: flags, memoryKib: 65_536, iterations: 3, parallelism: 1, pinSalt: salt)
  }

  private func seal(_ header: VaultHeader, nonce: [UInt8]) throws -> [UInt8] {
    let box = try AES.GCM.seal(
      keys, using: kek, nonce: AES.GCM.Nonce(data: nonce), authenticating: header.aad)
    return Array(box.ciphertext) + Array(box.tag)
  }

  private func open(_ file: VaultFile) throws -> [UInt8] {
    let tagStart = file.pinCiphertext.count - 16
    let box = try AES.GCM.SealedBox(
      nonce: AES.GCM.Nonce(data: file.pinNonce),
      ciphertext: file.pinCiphertext[..<tagStart], tag: file.pinCiphertext[tagStart...])
    return Array(try AES.GCM.open(box, using: kek, authenticating: file.header.aad))
  }

  private func vault(_ header: VaultHeader) throws -> VaultFile {
    let nonce = [UInt8](repeating: 5, count: 12)
    return VaultFile(
      header: header, pinNonce: nonce, pinCiphertext: try seal(header, nonce: nonce),
      duressNonce: [UInt8](repeating: 6, count: 12),
      duressCiphertext: [UInt8](repeating: 7, count: 80),
      duressMark: [UInt8](repeating: 8, count: 32))
  }

  @Test("encodes to the fixed layout and decodes back")
  func roundTrip() throws {
    // Given
    let file = try vault(header(flags: VaultHeader.flagBiometric | VaultHeader.flagCommitted))

    // When
    let bytes = KeyVaultFile.encode(file)
    let decoded = try KeyVaultFile.decode(bytes)

    // Then
    #expect(bytes.count == 245)
    #expect(bytes.count == KeyVaultFile.fileBytes)
    #expect(String(decoding: bytes[0..<6], as: UTF8.self) == "NYXKV2")
    #expect(decoded.header.flags == 5)
    #expect(decoded.header.memoryKib == 65_536)
    #expect(decoded.header.iterations == 3)
    #expect(decoded.header.parallelism == 1)
    #expect(decoded.header.pinSalt == file.header.pinSalt)
    #expect(decoded.pinNonce == file.pinNonce)
    #expect(decoded.pinCiphertext == file.pinCiphertext)
    #expect(decoded.duressNonce == file.duressNonce)
    #expect(decoded.duressCiphertext == file.duressCiphertext)
    #expect(decoded.duressMark == file.duressMark)
    #expect(KeyVaultFile.encode(decoded) == bytes)
  }

  @Test("the flags round trip", arguments: [UInt8(0), 1, 4, 5, 8, 13, 16, 21])
  func flagsRoundTrip(flags: UInt8) throws {
    let decoded = try KeyVaultFile.decode(KeyVaultFile.encode(vault(header(flags: flags))))

    #expect(decoded.header.flags == flags)
    #expect(decoded.header.hasBiometricBlock == (flags & 1 != 0))
    #expect(decoded.header.isCommitted == (flags & 4 != 0))
  }

  @Test("a flipped header byte fails the PIN block's authentication", arguments: [9, 28])
  func flippedHeaderByte(offset: Int) throws {
    // Given - the vault with one byte of the Argon2 cost, then one of the salt, changed
    var bytes = KeyVaultFile.encode(try vault(header()))
    bytes[offset] ^= 1

    // When
    let decoded = try KeyVaultFile.decode(bytes)

    // Then
    #expect {
      try open(decoded)
    } throws: { error in
      if case CryptoKitError.authenticationFailure = error { true } else { false }
    }
  }

  @Test(
    "the flags are not bound to the PIN block, so the biometric flag and the committed flag change without the PIN"
  )
  func flagsAreNotBound() throws {
    // Given
    var bytes = KeyVaultFile.encode(try vault(header()))
    bytes[VaultHeader.flagsOffset] = VaultHeader.flagBiometric | VaultHeader.flagCommitted

    // When
    let decoded = try KeyVaultFile.decode(bytes)

    // Then
    #expect(try open(decoded) == keys)
  }

  @Test("refuses bytes that are not a vault")
  func refusesForeignBytes() throws {
    let good = KeyVaultFile.encode(try vault(header()))
    var wrongMagic = good
    wrongMagic[0] = UInt8(ascii: "X")

    #expect(throws: VaultFormatError.wrongLength) {
      try KeyVaultFile.decode(Array(good.dropLast()))
    }
    #expect(throws: VaultFormatError.wrongLength) { try KeyVaultFile.decode(good + [0]) }
    #expect(throws: VaultFormatError.wrongMagic) { try KeyVaultFile.decode(wrongMagic) }
    #expect(throws: VaultFormatError.wrongLength) { try KeyVaultFile.decode([]) }
  }

  @Test(
    "refuses cost parameters that Argon2 would reject or that would cost nothing",
    arguments: [
      (UInt32(1_024), UInt8(3), UInt8(1)), (65_536, 0, 1), (65_536, 3, 0), (65_536, 3, 9),
      (1_000_000, 3, 1), (65_536, 11, 1),
    ])
  func refusesUnusableCost(memoryKib: UInt32, iterations: UInt8, parallelism: UInt8) throws {
    let costly = VaultHeader(
      flags: 0, memoryKib: memoryKib, iterations: iterations, parallelism: parallelism,
      pinSalt: [UInt8](repeating: 0, count: 16))
    let bytes = KeyVaultFile.encode(try vault(costly))

    #expect(throws: VaultFormatError.unusableCost) { try KeyVaultFile.decode(bytes) }
  }

  // MARK: Not on Android

  @Test("accepts the writer's cost up to the ceilings of Navia's Argon2 and nothing past either")
  func costBounds() throws {
    for (memoryKib, iterations, parallelism) in [
      (UInt32(65_536), UInt8(3), UInt8(1)), (262_144, 10, 4),
    ] {
      let bounded = VaultHeader(
        flags: 0, memoryKib: memoryKib, iterations: iterations, parallelism: parallelism,
        pinSalt: [UInt8](repeating: 0, count: 16))
      let decoded = try KeyVaultFile.decode(KeyVaultFile.encode(try vault(bounded)))
      #expect(decoded.header.memoryKib == memoryKib)
    }
    for (memoryKib, iterations, parallelism) in [
      (UInt32(65_535), UInt8(3), UInt8(1)), (65_536, 2, 1), (8_192, 1, 1), (262_145, 10, 4),
      (65_536, 3, 5),
    ] {
      let past = VaultHeader(
        flags: 0, memoryKib: memoryKib, iterations: iterations, parallelism: parallelism,
        pinSalt: [UInt8](repeating: 0, count: 16))
      #expect(throws: VaultFormatError.unusableCost) {
        try KeyVaultFile.decode(KeyVaultFile.encode(try vault(past)))
      }
    }
  }

  @Test(
    "the duress block's associated data is the header's with a label, so it never opens as a PIN block"
  )
  func duressAad() {
    let h = header()

    #expect(KeyVaultFile.duressAad(h) == h.aad + Array("duress".utf8))
    #expect(KeyVaultFile.duressAad(h) != h.aad)
  }

  @Test("a block sealed for the PIN does not open as the duress block, nor the other way round")
  func blocksAreBoundToTheirSlot() throws {
    let h = header()
    let nonce = [UInt8](repeating: 3, count: 12)
    let box = try AES.GCM.seal(
      keys, using: kek, nonce: AES.GCM.Nonce(data: nonce),
      authenticating: KeyVaultFile.duressAad(h))

    #expect(throws: CryptoKitError.self) {
      try AES.GCM.open(box, using: kek, authenticating: h.aad)
    }
    #expect(
      try Array(AES.GCM.open(box, using: kek, authenticating: KeyVaultFile.duressAad(h))) == keys)
  }

  @Test("matches the byte layout of nyx-android's KeyVaultFile without its biometric block")
  func androidLayout() throws {
    // The 245 bytes of Android's file for these fields, without the biometric block: "NYXKV2",
    // flags, m_kib u32 BE, t, p, the salt, the PIN block, the duress block and the mark
    let salt = (0..<16).map { UInt8($0) }
    let nonce = (0..<12).map { UInt8(0xA0 + $0) }
    let ciphertext = (0..<80).map { UInt8(0x10 + $0) }
    let duressNonce = (0..<12).map { UInt8(0xC0 + $0) }
    let duressCiphertext = (0..<80).map { UInt8(0x60 + $0) }
    let mark = (0..<32).map { UInt8(0xE0 + $0) }
    let file = VaultFile(
      header: VaultHeader(
        flags: 0x0D, memoryKib: 65_536, iterations: 3, parallelism: 1, pinSalt: salt),
      pinNonce: nonce, pinCiphertext: ciphertext, duressNonce: duressNonce,
      duressCiphertext: duressCiphertext, duressMark: mark)
    let magic = Array("NYXKV2".utf8)
    let cost: [UInt8] = [0x00, 0x01, 0x00, 0x00, 0x03, 0x01]
    var expected = magic + [0x0D]
    expected += cost
    expected += salt
    expected += nonce
    expected += ciphertext
    expected += duressNonce
    expected += duressCiphertext
    expected += mark
    // The AAD is the header with the flags byte zeroed
    var aad = magic + [0x00]
    aad += cost
    aad += salt

    #expect(expected.count == 245)
    #expect(KeyVaultFile.encode(file) == expected)
    #expect(try KeyVaultFile.decode(expected) == file)
    #expect(file.header.aad == aad)
  }

  @Test("refuses the first version's file, which is shorter and has another magic")
  func refusesTheOldLayout() throws {
    let old = Array("NYXKV1".utf8) + [UInt8](repeating: 0, count: 115)

    #expect(old.count == 121)
    #expect(throws: VaultFormatError.wrongLength) { try KeyVaultFile.decode(old) }
  }
}
