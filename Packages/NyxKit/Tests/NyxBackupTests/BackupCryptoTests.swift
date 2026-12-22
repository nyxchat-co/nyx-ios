import Foundation
import NyxArchiveFormat
import NyxDomain
import Testing

@testable import NyxBackup

/// The key seam of the archive. Ported from nyx-android's `BackupCryptoTest`, over a stand-in for
/// Argon2id that is a hash, as Android's test answers `deriveBackupKey`.
///
/// Not ported: `BackupKeySource.Session(ByteArray(31))` throwing `IllegalArgumentException`. The
/// port's `SessionKey` stops the process with a precondition, which a test cannot observe.
@Suite(.timeLimit(.minutes(2)))
struct BackupCryptoTests {
  private let crypto = BackupCrypto(argon2: HashArgon2())

  private func seal(_ source: BackupKeySource, _ plaintext: [UInt8]) async throws -> [UInt8] {
    let sink = MemorySink()
    let output = try await crypto.encryptingOutput(to: CountingOutput(sink), source: source)
    try output.write(plaintext)
    try output.close()
    return sink.bytes
  }

  private func open(_ sealed: [UInt8], _ source: BackupKeySource) async throws -> OpenedArchive {
    try await crypto.decryptingInput(from: TrackingInput(MemorySource(sealed)), source: source)
  }

  private func readAll(_ input: any ArchiveInput) throws -> [UInt8] {
    var bytes: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = try buffer.withUnsafeMutableBytes { try input.read(into: $0) }
      if count == 0 { return bytes }
      bytes += buffer[..<count]
    }
  }

  @Test("should round trip a plaintext larger than several segments under a passphrase")
  func roundTripsSeveralSegments() async throws {
    let plain = (0..<(3 * 1024 * 1024 + 17)).map { UInt8(truncatingIfNeeded: $0 &* 31) }
    let sealed = try await seal(BackupKit.key(), plain)

    let opened = try await open(sealed, BackupKit.key())

    #expect(opened.header.mode == .passphrase)
    #expect(try readAll(opened.input) == plain)
  }

  @Test("should write the header in the clear before the ciphertext")
  func headerInTheClear() async throws {
    let sealed = try await seal(BackupKit.key(), Array("x".utf8))
    #expect(Array(sealed[0..<8]) == Array("NYXARCH1".utf8))
  }

  @Test("should not open under a wrong passphrase")
  func wrongPassphrase() async throws {
    let sealed = try await seal(BackupKit.key(), Array("secret".utf8))
    await #expect(throws: ArchiveAuthError.self) {
      _ = try await open(sealed, BackupKit.key("wrong"))
    }
  }

  @Test("should fail on a flipped byte in the header, because the header is the associated data")
  func flippedHeaderByte() async throws {
    var sealed = try await seal(BackupKit.key(), Array("secret".utf8))
    sealed[40] ^= 1  // archive id
    await #expect(throws: ArchiveAuthError.self) {
      _ = try await open(sealed, BackupKit.key())
    }
  }

  @Test("should fail on a flipped byte in the ciphertext and on a truncation")
  func flippedCiphertextAndTruncation() async throws {
    let sealed = try await seal(BackupKit.key(), [UInt8](repeating: 3, count: 2_500_000))

    var flipped = sealed
    flipped[sealed.count - 100] ^= 1
    let opened = try await open(flipped, BackupKit.key())
    #expect(throws: ArchiveError.self) { _ = try readAll(opened.input) }

    // Cut exactly at a segment boundary, the case the last-segment flag exists to catch
    let cut = Array(sealed[0..<(ArchiveHeader.size + 1024 * 1024 * 2)])
    let cutOpened = try await open(cut, BackupKit.key())
    #expect(throws: ArchiveError.self) { _ = try readAll(cutOpened.input) }
  }

  @Test("should take a 32 byte session key in mode 2 and refuse the other mode")
  func sessionKeyAndModeMismatch() async throws {
    let key = BackupKeySource.session(.init((0..<32).map { UInt8($0) }))
    let sealed = try await seal(key, Array("hi".utf8))

    let opened = try await open(sealed, key)
    #expect(opened.header.mode == .session)
    #expect(try readAll(opened.input) == Array("hi".utf8))

    await #expect(throws: ArchiveError.corrupt) {
      _ = try await open(sealed, BackupKit.key())
    }
  }

  @Test("should write 128 MiB, three passes and one lane, whatever the device")
  func writerCost() {
    #expect(crypto.passphraseParams().memoryKib == 128 * 1024)
    #expect(crypto.passphraseParams().iterations == 3)
    #expect(crypto.passphraseParams().parallelism == 1)
    #expect(crypto.newHeader(for: BackupKit.key()).salt.contains { $0 != 0 })
  }

  // MARK: iOS only

  @Test("should read a header of 128 MiB and one of 64 MiB, and refuse one below the floor")
  func readerFloorsEqualWriterFloors() async throws {
    // The reader takes what the weakest writer wrote (nyx-android's low-RAM 64 MiB) up to what a
    // normal one writes, on every device: a header at either cost gets as far as its tag, which a
    // wrong key fails; below the floor it is refused before any key is derived
    func header(memoryKib: Int, iterations: Int = 3) -> [UInt8] {
      ArchiveHeader(
        mode: .passphrase, salt: [UInt8](repeating: 1, count: 16),
        cost: .init(memoryKib: memoryKib, iterations: iterations, parallelism: 1),
        archiveId: [UInt8](repeating: 2, count: 16)
      ).bytes()
    }
    for memoryKib in [64 * 1024, 128 * 1024] {
      await #expect(throws: ArchiveAuthError.self) {
        _ = try await crypto.decryptingInput(
          from: TrackingInput(MemorySource(header(memoryKib: memoryKib))), source: BackupKit.key())
      }
    }
    for refused in [header(memoryKib: 64 * 1024 - 1), header(memoryKib: 128 * 1024, iterations: 2)]
    {
      await #expect(throws: ArchiveError.corrupt) {
        _ = try await crypto.decryptingInput(
          from: TrackingInput(MemorySource(refused)), source: BackupKit.key())
      }
    }
  }

  @Test(
    "a passphrase derives from its NFKC form, so the composed and the compatible spellings agree")
  func passphraseIsNormalised() async throws {
    // The ligature and the digit with a superscript are compatibility forms of "fi" and "2"
    let typed = "\u{FB01}ne\u{00B2} passphrase"
    let plain = "fine2 passphrase"
    let sealed = try await seal(.passphrase(typed), Array("x".utf8))

    let opened = try await open(sealed, .passphrase(plain))

    #expect(try readAll(opened.input) == Array("x".utf8))
  }

  @Test("each archive gets a header of its own: a fresh salt and id")
  func freshHeaders() async throws {
    let first = crypto.newHeader(for: BackupKit.key())
    let second = crypto.newHeader(for: BackupKit.key())
    #expect(first.salt != second.salt)
    #expect(first.archiveId != second.archiveId)
  }
}
