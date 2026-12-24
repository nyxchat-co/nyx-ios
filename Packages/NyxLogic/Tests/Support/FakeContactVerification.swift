import NyxDomain
import NyxProtocol

/// An in-memory `ContactVerificationRepository`, recorded and stubbed as
/// `FakeControlOutboxRepository`. An unstubbed member answers as a repository with nothing to
/// verify does: no scan matches, no row activates through it unless a test says so.
public final class FakeContactVerificationRepository: ContactVerificationRepository {
  /// One call, with its arguments.
  public enum Call: Sendable, Hashable {
    case applyContactConfirm(
      conversationId: String, peerDid: String, ourDid: String, proof: [UInt8])
    case recordScan(conversationId: String, intake: ScanIntake, nonce: String)
    case applyContactMerge(conversationId: String, peerDid: String, ourDid: String)
    case confirmInPerson(conversationId: String, codeDid: String, nonce: String)
    case foldIntoKnown(conversationId: String, codeDid: String, nonce: String)
    case foldInto(folding: String, keeping: String, mends: Bool)
    case knownTags(codeDid: String, nonce: String)
    case mendTags(codeDid: String, nonce: String)
    case recognise(codeDid: String, nonce: String)
    case releaseScanDid(String)
    case activateScan(conversationId: String, shown: Bool, pair: [UInt8]?)
    case activateShownInvite(conversationId: String)
    case markVerified(conversationId: String, via: VerifiedVia)
    case clearVerification(conversationId: String)
    case securityOf(conversationId: String)
    case resolveLink(VerifyLink)
  }

  /// What each member answers.
  public struct Stubs: Sendable {
    public var applyContactConfirm:
      @Sendable (_ conversationId: String, _ peerDid: String, _ ourDid: String, _ proof: [UInt8])
        async throws -> Bool = { _, _, _, _ in false }
    public var recordScan:
      @Sendable (_ conversationId: String, _ intake: ScanIntake, _ nonce: String) async throws
        -> Bool = { _, _, _ in true }
    public var applyContactMerge:
      @Sendable (
        _ conversationId: String, _ peerDid: String, _ ourDid: String, _ merge: ContactMergeBody
      )
        async throws -> Bool = { _, _, _, _ in false }
    public var confirmInPerson:
      @Sendable (_ conversationId: String, _ codeDid: String, _ nonce: String) async throws
        -> Bool = { _, _, _ in true }
    public var foldIntoKnown: @Sendable (_ conversationId: String) async throws -> String? = {
      _ in nil
    }
    public var foldInto: @Sendable (_ folding: String, _ keeping: String) async throws -> String? =
      {
        _, keeping in keeping
      }
    public var knownTags: @Sendable (_ codeDid: String, _ nonce: String) async throws -> [[UInt8]] =
      {
        _, _ in []
      }
    public var mendTags: @Sendable (_ codeDid: String, _ nonce: String) async throws -> [[UInt8]] =
      {
        _, _ in []
      }
    public var recognise:
      @Sendable (_ known: KnownTags, _ codeDid: String, _ nonce: String) async throws
        -> KnownChat? = { _, _, _ in nil }
    public var releaseScanDid: @Sendable (_ did: String) async -> Void = { _ in }
    public var activateScan:
      @Sendable (_ conversationId: String, _ shown: Bool, _ pair: [UInt8]?) async throws
        -> Bool = { _, _, _ in true }
    public var activateShownInvite: @Sendable (_ conversationId: String) async throws -> Bool = {
      _ in true
    }
    public var markVerified:
      @Sendable (_ conversationId: String, _ via: VerifiedVia) async throws
        -> Bool = { _, _ in true }
    public var clearVerification: @Sendable (_ conversationId: String) async throws -> Bool = {
      _ in true
    }
    public var securityOf: @Sendable (_ conversationId: String) async throws -> ContactSecurity? = {
      _ in nil
    }
    public var resolveLink: @Sendable (VerifyLink) async throws -> LinkMatch = { _ in .none }
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  /// Every call so far, in the order it was made.
  public var calls: [Call] { state.calls }

  /// Changes the stubs; calls made from then on answer with the new ones.
  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func applyContactConfirm(
    conversationId: String, peerDid: String, ourDid: String, proof: [UInt8]
  ) async throws -> Bool {
    try await state.record(
      .applyContactConfirm(
        conversationId: conversationId, peerDid: peerDid, ourDid: ourDid, proof: proof),
      \.applyContactConfirm)(conversationId, peerDid, ourDid, proof)
  }

  public func recordScan(conversationId: String, intake: ScanIntake, nonce: String) async throws
    -> Bool
  {
    try await state.record(
      .recordScan(conversationId: conversationId, intake: intake, nonce: nonce), \.recordScan)(
        conversationId, intake, nonce)
  }

  public func applyContactMerge(
    conversationId: String, peerDid: String, ourDid: String, merge: ContactMergeBody
  ) async throws -> Bool {
    try await state.record(
      .applyContactMerge(conversationId: conversationId, peerDid: peerDid, ourDid: ourDid),
      \.applyContactMerge)(conversationId, peerDid, ourDid, merge)
  }

  public func confirmInPerson(conversationId: String, codeDid: String, nonce: String) async throws
    -> Bool
  {
    try await state.record(
      .confirmInPerson(conversationId: conversationId, codeDid: codeDid, nonce: nonce),
      \.confirmInPerson)(conversationId, codeDid, nonce)
  }

  public func foldIntoKnown(
    conversationId: String, known: KnownTags, codeDid: String, nonce: String
  ) async throws -> String? {
    try await state.record(
      .foldIntoKnown(conversationId: conversationId, codeDid: codeDid, nonce: nonce),
      \.foldIntoKnown)(conversationId)
  }

  public func mendTags(codeDid: String, nonce: String) async throws -> [[UInt8]] {
    try await state.record(.mendTags(codeDid: codeDid, nonce: nonce), \.mendTags)(codeDid, nonce)
  }

  public func knownTags(codeDid: String, nonce: String) async throws -> [[UInt8]] {
    try await state.record(.knownTags(codeDid: codeDid, nonce: nonce), \.knownTags)(
      codeDid, nonce)
  }

  public func foldInto(folding: String, keeping: String, mends: Bool) async throws -> String? {
    try await state.record(
      .foldInto(folding: folding, keeping: keeping, mends: mends), \.foldInto)(
        folding, keeping)
  }

  public func recognise(known: KnownTags, codeDid: String, nonce: String) async throws
    -> KnownChat?
  {
    try await state.record(.recognise(codeDid: codeDid, nonce: nonce), \.recognise)(
      known, codeDid, nonce)
  }

  public func releaseScanDid(_ did: String) async {
    await state.record(.releaseScanDid(did), \.releaseScanDid)(did)
  }

  public func activateScan(conversationId: String, shown: Bool, pair: [UInt8]?) async throws
    -> Bool
  {
    try await state.record(
      .activateScan(conversationId: conversationId, shown: shown, pair: pair), \.activateScan)(
        conversationId, shown, pair)
  }

  public func activateShownInvite(conversationId: String) async throws -> Bool {
    try await state.record(
      .activateShownInvite(conversationId: conversationId), \.activateShownInvite)(
        conversationId)
  }

  public func markVerified(conversationId: String, via: VerifiedVia) async throws -> Bool {
    try await state.record(.markVerified(conversationId: conversationId, via: via), \.markVerified)(
      conversationId, via)
  }

  public func clearVerification(conversationId: String) async throws -> Bool {
    try await state.record(
      .clearVerification(conversationId: conversationId), \.clearVerification)(conversationId)
  }

  public func securityOf(conversationId: String) async throws -> ContactSecurity? {
    try await state.record(.securityOf(conversationId: conversationId), \.securityOf)(
      conversationId)
  }

  public func resolveLink(_ link: VerifyLink) async throws -> LinkMatch {
    try await state.record(.resolveLink(link), \.resolveLink)(link)
  }
}
