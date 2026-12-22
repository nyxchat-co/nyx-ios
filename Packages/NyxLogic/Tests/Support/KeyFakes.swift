import NyxDomain
import NyxFoundation
import os

/// Keys and gates for the tests that need a `KeyGate` with keys in it.
extension UnwrappedKeys {
  /// A pair of keys of `keyBytes` each: the passphrase bytes `dbPassphrase` repeated, and
  /// `naviaSeed` as given (padded with its last byte to `keyBytes` when shorter).
  public static func testKeys(
    dbPassphrase: UInt8 = 0x42, naviaSeed: [UInt8] = [UInt8](repeating: 0x24, count: keyBytes)
  ) -> UnwrappedKeys {
    var seed = naviaSeed
    while seed.count < keyBytes { seed.append(seed.last ?? 0) }
    guard
      let keys = try? UnwrappedKeys(
        dbPassphrase: SecretBytes(copying: [UInt8](repeating: dbPassphrase, count: keyBytes)),
        naviaSeed: SecretBytes(copying: Array(seed.prefix(keyBytes))))
    else { preconditionFailure("test keys are keyBytes long") }
    return keys
  }
}

extension KeyGate {
  /// A gate that holds `keys` and is open, as after a PIN unlock and the start of the session.
  public static func opened(
    _ keys: UnwrappedKeys = .testKeys(), log: NyxLog = NyxLog(.keys)
  ) -> KeyGate {
    let gate = KeyGate(log: log)
    gate.load(keys)
    try? gate.open()
    return gate
  }
}

/// A `SessionTicket` in memory: it holds a copy of the keys it is issued, hands them out once, and
/// counts what it is asked. A test makes the next issue or redeem fail.
public final class FakeSessionTicket: SessionTicket {
  private struct State: Sendable {
    var keys: UnwrappedKeys?
    var issues = 0
    var redeems = 0
    var discards = 0
    var refusesIssue = false
    var redeemFailure: TestFailure?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// Whether a ticket is held.
  public var isHeld: Bool { state.withLock { $0.keys != nil } }
  public var issues: Int { state.withLock { $0.issues } }
  public var redeems: Int { state.withLock { $0.redeems } }
  public var discards: Int { state.withLock { $0.discards } }

  /// Makes every later issue throw, as a Keychain that refuses the add.
  public func refuseIssue() { state.withLock { $0.refusesIssue = true } }

  /// Makes every later redeem give the ticket up and throw `failure`, as a Keychain that refuses
  /// the read.
  public func failRedeem(_ failure: TestFailure) { state.withLock { $0.redeemFailure = failure } }

  public func issue(_ keys: UnwrappedKeys) throws {
    let copy = keys.copy()
    let (replaced, refused) = state.withLock { state in
      state.issues += 1
      defer { state.keys = state.refusesIssue ? nil : copy }
      return (state.keys, state.refusesIssue)
    }
    replaced?.zero()
    if refused {
      copy.zero()
      throw TestFailure("Keychain refused the ticket")
    }
  }

  public func redeem() async throws -> UnwrappedKeys? {
    let (keys, failure) = state.withLock { state in
      state.redeems += 1
      defer { state.keys = nil }
      return (state.keys, state.redeemFailure)
    }
    if let failure {
      keys?.zero()
      throw failure
    }
    return keys
  }

  public func discard() {
    let keys = state.withLock { state -> UnwrappedKeys? in
      state.discards += 1
      defer { state.keys = nil }
      return state.keys
    }
    keys?.zero()
  }
}
