import Foundation
import NyxDomain
import NyxFoundation

/// A `DatabasePassphraseProvider` that hands out a fresh copy of fixed bytes on each call, or
/// throws the error it was told to, and keeps every `SecretBytes` it handed out, so a test can see
/// whether the database still holds the passphrase or wiped it.
public final class FakeDatabasePassphraseProvider: DatabasePassphraseProvider, @unchecked Sendable {
  // Guards everything below.
  private let lock = NSLock()
  private var passphrase: [UInt8]
  private var refusal: (any Error)?
  private var handedOut: [SecretBytes] = []

  /// A provider of `passphrase`.
  public init(passphrase: [UInt8]) {
    self.passphrase = passphrase
  }

  /// Makes every later call throw `error`, or hand out the passphrase again for nil.
  public func refuse(with error: (any Error)?) {
    lock.withLock { refusal = error }
  }

  /// How many passphrases were handed out.
  public var handedOutCount: Int {
    lock.withLock { handedOut.count }
  }

  /// What each passphrase handed out holds now, oldest first: its bytes while it is kept, zeros
  /// once it is wiped.
  public var handedOutBytes: [[UInt8]] {
    lock.withLock { handedOut.map { $0.withUnsafeBytes { Array($0) } } }
  }

  public func getDatabasePassphrase() throws -> SecretBytes {
    try lock.withLock {
      if let refusal { throw refusal }
      let secret = SecretBytes(copying: passphrase)
      handedOut.append(secret)
      return secret
    }
  }
}
