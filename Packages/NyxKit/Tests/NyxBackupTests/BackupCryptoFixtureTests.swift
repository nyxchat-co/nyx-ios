import Foundation
import NyxArchiveFormat
import NyxDomain
import NyxFixtures
import NyxFoundation
import NyxProtocol
import Testing
import os

@testable import NyxBackup

/// What nyx-android's `BackupCrypto` and `NaviaManager.deriveBackupKey` decide, from the fixture
/// `backup_archive_fixture.json` that `scripts/fixtures/backup/generate.sh` writes from Android's
/// own classes: the bytes handed to Argon2id (`nfkc`) and the verdict on a header against a key
/// source (`key_source_rules`).
@Suite(.timeLimit(.minutes(2)))
struct BackupCryptoFixtureTests {
  /// An `Argon2Kdf` that answers `key` and keeps the secrets it was asked to stretch.
  private final class RecordingArgon2: Argon2Kdf {
    private let key: [UInt8]
    private let seen = OSAllocatedUnfairLock(initialState: [[UInt8]]())

    init(key: [UInt8] = [UInt8](repeating: 7, count: 32)) {
      self.key = key
    }

    var secrets: [[UInt8]] { seen.withLock { $0 } }

    func derive(
      secret: SecretBytes, salt: [UInt8], params: Argon2Params
    ) async throws -> SecretBytes {
      let bytes = secret.withUnsafeBytes { Array($0) }
      seen.withLock { $0.append(bytes) }
      return SecretBytes(copying: key)
    }
  }

  private struct Missing: Error { let name: String }

  private static func cases(_ section: String) throws -> [JSONObject] {
    let root = try JSONObject(
      parsing: String(decoding: Fixtures.data("backup_archive_fixture.json"), as: UTF8.self))
    guard let array = root.optJSONArray(section) else { throw Missing(name: section) }
    return try (0..<array.count).map { index in
      guard let item = array.optJSONObject(index) else { throw Missing(name: section) }
      return item
    }
  }

  private static func text(_ item: JSONObject, _ name: String) throws -> String {
    guard let value = item.opt(name)?.stringValue else { throw Missing(name: name) }
    return value
  }

  private static func bytes(_ item: JSONObject, _ name: String) throws -> [UInt8] {
    let hex = Array(try text(item, name).utf8)
    guard hex.count.isMultiple(of: 2) else { throw Missing(name: name) }
    return try stride(from: 0, to: hex.count, by: 2).map { index in
      guard
        let byte = UInt8(String(decoding: hex[index..<index + 2], as: UTF8.self), radix: 16)
      else { throw Missing(name: name) }
      return byte
    }
  }

  @Test("should hand Argon2id the NFKC UTF-8 bytes nyx-android hands it, sealing and opening")
  func handsArgon2TheBytesAndroidDoes() async throws {
    let cases = try Self.cases("nfkc")
    #expect(cases.count == 16)
    for item in cases {
      let name = try Self.text(item, "name")
      let passphrase = try Self.text(item, "passphrase")
      let expected = try Self.bytes(item, "utf8")
      let argon2 = RecordingArgon2()
      let crypto = BackupCrypto(argon2: argon2)

      let sink = MemorySink()
      let output = try await crypto.encryptingOutput(
        to: CountingOutput(sink), source: .passphrase(passphrase))
      try output.write(Array("x".utf8))
      try output.close()
      _ = try await crypto.decryptingInput(
        from: TrackingInput(MemorySource(sink.bytes)), source: .passphrase(passphrase))

      #expect(argon2.secrets == [expected, expected], "\(name)")
    }
  }

  @Test("should decide each header against a key source as nyx-android does")
  func decidesLikeAndroid() async throws {
    let cases = try Self.cases("key_source_rules")
    #expect(cases.count == 12)
    // The stream head a valid archive has after its header; the key check is made before it
    let streamHead = [UInt8(TinkStreamingAead.headerBytes)] + [UInt8](repeating: 0, count: 39)
    for item in cases {
      let name = try Self.text(item, "name")
      let key = try Self.bytes(item, "key")
      let source: BackupKeySource =
        item.opt("passphrase_source") == .bool(true)
        ? .passphrase(BackupKit.passphrase) : .session(.init(key))
      let crypto = BackupCrypto(argon2: RecordingArgon2(key: key))
      let input = TrackingInput(MemorySource(try Self.bytes(item, "bytes") + streamHead))

      let verdict: String
      do {
        _ = try await crypto.decryptingInput(from: input, source: source)
        verdict = "ok"
      } catch ArchiveError.tooNew {
        verdict = "too_new"
      } catch ArchiveError.corrupt {
        verdict = "corrupt"
      } catch is ArchiveAuthError {
        verdict = "auth"
      }

      #expect(verdict == (try Self.text(item, "verdict")), "\(name)")
    }
  }
}
