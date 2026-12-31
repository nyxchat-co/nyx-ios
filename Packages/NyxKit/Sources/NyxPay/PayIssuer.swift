import Foundation
import Navia
import NyxDomain
import NyxFoundation
import NyxPersistence

/// The request of one batch for one epoch, from its blinding to the tokens in the wallet.
///
/// The blinding state and the request are stored before the request is sent, so a request sent
/// again after a crash or a lost answer is the same bytes, which the issuer signs again rather than
/// refusing.
struct PayIssuer: Sendable {
  enum Outcome: Sendable, Equatable {
    /// The batch is in the wallet.
    case issued
    /// The issuer says the credential is not paid for the epoch.
    case lapsed
    /// Not now: the issuer or the routes were out of reach. Ask again at the next session.
    case later
    /// The issuer says it is too early for this epoch. The request is kept and the epoch held.
    case notYet
    /// The issuer gave this credential's batch for the epoch before, to other bytes.
    case alreadyIssued
    /// The issuer is rate limiting: the caller waits this long, without any lock, and asks again.
    case retry(afterSeconds: Int64)
    /// No source has a credential.
    case noCredential
  }

  /// How many times a `rate_limited` answer is waited out in one run.
  static let rateLimitedTries = 3

  private let store: PayStore
  private let keys: any PayKeysSource
  private let blinding: any PayBlinding
  private let transport: PayIssueTransport
  private let sources: [any EntitlementSource]
  private let owner: PayRequestOwner
  private let paidThrough: PayPaidThrough
  private let nowMillis: @Sendable () -> Int64
  private let log: NyxLog

  init(
    store: PayStore, keys: any PayKeysSource, blinding: any PayBlinding,
    transport: PayIssueTransport, sources: [any EntitlementSource],
    preferences: any AutoDownloadPreferences,
    nowMillis: @escaping @Sendable () -> Int64, log: NyxLog = NyxLog(.pay)
  ) {
    self.store = store
    self.keys = keys
    self.blinding = blinding
    self.transport = transport
    self.sources = sources
    owner = PayRequestOwner(preferences: preferences)
    paidThrough = PayPaidThrough(preferences: preferences)
    self.nowMillis = nowMillis
    self.log = log
  }

  /// With `only`, that credential is the single one asked with. `lapsed` leaves out a purchase the
  /// store itself says is over.
  func issue(epoch: PayEpoch, only: PayCredential? = nil, lapsed: Bool = false) async throws
    -> Outcome
  {
    let held = try await store.pending().first { $0.epoch == epoch.id }
    var credentials: [PayCredential] = []
    if let only {
      credentials = [only]
    } else {
      for source in sources { credentials += try await source.credentials() }
      if lapsed || credentials.contains(where: { !$0.stale }) {
        credentials.removeAll(where: \.stale)
      }
      credentials = ordered(credentials, held: held, epoch: epoch)
    }
    guard !credentials.isEmpty else { return .noCredential }
    let document = try await keys.document(forEpoch: epoch.id)

    // Each credential is asked with a request of its own: one request under two credentials would
    // tie them together. A credential that is not good for the epoch never hides a valid one.
    var notYet = false
    var notEntitled = false
    var alreadyIssued = false
    for credential in credentials {
      let pending = try await pending(for: credential, epoch: epoch, document: document)
      switch try await ask(credential, epoch: epoch, pending: pending) {
      case .issued:
        owner.clear(epoch: epoch.id)
        paidThrough.setUsedUp(false, epoch: epoch.id)
        return .issued
      case .notYet: notYet = true
      case .lapsed: notEntitled = true
      case .refused: continue
      case .alreadyIssued: alreadyIssued = true
      case .retry(let seconds): return .retry(afterSeconds: seconds)
      case .later: return .later
      }
    }
    if notYet { return .notYet }
    // Said only of a credential the issuer found paid, so another one's refusal is no lapse
    if alreadyIssued {
      try await drop(epoch: epoch.id)
      paidThrough.setUsedUp(true, epoch: epoch.id)
      return .alreadyIssued
    }
    if notEntitled { return .lapsed }
    try await drop(epoch: epoch.id)
    return .later
  }

  /// The credential that owns the held request first, so a signed request whose answer was lost is
  /// sent again before anything else is asked; then store purchases, then the codes.
  private func ordered(_ credentials: [PayCredential], held: PayStore.Pending?, epoch: PayEpoch)
    -> [PayCredential]
  {
    func rank(_ credential: PayCredential) -> Int {
      if let held, owner.owns(credential, epoch: epoch.id, request: held.request) { return 0 }
      return PayCodeKind(rawValue: credential.kind) == nil ? 1 : 2
    }
    return credentials.enumerated()
      .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
      .map(\.element)
  }

  private func drop(epoch: String) async throws {
    try await store.dropPending(epoch: epoch)
    owner.clear(epoch: epoch)
  }

  /// The request pending for `epoch` when `credential` made it, else a fresh one, stored with its
  /// owner before anything is sent.
  private func pending(for credential: PayCredential, epoch: PayEpoch, document: PayKeysDocument)
    async throws -> PayStore.Pending
  {
    if let held = try await store.pending().first(where: { $0.epoch == epoch.id }),
      owner.owns(credential, epoch: epoch.id, request: held.request)
    {
      return held
    }
    try await drop(epoch: epoch.id)
    let blinded = try blinding.blind(document: document, epoch: epoch.id, now: nowMillis() / 1000)
    let fresh = PayStore.Pending(epoch: epoch.id, state: blinded.state, request: blinded.request)
    try await store.savePending(fresh)
    try owner.set(credential, epoch: epoch.id, request: fresh.request)
    return fresh
  }

  private enum Answer {
    case issued
    case lapsed
    /// The request can never be answered under this credential.
    case refused
    case alreadyIssued
    case notYet
    case retry(afterSeconds: Int64)
    case later
  }

  private func ask(_ credential: PayCredential, epoch: PayEpoch, pending: PayStore.Pending)
    async throws -> Answer
  {
    let request = PayHttpRequest(
      endpoint: .issue, body: try Self.body(credential: credential, pending: pending))
    let reply = try await transport.issue(request)
    switch PayIssueFollowUp.of(reply) {
    case .keepTokens:
      guard case .issued(let response, let day) = reply else { return .later }
      let kept = try await keep(epoch: epoch, pending: pending, response: response)
      guard kept == .issued else { return .later }
      if let day {
        let neverEnds =
          credential.kind == PayCodeKind.activation.rawValue
          && day == SubscriptionDates.lifetimeDay
        if neverEnds {
          paidThrough.setLifetimeOwner(credential)
        } else {
          paidThrough.keep(day, kind: credential.kind)
        }
      }
      return .issued
    case .lapse:
      paidThrough.forgetLifetime(ifOwner: credential)
      return .lapsed
    case .retry(let seconds):
      return .retry(afterSeconds: seconds)
    case .forgetRequest:
      return reply == .alreadyIssued ? .alreadyIssued : .refused
    case .notYet:
      return .notYet
    case .wait:
      return .later
    }
  }

  private func keep(epoch: PayEpoch, pending: PayStore.Pending, response: Data) async throws
    -> Outcome
  {
    let tokens: [Data]
    do {
      tokens = try blinding.finalize(state: pending.state, response: response)
    } catch PayError.BadState {
      // A state this build cannot read can never be answered
      try await drop(epoch: epoch.id)
      return .later
    } catch {
      // A bad response may be a proxy's page: the request stays, the next session sends it again
      log.warning("A batch was not unblinded (\(errorTypeName(error)))")
      return .later
    }
    try await store.completeIssue(epoch: epoch.id, tokens: tokens)
    return .issued
  }

  private struct Body: Encodable {
    struct Credential: Encodable {
      let kind: String
      let value: String
    }
    let credential: Credential
    let epoch: String
    let request: String
  }

  static func body(credential: PayCredential, pending: PayStore.Pending) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try encoder.encode(
      Body(
        credential: .init(kind: credential.kind, value: credential.value), epoch: pending.epoch,
        request: Base64Url.encode(pending.request)))
  }
}
