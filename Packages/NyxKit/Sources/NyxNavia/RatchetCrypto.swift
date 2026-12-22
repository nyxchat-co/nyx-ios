import CryptoKit
import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation

/// Why a `RatchetCrypto` call failed: the variants of Navia's `RatchetError` the app tells apart
/// (`navia-ratchet/README.md`, "Errors").
public enum RatchetFailure: String, Sendable, Hashable, CaseIterable {
  /// The message key was used before, or was discarded. Not proof against the session.
  case duplicate = "DUPLICATE"
  /// More than 2000 messages ahead of the session's chain. Not proof against the session.
  case gap = "GAP"
  /// The MAC does not verify. Not proof against the session.
  case badMac = "BAD_MAC"
  /// A pre-key message names a one-time key the account does not hold; also what a replay gives.
  case missingOneTimeKey = "MISSING_ONE_TIME_KEY"
  /// The identity key of a pre-key message differs from the pinned one.
  case mismatchedIdentityKey = "MISMATCHED_IDENTITY_KEY"
  /// A low-order point. Deterministic: drop the input.
  case nonContributoryKey = "NON_CONTRIBUTORY_KEY"
  /// Not what its type says: a bad envelope, an undecodable message or bad padding. Deterministic.
  case malformed = "MALFORMED"
  /// A blob does not open under the pickle key: a local fault, not the peer's.
  case badPickle = "BAD_PICKLE"
  /// Something that should not happen, or a key argument of the wrong length.
  case internalFault = "INTERNAL"
}

/// A failed `RatchetCrypto` call. Written by its failure name only (`NameOnlyError`): never key
/// material or content.
public struct RatchetCryptoError: Error, Sendable, Hashable, NameOnlyError,
  CustomStringConvertible
{
  public let failure: RatchetFailure

  public init(_ failure: RatchetFailure) {
    self.failure = failure
  }

  /// Whether the engine refused the peer's bundle itself: the same bundle is refused again, so a
  /// caller drops it and does not retry.
  public var refusesBundle: Bool { failure == .malformed || failure == .nonContributoryKey }

  public var failureName: String { failure.rawValue.lowercased() }

  public var description: String { failureName }
}

/// An account after `bundle`: the identity key, the fresh one-time key and its paired ML-KEM key
/// to publish, with the capability byte.
public struct RatchetBundleBlobs: Sendable {
  public let account: Data
  public let ik: Data
  public let otk: Data
  public let kem: Data
  public let caps: UInt8

  public init(account: Data, ik: Data, otk: Data, kem: Data, caps: UInt8) {
    self.account = account
    self.ik = ik
    self.otk = otk
    self.kem = kem
    self.caps = caps
  }
}

/// What `acceptInbound` built from a pre-key message.
public struct RatchetInboundBlobs: Sendable {
  public let account: Data
  public let session: Data
  public let peerIk: Data
  public let plaintext: Data

  public init(account: Data, session: Data, peerIk: Data, plaintext: Data) {
    self.account = account
    self.session = session
    self.peerIk = peerIk
    self.plaintext = plaintext
  }
}

/// The new session blob and the ciphertext of `encrypt`.
public struct RatchetEncryptedBlobs: Sendable {
  public let session: Data
  public let ct: Data

  public init(session: Data, ct: Data) {
    self.session = session
    self.ct = ct
  }
}

/// The new session blob and the plaintext of `decrypt`.
public struct RatchetDecryptedBlobs: Sendable {
  public let session: Data
  public let plaintext: Data

  public init(session: Data, plaintext: Data) {
    self.session = session
    self.plaintext = plaintext
  }
}

/// The blob-in, blob-out surface of Navia's pairwise Olm engine.
/// Every state is an opaque blob sealed under a device-bound key; a call takes the blobs it needs
/// and returns the new ones, and the caller stores each returned blob before it uses it for
/// anything else. A failing call changes nothing. The calls are synchronous and hold no state of
/// their own, so any thread may call them; serialising the calls on one account or session is the
/// caller's job (`RatchetService`).
///
/// - Throws: `RatchetCryptoError` from every call that can fail.
public protocol RatchetCrypto: Sendable {
  func newAccount() throws -> Data

  func bundle(account: Data) throws -> RatchetBundleBlobs

  func startOutbound(account: Data, peerIk: Data, peerOtk: Data, peerKem: Data, peerCaps: UInt8)
    throws -> Data

  func acceptInbound(account: Data, pinnedPeerIk: Data?, ct: Data) throws -> RatchetInboundBlobs

  func encrypt(session: Data, plaintext: Data) throws -> RatchetEncryptedBlobs

  func decrypt(session: Data, ct: Data) throws -> RatchetDecryptedBlobs

  func sessionId(session: Data) throws -> String

  /// Whether `ct` is a pre-key message; false for a normal message and for anything malformed.
  func isPreKey(_ ct: Data) -> Bool

  /// The id of the session a pre-key message builds.
  ///
  /// - Throws: `RatchetCryptoError` with `.malformed`.
  func preKeySessionId(_ ct: Data) throws -> String

  /// The one-time key a pre-key message names, 32 bytes: the key of the bundle it was built from.
  ///
  /// - Throws: `RatchetCryptoError` with `.malformed` for a normal or truncated message.
  func preKeyOneTimeKey(_ ct: Data) throws -> Data
}

/// `RatchetCrypto` over Navia's `RatchetEngine`.
public final class NaviaRatchetCrypto: RatchetCrypto, @unchecked Sendable {
  // The engine holds no mutable state of its own: it is the pickle key and the vodozemac calls.
  private let engine: RatchetEngine

  /// - Throws: `RatchetCryptoError` when the engine refuses the key.
  public init(pickleKey: Data) throws {
    engine = try Self.mapped { try RatchetEngine(pickleKey: pickleKey) }
  }

  public func newAccount() throws -> Data { try Self.mapped { try engine.newAccount() } }

  public func bundle(account: Data) throws -> RatchetBundleBlobs {
    try Self.mapped {
      let bundle = try engine.bundle(account: account)
      return RatchetBundleBlobs(
        account: bundle.account, ik: bundle.ik, otk: bundle.otk, kem: bundle.kem, caps: bundle.caps)
    }
  }

  public func startOutbound(
    account: Data, peerIk: Data, peerOtk: Data, peerKem: Data, peerCaps: UInt8
  ) throws -> Data {
    try Self.mapped {
      try engine.startOutbound(
        account: account, peerIk: peerIk, peerOtk: peerOtk, peerKem: peerKem, peerCaps: peerCaps)
    }
  }

  public func acceptInbound(account: Data, pinnedPeerIk: Data?, ct: Data) throws
    -> RatchetInboundBlobs
  {
    try Self.mapped {
      let inbound = try engine.acceptInbound(account: account, pinnedPeerIk: pinnedPeerIk, ct: ct)
      return RatchetInboundBlobs(
        account: inbound.account, session: inbound.session, peerIk: inbound.peerIk,
        plaintext: inbound.plaintext)
    }
  }

  public func encrypt(session: Data, plaintext: Data) throws -> RatchetEncryptedBlobs {
    try Self.mapped {
      let encrypted = try engine.encrypt(session: session, plaintext: plaintext)
      return RatchetEncryptedBlobs(session: encrypted.session, ct: encrypted.ct)
    }
  }

  public func decrypt(session: Data, ct: Data) throws -> RatchetDecryptedBlobs {
    try Self.mapped {
      let decrypted = try engine.decrypt(session: session, ct: ct)
      return RatchetDecryptedBlobs(session: decrypted.session, plaintext: decrypted.plaintext)
    }
  }

  public func sessionId(session: Data) throws -> String {
    try Self.mapped { try engine.sessionId(session: session) }
  }

  public func isPreKey(_ ct: Data) -> Bool { ratchetIsPreKey(ct: ct) }

  public func preKeySessionId(_ ct: Data) throws -> String {
    try Self.mapped { try ratchetPreKeySessionId(ct: ct) }
  }

  public func preKeyOneTimeKey(_ ct: Data) throws -> Data {
    try Self.mapped { try ratchetPreKeyOneTimeKey(ct: ct) }
  }

  private static func mapped<T>(_ call: () throws -> T) throws -> T {
    do {
      return try call()
    } catch let error as RatchetError {
      throw RatchetCryptoError(failure(of: error))
    }
  }

  static func failure(of error: RatchetError) -> RatchetFailure {
    switch error {
    case .Duplicate: .duplicate
    case .Gap: .gap
    case .BadMac: .badMac
    case .MissingOneTimeKey: .missingOneTimeKey
    case .MismatchedIdentityKey: .mismatchedIdentityKey
    case .NonContributoryKey: .nonContributoryKey
    case .Malformed: .malformed
    case .BadPickle: .badPickle
    case .Internal, .InvalidArgument: .internalFault
    }
  }
}

/// The engine the app talks to: built from the key gate on first use and dropped when the session
/// closes, so no pickle key outlives the session in memory.
public protocol RatchetCryptoProvider: Sendable {
  /// The engine of the open session.
  ///
  /// - Throws: `KeyGateClosedError` when no session is open.
  func get() throws -> any RatchetCrypto

  /// Drops the engine, wiping its key; the next `get()` builds a new one.
  func release()
}

/// The production `RatchetCryptoProvider`. The pickle key is derived from the SQLCipher passphrase
/// the key gate holds (HMAC-SHA256 over a fixed label), so it is device-bound and session-bound
/// like the database the pickles live in, and no backup or transfer carries it: the archive key
/// comes from the user's passphrase, and a restored device derives its own pickle key from its own
/// passphrase. The ratchet tables are not exported either (`ExportScope`).
public final class SessionRatchetCryptoProvider: RatchetCryptoProvider, @unchecked Sendable {
  private static let label = Data("nyx/ratchet/pickle-key/v1".utf8)

  private let keyGate: KeyGate
  private let lock = NSLock()
  private var crypto: NaviaRatchetCrypto?

  public init(keyGate: KeyGate) {
    self.keyGate = keyGate
  }

  public func get() throws -> any RatchetCrypto {
    try lock.withLock {
      // The gate is asked on every call, so a closed session never reuses a cached engine: the
      // build below reads the passphrase, which a closed gate refuses
      if !keyGate.isOpen { crypto = nil }
      if let crypto { return crypto }
      let built = try build()
      crypto = built
      return built
    }
  }

  public func release() {
    lock.withLock { crypto = nil }
  }

  private func build() throws -> NaviaRatchetCrypto {
    let passphrase = try keyGate.dbPassphrase()
    defer { passphrase.wipe() }
    let key = passphrase.withUnsafeBytes { bytes in
      Data(HMAC<SHA256>.authenticationCode(for: Self.label, using: SymmetricKey(data: bytes)))
    }
    return try NaviaRatchetCrypto(pickleKey: key)
  }
}
