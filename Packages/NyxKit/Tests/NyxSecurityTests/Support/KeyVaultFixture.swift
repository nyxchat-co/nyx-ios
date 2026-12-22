import CryptoKit
import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import os

@testable import NyxSecurity

/// An `Argon2Kdf` that answers fast and deterministically, the stand-in for nyx-android's
/// `FakeArgon2Kdf`: SHA-256 over the secret, the salt and the cost. It records what it was asked,
/// and keeps every secret it was handed and every key it returned, by reference, so a test can see
/// that the caller wiped them.
///
/// `@unchecked Sendable`: one lock guards every stored value, the buffers included, which are
/// handed out and read only through it.
final class FakeArgon2Kdf: Argon2Kdf, @unchecked Sendable {
  struct Call: Equatable, Sendable {
    let secret: [UInt8]
    let salt: [UInt8]
    let params: Argon2Params
  }

  private struct State {
    var calls: [Call] = []
    var secrets: [SecretBytes] = []
    var outputs: [SecretBytes] = []
    var failure: (any Error)?
    var hold: (@Sendable () async throws -> Void)?
    var answer: [UInt8]?
  }

  private let state = OSAllocatedUnfairLock(uncheckedState: State())

  /// What it was asked, oldest first.
  var calls: [Call] { state.withLockUnchecked { $0.calls } }

  /// The cost of each call.
  var params: [Argon2Params] { calls.map(\.params) }

  /// Every secret handed in, by reference.
  var secrets: [SecretBytes] { state.withLockUnchecked { $0.secrets } }

  /// Every key returned, by reference.
  var outputs: [SecretBytes] { state.withLockUnchecked { $0.outputs } }

  /// Makes every later call throw `error`, after it is recorded; nil derives again.
  func fail(with error: (any Error)?) {
    state.withLockUnchecked { $0.failure = error }
  }

  /// Runs `action` in every later call, after it is recorded and before it answers.
  func hold(_ action: (@Sendable () async throws -> Void)?) {
    state.withLockUnchecked { $0.hold = action }
  }

  /// Makes every later call answer `key`, whatever it was asked; nil answers a hash again.
  func answer(_ key: [UInt8]?) {
    state.withLockUnchecked { $0.answer = key }
  }

  func derive(secret: SecretBytes, salt: [UInt8], params: Argon2Params) async throws -> SecretBytes
  {
    let plain = secret.withUnsafeBytes { Array($0) }
    let (failure, hold, answer) = state.withLockUnchecked { state in
      state.calls.append(Call(secret: plain, salt: salt, params: params))
      state.secrets.append(secret)
      return (state.failure, state.hold, state.answer)
    }
    try await hold?()
    if let failure { throw failure }
    var input = plain + salt
    for value in [params.memoryKib, params.iterations, params.parallelism] {
      input += withUnsafeBytes(of: UInt32(value).bigEndian) { Array($0) }
    }
    let output = SecretBytes(copying: answer ?? Array(SHA256.hash(data: input)))
    state.withLockUnchecked { $0.outputs.append(output) }
    return output
  }
}

/// A `KeyVault` over a temporary directory, an `InMemoryPinMacKey` and a `FakeArgon2Kdf`: the port
/// of nyx-android's `KeyVaultTestKit`.
final class KeyVaultFixture: @unchecked Sendable {
  static let pin = "123456"

  let folder = TemporaryFolder("NyxKeyVaultTests")
  let macKey: InMemoryPinMacKey
  let argon2 = FakeArgon2Kdf()
  let keyGate = KeyGate(log: RecordingLogSink().log(.keys))
  let sink = RecordingLogSink()
  let files: FileManager
  /// One sync of a directory the vault asked for, with whether the rename had happened by then.
  struct DirectorySync: Equatable, Sendable {
    let directory: URL
    let renamed: Bool
  }

  private let syncs = OSAllocatedUnfairLock(initialState: [DirectorySync]())
  private let biometricErases = OSAllocatedUnfairLock(initialState: 0)

  /// How many times the vault erased the biometric Keychain item.
  var biometricEraseCount: Int { biometricErases.withLock { $0 } }
  private(set) lazy var vault: KeyVault = makeVault(macKey: macKey)

  /// The directory syncs the vault asked for, oldest first.
  var directorySyncs: [DirectorySync] { syncs.withLock { $0 } }

  /// The vault's directory and the stores a create without keys deletes.
  var directory: URL { folder.url.appending(path: "vault", directoryHint: .isDirectory) }
  var vaultFile: URL { directory.appending(path: KeyVault.fileName, directoryHint: .notDirectory) }
  var tempFile: URL {
    directory.appending(path: KeyVault.fileName + ".tmp", directoryHint: .notDirectory)
  }
  var databaseFile: URL {
    folder.url.appending(path: "db", directoryHint: .isDirectory)
      .appending(path: "nyx_encrypted.db", directoryHint: .notDirectory)
  }
  var naviaFile: URL {
    folder.url.appending(path: "navia", directoryHint: .isDirectory)
      .appending(path: "navia.db", directoryHint: .notDirectory)
  }

  init(macKey: InMemoryPinMacKey = InMemoryPinMacKey(), files: FileManager = .default) {
    self.macKey = macKey
    self.files = files
  }

  /// A second vault over the same directory, as a new process makes, with its own gate.
  func makeVault(
    macKey: (any PinMacKey)? = nil, keyGate: KeyGate? = nil,
    onCreated: @escaping @Sendable () -> Void = {}
  ) -> KeyVault {
    let stores = [databaseFile, naviaFile]
    let syncs = syncs
    let vaultFile = vaultFile
    let tempFile = tempFile
    let biometricErases = biometricErases
    return KeyVault(
      directory: directory,
      strayStores: { stores },
      pinKek: PinKek(argon2: argon2, macKey: macKey ?? self.macKey),
      keyGate: keyGate ?? self.keyGate,
      eraseBiometricKey: { biometricErases.withLock { $0 += 1 } },
      files: files,
      syncDirectory: { url in
        let renamed =
          FileManager.default.fileExists(atPath: vaultFile.path(percentEncoded: false))
          && !FileManager.default.fileExists(atPath: tempFile.path(percentEncoded: false))
        syncs.withLock { $0.append(DirectorySync(directory: url, renamed: renamed)) }
      },
      onCreated: onCreated,
      log: sink.log(.keys))
  }

  /// The vault file's bytes.
  func bytes() throws -> [UInt8] {
    Array(try Data(contentsOf: vaultFile))
  }

  /// Replaces the vault file's bytes, leaving the vault as a power cut or a tool would.
  func replace(_ bytes: [UInt8]) throws {
    try Data(bytes).write(to: vaultFile)
  }

  /// The decoded vault file.
  func decoded() throws -> VaultFile {
    try KeyVaultFile.decode(bytes())
  }

  /// Puts a file in `url`, with its directory.
  func touch(_ url: URL) throws {
    try files.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("stale".utf8).write(to: url)
  }

  /// The keys the gate holds, as 64 bytes.
  func gateKeys() throws -> [UInt8] {
    let snapshot = try keyGate.snapshot()
    defer { snapshot.zero() }
    let block = snapshot.toBlock()
    defer { block.wipe() }
    return block.withUnsafeBytes { Array($0) }
  }

}
