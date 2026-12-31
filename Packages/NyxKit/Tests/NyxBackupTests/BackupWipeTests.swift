import Foundation
import NyxArchiveFormat
import NyxDomain
import NyxFoundation
import Testing
import os

@testable import NyxBackup

/// The secrets the archive code holds, and when it zeroes them. A test keeps the place of a buffer
/// as a number and reads it back at the step it names; a reference to the buffer would share it,
/// and a wipe of a shared array zeroes a copy.
@Suite(.timeLimit(.minutes(3)))
final class BackupWipeTests {
  private let source: BackupKit
  private let target: BackupKit

  init() throws {
    source = try BackupKit(prefs: BackupPrefs(strings: ["display_name": "Alice"]))
    target = try BackupKit()
  }

  deinit {
    source.close()
    target.close()
  }

  /// A file store that tells when the archive code looks a file up, and answers as `base` does.
  private struct LookupFileStore: BackupFileStore {
    let base: any BackupFileStore
    let onLookup: @Sendable () -> Void

    func fileFor(_ localFile: String) throws -> URL {
      onLookup()
      return try base.fileFor(localFile)
    }

    func hold(_ localFile: String) { base.hold(localFile) }

    func release(_ localFile: String) { base.release(localFile) }
  }

  @Test("the export zeroes the navia values once the records are written, before the media")
  func exportWipesBeforeTheMedia() async throws {
    try await Seed.populate(source, whistle: true)
    Seed.naviaStore(source, whistle: true)
    let atTheFirstFile = OSAllocatedUnfairLock<[[UInt8]]?>(initialState: nil)
    let store = LookupFileStore(base: source.files) { [source] in
      atTheFirstFile.withLock { seen in
        if seen == nil { seen = source.navia.exportedBuffers.map(\.contents) }
      }
    }

    _ = try await source.exporter(fileStore: store).export(
      output: MemorySink(), source: BackupKit.key(), includeMedia: true, cancel: CancelFlag(),
      progress: { _ in })

    let seen = try #require(atTheFirstFile.withLock { $0 }, "the export read no media file")
    #expect(!seen.isEmpty)
    for bytes in seen {
      #expect(bytes.allSatisfy { $0 == 0 }, "a navia value was still held while the media went")
    }
    // The values the fake store keeps were copied out, not wiped
    #expect(source.navia.text("secret", "\(Seed.me)#key-1") == "me-signing")
  }

  @Test("the restore zeroes the navia values once they are imported, before the settings go in")
  func restoreWipesAfterTheImport() async throws {
    try await Seed.populate(source, whistle: false)
    Seed.naviaStore(source, whistle: false)
    let bytes = try await source.backup()
    let atTheSettings = OSAllocatedUnfairLock<[[UInt8]]?>(initialState: nil)
    target.prefs.beforeWrite = { [target] in
      atTheSettings.withLock { $0 = target.navia.importedBuffers.map(\.contents) }
    }

    try await target.restore(bytes)

    let seen = try #require(atTheSettings.withLock { $0 }, "the restore wrote no settings")
    #expect(!seen.isEmpty)
    for bytes in seen {
      #expect(bytes.allSatisfy { $0 == 0 }, "a navia value was still held at the settings")
    }
    // What the store was given stayed whole
    #expect(target.navia.text("secret", "\(Seed.me)#key-1") == "me-signing")
  }

  // MARK: The key

  /// An Argon2id stand-in that keeps, by reference, the passphrase bytes and the key it was given
  /// and answered with, so a test can read them once the call that needed them has ended.
  private final class RecordingArgon2: Argon2Kdf, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(
      uncheckedState: (secrets: [SecretBytes](), keys: [SecretBytes]()))

    var secrets: [SecretBytes] { state.withLockUnchecked { $0.secrets } }
    var keys: [SecretBytes] { state.withLockUnchecked { $0.keys } }

    func derive(
      secret: SecretBytes, salt: [UInt8], params: Argon2Params
    ) async throws -> SecretBytes {
      let key = try await HashArgon2().derive(secret: secret, salt: salt, params: params)
      state.withLockUnchecked {
        $0.secrets.append(secret)
        $0.keys.append(key)
      }
      return key
    }
  }

  private func bytes(of secret: SecretBytes) -> [UInt8] {
    secret.withUnsafeBytes { Array($0) }
  }

  @Test("a passphrase's bytes and the key derived from it are zeroed when the call ends")
  func passphraseAndKeyAreWiped() async throws {
    let argon2 = RecordingArgon2()
    let crypto = BackupCrypto(argon2: argon2)
    let sink = MemorySink()

    let output = try await crypto.encryptingOutput(
      to: CountingOutput(sink), source: BackupKit.key())
    try output.write(Array("x".utf8))
    try output.close()
    _ = try await crypto.decryptingInput(
      from: TrackingInput(MemorySource(sink.bytes)), source: BackupKit.key())

    #expect(argon2.secrets.count == 2)
    #expect(argon2.keys.count == 2)
    for secret in argon2.secrets {
      #expect(secret.count > 0 && bytes(of: secret).allSatisfy { $0 == 0 })
    }
    for key in argon2.keys {
      #expect(key.count == BackupCrypto.keyBytes && bytes(of: key).allSatisfy { $0 == 0 })
    }
  }
}
