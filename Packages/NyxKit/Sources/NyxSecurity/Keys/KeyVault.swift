import CryptoKit
import Darwin
import Foundation
import NyxDomain
import NyxFoundation
import os

/// Why a vault operation failed, apart from what the file system and CryptoKit throw.
enum VaultError: Error, Sendable, Hashable {
  /// The vault could not be checked or opened: no file, an unreadable file, a lost KEK PIN key.
  case unverifiable

  /// There is no vault file to change.
  case noVault

  /// The KEK's PIN key could not be had when a vault was made.
  case macKeyUnavailable

  /// The attempt of a PIN change could not be written, so the vault was not asked.
  case attemptNotRecorded

  /// The temporary file of a write could not be created.
  case cannotCreateFile

  /// A system call of a write failed with `errno`.
  case system(call: String, errno: Int32)
}

/// The key vault: `Application Support/vault/nyx_keyvault.bin`, which holds the SQLCipher
/// passphrase and the Navia seed (32 bytes each) wrapped under the PIN's KEK (`PinKek`). The layout
/// is `KeyVaultFile`'s: nyx-android's `data/crypto/KeyVault.kt` without its biometric block, whose
/// part the biometric Keychain item plays (`BiometricVaultImpl`); the vault keeps only the flag
/// that says the item is in use.
///
/// The vault has a third slot, the duress PIN's, that is always there. One PIN check derives both
/// KEKs from one Argon2 run and one MAC and always tries both blocks, so the work is the same
/// whatever is typed and whether or not a duress PIN is set. A PIN that opens the duress block
/// destroys the vault under the same lock (`Unlock.duress`) before anything else can run.
///
/// The vault is also the PIN's verifier: a PIN is right when its KEK opens the PIN block, which the
/// AES-GCM tag tells. `SecurityRepositoryImpl` wraps the attempt counter and the lockout around
/// `unlockWithPin(_:)`. A successful unlock `KeyGate.load(_:)`s the keys; whoever called it
/// decides when to `KeyGate.open()`. The gate wipes the keys at the session close.
///
/// There is one instance per process, and one `AsyncLock` serialises every read-modify-write of
/// the file. Every write is a temporary file with the protection `complete`, a full sync
/// (`F_FULLFSYNC`), an atomic `rename` and a sync of the directory, so a process killed in the
/// middle leaves the old vault or the new one, never a torn one. The directory and the file are
/// excluded from backups: a restored vault without its PIN key would trap the user on the login
/// screen. Argon2, the Keychain, the Secure Enclave and the file work run off the main actor.
///
/// Every secret made here, the KEK, the 64-byte key block and each copy, is wiped before the
/// call returns or throws; logs carry type names only. CryptoKit takes the KEK into a
/// `SymmetricKey` and hands the opened block back as a `Data`, which no wipe reaches.
public final class KeyVault: PinProtector, HiddenCodeTagger {
  /// What an unlock found.
  public enum Unlock: Sendable, Hashable {
    /// The keys are in the `KeyGate`, loaded and not yet open.
    case opened

    /// The PIN is wrong: the PIN block's authentication tag does not match. Counts as a failed
    /// attempt, and nothing else does.
    case mismatch

    /// The vault could not be checked: an unreadable file, a lost or failing PIN key. Says nothing
    /// about the PIN.
    case unverifiable

    /// The PIN is the duress PIN. The vault is already destroyed (the KEK PIN key, the biometric
    /// item and the file) and the gate holds nothing; the caller erases the rest of the phone.
    case duress
  }

  /// What `rewrapPin(currentPin:newPin:)` did.
  public enum Rewrap: Sendable, Hashable {
    /// The PIN is changed. `duressCleared` is true when a duress PIN was set and is now gone.
    case done(duressCleared: Bool)

    case wrongPin

    /// The current PIN was the duress PIN: the vault is destroyed and nothing was changed.
    case duress
  }

  /// What `setDuressPin(currentPin:duressPin:)` and `clearDuressPin(currentPin:)` did.
  public enum DuressChange: Sendable, Hashable {
    case done
    case wrongPin

    /// The current PIN was the duress PIN: the vault is destroyed and nothing was changed.
    case duress

    /// The new duress PIN opens the PIN block, so it is the PIN itself.
    case sameAsPin

    /// The new duress PIN is not a PIN `PinPolicy` accepts.
    case invalidPin
  }

  public static let fileName = "nyx_keyvault.bin"

  /// The directory the vault lives in, in the app's Application Support directory.
  public static let directoryName = "vault"

  /// The stored PIN record once the vault is the PIN's verifier.
  public static let recordMarker = "v3:vault"

  /// The file protection of the vault's directory and file: with `complete` nothing opens the file
  /// while the device is locked, and no unlock or lock-screen use needs it then.
  static let fileProtection = FileProtectionType.complete

  /// The suffixes of the files of a database: the file, its write-ahead log and shared memory, and
  /// the rollback journal.
  static let sidecars = ["", "-wal", "-shm", "-journal"]

  /// The vault's directory in the app's Application Support directory.
  public static var defaultDirectory: URL {
    URL.applicationSupportDirectory.appending(path: directoryName, directoryHint: .isDirectory)
  }

  /// The files of the stores no vault can open, which a `create` without keys deletes: the
  /// database in `db/` and Navia's store in `navia/`.
  public static var defaultStrayStores: [URL] {
    let support = URL.applicationSupportDirectory
    return [("db", "nyx_encrypted.db"), ("navia", "navia.db")].flatMap { directory, name in
      let base = support.appending(path: directory, directoryHint: .isDirectory)
        .appending(path: name, directoryHint: .notDirectory)
      return sidecars.map { URL(fileURLWithPath: base.path(percentEncoded: false) + $0) }
    }
  }

  private let directory: URL
  private let strayStores: @Sendable () -> [URL]
  private let pinKek: PinKek
  private let keyGate: KeyGate
  private let eraseBiometricKey: @Sendable () throws -> Void
  // FileManager's methods are safe to call from any thread; Foundation does not mark it Sendable
  nonisolated(unsafe) private let files: FileManager
  private let syncDirectory: @Sendable (URL) -> Void
  private let onCreated: @Sendable () -> Void
  private let log: NyxLog

  /// Serialises every read-modify-write of the file.
  private let fileLock = AsyncLock()

  /// The header's flags as of the last read or write of the file, nil when there was no vault. The
  /// file has the protection `complete`, so a lock that runs while the device is locked cannot read
  /// it; the login still has to offer the biometric prompt, and answers from this. Flags only: no key and nothing a PIN guards.
  private let knownFlags = OSAllocatedUnfairLock<UInt8?>(initialState: nil)

  /// The vault in `directory`, with the KEK derived through `argon2` and `macKey`.
  init(
    directory: URL,
    strayStores: @escaping @Sendable () -> [URL],
    pinKek: PinKek,
    keyGate: KeyGate,
    eraseBiometricKey: @escaping @Sendable () throws -> Void = {},
    files: FileManager = .default,
    syncDirectory: @escaping @Sendable (URL) -> Void = { KeyVault.fsyncDirectory($0) },
    onCreated: @escaping @Sendable () -> Void = {},
    log: NyxLog = NyxLog(.keys)
  ) {
    self.directory = directory
    self.strayStores = strayStores
    self.pinKek = pinKek
    self.keyGate = keyGate
    self.eraseBiometricKey = eraseBiometricKey
    self.files = files
    self.syncDirectory = syncDirectory
    self.onCreated = onCreated
    self.log = log
  }

  /// The app's vault: in `defaultDirectory`, with the KEK derived through `argon2` and the PIN key
  /// and the biometric item in the Keychain's access group `accessGroup`.
  ///
  /// `onCreated` runs each time a vault is written for a new PIN, an onboarding or a restore, and
  /// not at a later change of the PIN: the app resets the presence check there, so what an account
  /// before this one left behind can never erase it.
  public convenience init(
    argon2: any Argon2Kdf, keyGate: KeyGate, accessGroup: String,
    onCreated: @escaping @Sendable () -> Void = {}
  ) {
    self.init(
      directory: Self.defaultDirectory,
      strayStores: { Self.defaultStrayStores },
      pinKek: PinKek(argon2: argon2, macKey: SecureEnclavePinKey(accessGroup: accessGroup)),
      keyGate: keyGate,
      eraseBiometricKey: { try KeychainBiometricKeyStore(accessGroup: accessGroup).delete() },
      onCreated: onCreated)
  }

  var vaultURL: URL { directory.appending(path: Self.fileName, directoryHint: .notDirectory) }

  private var tempURL: URL {
    directory.appending(path: Self.fileName + ".tmp", directoryHint: .notDirectory)
  }

  // MARK: - State

  @concurrent
  public func hasVault() async -> Bool {
    var isDirectory: ObjCBool = false
    return files.fileExists(atPath: vaultURL.path(percentEncoded: false), isDirectory: &isDirectory)
      && !isDirectory.boolValue
  }

  /// Whether the vault carries the biometric flag. False when there is no vault. While the file
  /// cannot be read (the device is locked) the answer is the one of the last read.
  @concurrent
  func hasBiometricFlag() async -> Bool {
    guard let flags = await headerFlags() else { return false }
    return VaultHeader.hasBiometricFlag(flags)
  }

  @concurrent
  public func hasCommittedVault() async throws -> Bool {
    try await fileLock.withLock { try decoded()?.header.isCommitted == true }
  }

  /// The header's flags from the file, or the last known ones when the file cannot be read; nil
  /// when there is no vault, or it was never read and cannot be now.
  private func headerFlags() async -> UInt8? {
    try? await fileLock.withLock {
      do {
        return try readStrict()?.header.flags
      } catch {
        log.security("Vault unreadable: \(errorTypeName(error))")
        return knownFlags.withLock { $0 }
      }
    }
  }

  // MARK: - Unlock

  /// Opens the vault with `pin` and loads the keys into the `KeyGate`; the caller decides when to
  /// open it.
  ///
  /// - Throws: `CancellationError` when the task is cancelled while it waits for another vault
  ///   operation or while the key is derived.
  @concurrent
  public func unlockWithPin(_ pin: String) async throws -> Unlock {
    try await fileLock.withLock { try await unlockLocked(pin) }
  }

  private func unlockLocked(_ pin: String) async throws -> Unlock {
    guard let file = readOrNull() else { return .unverifiable }
    let started = ContinuousClock.now
    // A check inside an open session (a PIN step-up) only verifies: the keys are held already, and
    // a lock that lands while the key is derived must not get them back
    let sessionWasOpen = keyGate.isOpen
    let keks: VaultKeks?
    do {
      keks = try await pinKek.derive(pin: pin, header: file.header, createKey: false)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // A Keychain or Secure Enclave that cannot be used (a key needing an unlocked device, a
      // daemon that fails) says nothing about the PIN: never a mismatch
      log.security("Vault KEK could not be derived: \(errorTypeName(error))")
      return .unverifiable
    }
    guard let keks else {
      log.security("KEK PIN key missing; the vault cannot be checked")
      return .unverifiable
    }
    defer { keks.wipe() }

    // Both blocks are always opened, one after the other, with no return in between: what the PIN
    // is cannot show in the time this takes, nor in whether a duress PIN is set
    var pinFailure: (any Error)?
    var block: SecretBytes?
    do {
      block = try Self.open(
        kek: keks.pin, nonce: file.pinNonce, aad: file.header.aad, sealed: file.pinCiphertext)
    } catch CryptoKitError.authenticationFailure {
      block = nil
    } catch {
      pinFailure = error
    }
    var duressBlock: SecretBytes?
    do {
      duressBlock = try Self.open(
        kek: keks.duress, nonce: file.duressNonce, aad: KeyVaultFile.duressAad(file.header),
        sealed: file.duressCiphertext)
    } catch {
      // Not a block that opens, whatever the reason
      duressBlock = nil
    }
    defer {
      block?.wipe()
      duressBlock?.wipe()
    }

    if let block {
      do {
        let keys = try UnwrappedKeys.fromBlock(block)
        if sessionWasOpen { keys.zero() } else { keyGate.load(keys) }
      } catch {
        log.security("Vault PIN block holds the wrong keys: \(errorTypeName(error))")
        return .unverifiable
      }
      log.debug("Vault opened with the PIN in \(Self.milliseconds(since: started)) ms")
      return .opened
    }
    if let pinFailure {
      log.security("Vault PIN block could not be opened: \(errorTypeName(pinFailure))")
      return .unverifiable
    }
    if duressBlock != nil {
      // No log line: nothing says this happened
      destroyLocked()
      return .duress
    }
    log.debug("Vault PIN did not match")
    return .mismatch
  }

  /// Closes the key gate: an unlock that the presence check refuses holds no key.
  func closeGate() { keyGate.close() }

  /// The crypto-erase of the presence check, which needs no PIN and no unlock: the same steps as a
  /// duress unlock. On a locked phone the vault file can be unlinked though not overwritten, and
  /// unlinking is the erase; a Keychain item that a locked phone refuses to delete is finished by
  /// the next launch, which finds the presence state still there. Logs nothing.
  public func destroy() async {
    try? await fileLock.withLock { destroyLocked() }
  }

  /// The crypto-erase of a duress unlock, under `fileLock`: the KEK PIN key (no KEK can be derived
  /// again, so a copy of the vault is worthless), the biometric item, then the vault file
  /// overwritten and deleted. Every step is tried whatever the one before did, none logs, and
  /// nothing is thrown.
  private func destroyLocked() {
    try? pinKek.destroyKey()
    try? eraseBiometricKey()
    overwriteWithRandom(vaultURL)
    overwriteWithRandom(tempURL)
    try? files.removeItem(at: vaultURL)
    try? files.removeItem(at: tempURL)
    syncDirectory(directory)
    knownFlags.withLock { $0 = nil }
  }

  /// Replaces the bytes of the file at `url`, when there is one, with random bytes of the same
  /// length and syncs them.
  private func overwriteWithRandom(_ url: URL) {
    let path = url.path(percentEncoded: false)
    guard let size = (try? files.attributesOfItem(atPath: path))?[.size] as? Int, size > 0,
      let bytes = try? SecureRandom.bytes(count: size),
      let handle = try? FileHandle(forWritingTo: url)
    else { return }
    defer { try? handle.close() }
    try? handle.write(contentsOf: Data(bytes))
    try? handle.synchronize()
    _ = fcntl(handle.fileDescriptor, F_FULLFSYNC)
  }

  // MARK: - Create, re-wrap, flags

  /// Makes the vault for a new PIN, from PIN setup, and opens the gate with its keys. When the
  /// gate already holds keys (the user went back to the PIN step) those same keys are wrapped
  /// again, and the biometric flag stays; otherwise 64 random bytes are drawn, and the database
  /// and the Navia store are deleted if present, because no vault can open them (an onboarding that
  /// never finished).
  ///
  /// - Throws: `PinProtectorError.committedVault` when a vault that finished setup is there; the
  ///   Keychain, the file system or the random source when they fail; nothing is opened then.
  @concurrent
  public func create(pin: String) async throws {
    try await fileLock.withLock {
      var keys: UnwrappedKeys?
      var handedToGate = false
      let reuse = keyGate.holdsKeys
      defer { if !handedToGate { keys?.zero() } }

      let existing = try readStrict()
      if existing?.header.isCommitted == true { throw PinProtectorError.committedVault }
      // A new vault gets a new KEK key: one left from an erased install may not restore at all
      if existing == nil { try? pinKek.destroyKey() }
      if reuse {
        keys = try keyGate.snapshot()
      } else {
        keys = try Self.randomKeys()
        deleteStrayStores()
      }
      guard let keys else { return }
      // The same keys keep the biometric Keychain item they already have, and its flag
      let flags = reuse ? (existing?.header.flags ?? 0) & VaultHeader.flagBiometric : 0
      let started = ContinuousClock.now
      try await write(wrapPin(pin: pin, flags: flags, keys: keys))
      onCreated()
      let params = PinKek.defaultParams
      log.debug(
        "Vault created: \(reuse ? "held" : "new") data keys wrapped under the PIN with Argon2id "
          + "m=\(params.memoryKib) KiB t=\(params.iterations) p=\(params.parallelism) "
          + "in \(Self.milliseconds(since: started)) ms; biometric flag kept: \(flags != 0)")
      if !reuse {
        keyGate.load(keys)
        handedToGate = true
      }
      try keyGate.open()
    }
  }

  @concurrent
  public func protect(pin: String) async throws -> String {
    try await create(pin: pin)
    return Self.recordMarker
  }

  /// Marks the vault as one that finished setup. Does nothing when there is none, or it is marked
  /// already.
  @concurrent
  public func commit() async throws {
    try await fileLock.withLock {
      guard var file = try readStrict(), !file.header.isCommitted else { return }
      file.header = file.header.with(flags: file.header.flags | VaultHeader.flagCommitted)
      try write(file)
      log.debug("Vault committed")
    }
  }

  /// Sets or clears the biometric flag, which says the biometric Keychain item holds the keys.
  /// Needs no PIN.
  ///
  /// - Throws: `VaultError.noVault` when there is no vault to set it on; the file system when the
  ///   write fails, and the vault is left as it is.
  @concurrent
  func setBiometricFlag(_ on: Bool) async throws {
    try await fileLock.withLock {
      guard var file = try readStrict() else {
        if on { throw VaultError.noVault }
        return
      }
      let flags =
        on
        ? file.header.flags | VaultHeader.flagBiometric
        : file.header.flags & ~VaultHeader.flagBiometric
      guard flags != file.header.flags else { return }
      file.header = file.header.with(flags: flags)
      try write(file)
    }
  }

  /// Wraps the same keys again under `newPin`, with a fresh salt and nonce; the flags carry over. The duress slot is not carried over: it is bound to the
  /// salt, so the new file gets a fresh random slot and mark, and a duress PIN that was set is gone
  /// (`Rewrap.done(duressCleared:)`). The gate is left as it is: it holds the keys the unlock of
  /// `currentPin` loaded, and the session goes on with them.
  ///
  /// - Throws: `VaultError.unverifiable` when the vault cannot be checked; what writing throws;
  ///   the vault is left as it is. `CancellationError` when the task is cancelled.
  @concurrent
  public func rewrapPin(currentPin: String, newPin: String) async throws -> Rewrap {
    try await fileLock.withLock {
      switch try await unlockLocked(currentPin) {
      case .mismatch: return .wrongPin
      case .duress: return .duress
      case .unverifiable: throw VaultError.unverifiable
      case .opened: break
      }
      guard let current = readOrNull() else { throw VaultError.unverifiable }
      let keys = try keyGate.snapshot()
      defer { keys.zero() }
      let duressWasSet = markMatches(current, keys)
      try await write(wrapPin(pin: newPin, flags: current.header.flags, keys: keys))
      log.debug("Vault re-wrapped under the new PIN with a fresh salt")
      return .done(duressCleared: duressWasSet)
    }
  }

  /// True when a duress PIN is set. Readable only with the data keys: the answer is the vault's
  /// mark recomputed under them, so it is false when the `KeyGate` holds none, and nothing on disk
  /// says it. Needs no PIN, but the caller asks it only after a PIN step-up.
  @concurrent
  public func duressPinSet() async -> Bool {
    (try? await fileLock.withLock {
      guard keyGate.holdsKeys, let file = readOrNull(), let keys = try? keyGate.snapshot()
      else { return false }
      defer { keys.zero() }
      return markMatches(file, keys)
    }) ?? false
  }

  /// Sets the duress PIN to `duressPin`, after checking `currentPin` against the vault; the duress
  /// PIN replaces the one set before. The check is the one every PIN gets (`unlockLocked`), so a
  /// duress PIN typed as `currentPin` destroys the vault.
  ///
  /// The duress PIN must be a PIN `PinPolicy` accepts, and must not be the PIN: it is derived like
  /// any PIN and refused when its KEK opens the PIN block.
  ///
  /// - Throws: `VaultError.unverifiable` when the vault cannot be checked; what writing throws;
  ///   the vault is left as it is. `CancellationError` when the task is cancelled.
  @concurrent
  public func setDuressPin(currentPin: String, duressPin: String) async throws -> DuressChange {
    try await fileLock.withLock {
      switch try await unlockLocked(currentPin) {
      case .mismatch: return .wrongPin
      case .duress: return .duress
      case .unverifiable: throw VaultError.unverifiable
      case .opened: break
      }
      guard let current = readOrNull() else { throw VaultError.unverifiable }
      guard PinPolicy.isValid(duressPin) else { return .invalidPin }
      guard
        let keks = try await pinKek.derive(pin: duressPin, header: current.header, createKey: false)
      else { throw VaultError.macKeyUnavailable }
      defer { keks.wipe() }
      do {
        try Self.open(
          kek: keks.pin, nonce: current.pinNonce, aad: current.header.aad,
          sealed: current.pinCiphertext
        ).wipe()
        return .sameAsPin
      } catch CryptoKitError.authenticationFailure {
        // Not the PIN: a duress PIN
      }
      let keys = try keyGate.snapshot()
      defer { keys.zero() }
      let filler = try SecureRandom.secret(count: UnwrappedKeys.blockBytes)
      defer { filler.wipe() }
      let nonce = try SecureRandom.bytes(count: KeyVaultFile.nonceBytes)
      let sealed = try Self.seal(
        kek: keks.duress, nonce: nonce, aad: KeyVaultFile.duressAad(current.header), block: filler)
      try write(
        current.withDuress(
          nonce: nonce, ciphertext: sealed,
          mark: Self.markOf(keys, nonce: nonce, ciphertext: sealed)))
      return .done
    }
  }

  /// Turns the duress PIN off after checking `currentPin`: the slot and its mark become fresh
  /// random bytes. A duress PIN typed as `currentPin` destroys the vault, as in
  /// `setDuressPin(currentPin:duressPin:)`.
  ///
  /// - Throws: `VaultError.unverifiable` when the vault cannot be checked; what writing throws;
  ///   the vault is left as it is. `CancellationError` when the task is cancelled.
  @concurrent
  public func clearDuressPin(currentPin: String) async throws -> DuressChange {
    try await fileLock.withLock {
      switch try await unlockLocked(currentPin) {
      case .mismatch: return .wrongPin
      case .duress: return .duress
      case .unverifiable: throw VaultError.unverifiable
      case .opened: break
      }
      guard let current = readOrNull() else { throw VaultError.unverifiable }
      try write(
        current.withDuress(
          nonce: try SecureRandom.bytes(count: KeyVaultFile.nonceBytes),
          ciphertext: try SecureRandom.bytes(count: KeyVaultFile.ciphertextBytes),
          mark: try SecureRandom.bytes(count: KeyVaultFile.markBytes)))
      return .done
    }
  }

  // MARK: - File and cipher plumbing

  /// The decoded vault, or nil when there is none or it is unreadable.
  private func readOrNull() -> VaultFile? {
    do {
      return try readStrict()
    } catch {
      log.security("Vault unreadable: \(errorTypeName(error))")
      return nil
    }
  }

  /// The decoded vault, nil when there is none or it is of another format. A file that cannot be
  /// read for another reason throws, so a transient failure (the device is locked) is never taken
  /// for a missing or foreign vault.
  private func readStrict() throws -> VaultFile? {
    do {
      return try decoded()
    } catch let error as VaultFormatError {
      log.security("Vault unreadable: \(errorTypeName(error))")
      knownFlags.withLock { $0 = nil }
      return nil
    }
  }

  /// The decoded vault, nil when there is none.
  ///
  /// - Throws: `VaultFormatError` for a file of another format, and what reading it throws.
  private func decoded() throws -> VaultFile? {
    var isDirectory: ObjCBool = false
    guard files.fileExists(atPath: vaultURL.path(percentEncoded: false), isDirectory: &isDirectory),
      !isDirectory.boolValue
    else {
      knownFlags.withLock { $0 = nil }
      return nil
    }
    let file = try KeyVaultFile.decode(Array(Data(contentsOf: vaultURL)))
    knownFlags.withLock { $0 = file.header.flags }
    return file
  }

  /// Temporary file, full sync, atomic rename, sync of the directory: the old vault or the new
  /// one, never a torn one.
  private func write(_ file: VaultFile) throws {
    let bytes = Data(KeyVaultFile.encode(file))
    try files.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.protectionKey: Self.fileProtection])
    try files.setAttributes(
      [.protectionKey: Self.fileProtection], ofItemAtPath: directory.path(percentEncoded: false))
    try directory.excludeFromBackup()

    let temp = tempURL
    let tempPath = temp.path(percentEncoded: false)
    guard
      files.createFile(
        atPath: tempPath, contents: bytes, attributes: [.protectionKey: Self.fileProtection])
    else { throw VaultError.cannotCreateFile }
    do {
      try temp.excludeFromBackup()
      try Self.fullSync(path: tempPath)
      guard rename(tempPath, vaultURL.path(percentEncoded: false)) == 0 else {
        throw VaultError.system(call: "rename", errno: errno)
      }
    } catch {
      try? files.removeItem(atPath: tempPath)
      throw error
    }
    // The rename is a change to the directory, which reaches the disk only when the directory is
    // synced; without it a power cut can bring the old vault back
    syncDirectory(directory)
    knownFlags.withLock { $0 = file.header.flags }
  }

  /// The PIN block of `keys` under `pin`, with a fresh salt and nonce and the cost of
  /// `PinKek.defaultParams`. The duress slot is random: a new PIN block has no duress PIN, whatever
  /// the file had.
  /// Whole milliseconds since `start`, for the debug lines.
  private static func milliseconds(since start: ContinuousClock.Instant) -> Int64 {
    let elapsed = ContinuousClock.now - start
    return elapsed.components.seconds * 1000 + elapsed.components.attoseconds
      / 1_000_000_000_000_000
  }

  private func wrapPin(pin: String, flags: UInt8, keys: UnwrappedKeys) async throws -> VaultFile {
    let params = PinKek.defaultParams
    let header = VaultHeader(
      flags: flags, memoryKib: UInt32(params.memoryKib), iterations: UInt8(params.iterations),
      parallelism: UInt8(params.parallelism),
      pinSalt: try SecureRandom.bytes(count: VaultHeader.saltBytes))
    guard let keks = try await pinKek.derive(pin: pin, header: header, createKey: true) else {
      throw VaultError.macKeyUnavailable
    }
    defer { keks.wipe() }
    let block = keys.toBlock()
    defer { block.wipe() }
    let nonce = try SecureRandom.bytes(count: KeyVaultFile.nonceBytes)
    let sealed = try Self.seal(kek: keks.pin, nonce: nonce, aad: header.aad, block: block)
    return VaultFile(
      header: header, pinNonce: nonce, pinCiphertext: sealed,
      duressNonce: try SecureRandom.bytes(count: KeyVaultFile.nonceBytes),
      duressCiphertext: try SecureRandom.bytes(count: KeyVaultFile.ciphertextBytes),
      duressMark: try SecureRandom.bytes(count: KeyVaultFile.markBytes))
  }

  /// True when `file`'s duress mark is the one `keys` make for its duress slot: a duress PIN is
  /// set.
  private func markMatches(_ file: VaultFile, _ keys: UnwrappedKeys) -> Bool {
    let expected = Self.markOf(keys, nonce: file.duressNonce, ciphertext: file.duressCiphertext)
    guard expected.count == file.duressMark.count else { return false }
    // Compared over every byte, so where it differs does not show in the time
    var difference: UInt8 = 0
    for (left, right) in zip(expected, file.duressMark) { difference |= left ^ right }
    return difference == 0
  }

  /// The HKDF's `info` of the key the duress mark is made under.
  static let markInfo = Array("nyx-duress-mark-v1".utf8)

  /// The HKDF's `info` of the key the secret code's tag is made under.
  static let hiddenCodeInfo = Array("nyx-hidden-code-v1".utf8)

  /// `HMAC-SHA256(HKDF-SHA256(keys, info "nyx-duress-mark-v1"), nonce || ciphertext)`: the mark of
  /// a duress slot.
  static func markOf(_ keys: UnwrappedKeys, nonce: [UInt8], ciphertext: [UInt8]) -> [UInt8] {
    hmacUnderKeys(keys, info: markInfo, data: nonce + ciphertext)
  }

  /// `HMAC-SHA256(HKDF-SHA256(data keys, info "nyx-hidden-code-v1"), salt || code)`: the tag of the
  /// secret code that reveals the hidden chats, or nil while the `KeyGate` holds no keys (a locked
  /// app, or the keys a duress unlock destroyed). The tag can be neither made nor tested without
  /// the data keys.
  ///
  /// Reads no file and takes no lock: the vault file is not part of the code, so a call neither
  /// waits for a write of it nor leaves a trace in it. Logs nothing. The caller compares the tag in
  /// constant time and wipes it.
  public func hiddenCodeTag(salt: [UInt8], code: [UInt8]) -> [UInt8]? {
    guard let keys = try? keyGate.snapshot() else { return nil }
    defer { keys.zero() }
    return Self.hmacUnderKeys(keys, info: Self.hiddenCodeInfo, data: salt + code)
  }

  /// `HMAC-SHA256(HKDF-SHA256(keys, info), data)`, the key block and the derived key made here and
  /// wiped as far as CryptoKit lets them be.
  private static func hmacUnderKeys(_ keys: UnwrappedKeys, info: [UInt8], data: [UInt8])
    -> [UInt8]
  {
    let block = keys.toBlock()
    defer { block.wipe() }
    let derived = block.withUnsafeBytes { block in
      HKDF<SHA256>.deriveKey(
        inputKeyMaterial: SymmetricKey(data: block), salt: Data(), info: info,
        outputByteCount: 32)
    }
    return Array(HMAC<SHA256>.authenticationCode(for: data, using: derived))
  }

  private func deleteStrayStores() {
    for url in strayStores() {
      let path = url.path(percentEncoded: false)
      guard files.fileExists(atPath: path) else { continue }
      do {
        try files.removeItem(atPath: path)
      } catch {
        log.security("A leftover store could not be deleted")
      }
    }
  }

  private static func randomKeys() throws -> UnwrappedKeys {
    try UnwrappedKeys(
      dbPassphrase: SecureRandom.secret(count: UnwrappedKeys.keyBytes),
      naviaSeed: SecureRandom.secret(count: UnwrappedKeys.keyBytes))
  }

  /// The PIN block of `block` as AES-256-GCM: the ciphertext and the 16-byte tag, 80 bytes.
  static func seal(kek: SecretBytes, nonce: [UInt8], aad: [UInt8], block: SecretBytes) throws
    -> [UInt8]
  {
    let key = kek.withUnsafeBytes { SymmetricKey(data: $0) }
    let box = try block.withUnsafeBytes {
      try AES.GCM.seal($0, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
    }
    return Array(box.ciphertext) + Array(box.tag)
  }

  /// The 64 bytes a sealed block holds, as a buffer the caller wipes.
  ///
  /// - Throws: `CryptoKitError.authenticationFailure` when `kek` is not the key the block was
  ///   sealed under, or the header or the block was changed; otherwise another CryptoKit error.
  static func open(kek: SecretBytes, nonce: [UInt8], aad: [UInt8], sealed: [UInt8]) throws
    -> SecretBytes
  {
    let key = kek.withUnsafeBytes { SymmetricKey(data: $0) }
    let tagStart = sealed.count - 16
    let box = try AES.GCM.SealedBox(
      nonce: AES.GCM.Nonce(data: nonce),
      ciphertext: sealed[..<tagStart], tag: sealed[tagStart...])
    var plain = try AES.GCM.open(box, using: key, authenticating: aad)
    defer { plain.resetBytes(in: plain.startIndex..<plain.endIndex) }
    return SecretBytes(copying: plain)
  }

  /// Flushes `path` to the disk itself, past the drive's cache (`F_FULLFSYNC`).
  private static func fullSync(path: String) throws {
    let descriptor = Darwin.open(path, O_RDONLY)
    guard descriptor >= 0 else { throw VaultError.system(call: "open", errno: errno) }
    defer { close(descriptor) }
    guard fcntl(descriptor, F_FULLFSYNC) != -1 else {
      throw VaultError.system(call: "fcntl", errno: errno)
    }
  }

  /// Syncs a directory so a rename in it survives a power cut: opens it read-only and syncs the
  /// descriptor. A failure is logged and left alone, since the file itself is already synced and
  /// the rename is atomic.
  static func fsyncDirectory(_ directory: URL) {
    let descriptor = Darwin.open(directory.path(percentEncoded: false), O_RDONLY)
    guard descriptor >= 0 else {
      NyxLog(.keys).security("Vault directory not synced: errno \(errno)")
      return
    }
    defer { close(descriptor) }
    if fcntl(descriptor, F_FULLFSYNC) == -1 && fsync(descriptor) != 0 {
      NyxLog(.keys).security("Vault directory not synced: errno \(errno)")
    }
  }
}

extension KeyVault: VaultDestroyer {}
