import NyxDomain
import NyxNetwork
import os

// The socket fakes that NyxNetworkTests and NyxDataTests share: the data layer's pipeline tests run
// the real `WebSocketManager` over the same Navia fake as the manager's own tests.

/// A `MediatorSocketNavia` whose unpacks answer per payload as the test stubs them, an unstubbed
/// payload failing as a fault of the frame unless the test names another failure. The socket DID
/// is generated as `generatedDID`, and the store probe answers.
public final class FakeSocketNavia: MediatorSocketNavia {
  public typealias Unpack = @Sendable (String) async throws -> MediatorUnpack
  public typealias Probe = @Sendable () async throws -> String

  private struct State: Sendable {
    var unpacks: [String: Unpack] = [:]
    var fallback: Unpack?
    var unpacked: [String] = []
    var generated = 0
    var generationFailure: (any Error)?
    var generationHold: (@Sendable () async throws -> Void)?
    var probe: Probe?
    var probes = 0
    var probedEntries: [String] = []
    var whistleDids: Set<String> = []
    var whistleReadFailure: (any Error)?
    var closed = false
    var unstubbedFailure = FakeSocketNavia.unstubbed
  }

  public static let unstubbed = MediatorUnpackFailure(kind: .frameFault, name: "UnpackingError")

  public let generatedDID: String
  private let state = OSAllocatedUnfairLock(initialState: State())

  public init(generatedDID: String) {
    self.generatedDID = generatedDID
  }

  /// The payloads handed to `unpackIfOpen` so far, oldest first.
  public var unpacked: [String] { state.withLock { $0.unpacked } }

  /// How many socket DIDs were generated.
  public var generated: Int { state.withLock { $0.generated } }

  /// How many store probes ran.
  public var probes: Int { state.withLock { $0.probes } }

  /// The entries the store probes read, as `category/key`, oldest first.
  public var probedEntries: [String] { state.withLock { $0.probedEntries } }

  /// Makes `dids` whistle accounts of this Navia from now on.
  public func registerWhistleDids(_ dids: Set<String>) {
    state.withLock { $0.whistleDids = dids }
  }

  /// Makes every whistle verdict from now on throw `error`; nil stops it.
  public func failWhistleVerdicts(with error: (any Error)?) {
    state.withLock { $0.whistleReadFailure = error }
  }

  /// Closes this Navia for the whistle verdicts, as the app lock does; the unpacks stay as stubbed.
  public func closeForWhistleVerdicts(_ closed: Bool = true) {
    state.withLock { $0.closed = closed }
  }

  /// Fails every unstubbed payload with `failure` from now on.
  public func failUnstubbed(with failure: MediatorUnpackFailure) {
    state.withLock { $0.unstubbedFailure = failure }
  }

  /// Unpacks `payload` with `behaviour` from now on.
  public func stubUnpack(_ payload: String, _ behaviour: @escaping Unpack) {
    state.withLock { $0.unpacks[payload] = behaviour }
  }

  /// Unpacks `payload` to `message` from now on.
  public func stubUnpack(_ payload: String, to message: UnpackedMessage) {
    stubUnpack(payload) { _ in .unpacked(message) }
  }

  /// Unpacks every payload with `behaviour` from now on, the stubbed ones included; nil goes back
  /// to the stubs.
  public func unpackEverything(_ behaviour: Unpack?) {
    state.withLock { $0.fallback = behaviour }
  }

  /// Answers the store probe with `behaviour` from now on; nil answers it.
  public func answerProbe(_ behaviour: Probe?) {
    state.withLock { $0.probe = behaviour }
  }

  /// Makes every `generateDid` from now on throw `error`, once it is counted; nil stops it.
  public func failGeneration(with error: (any Error)?) {
    state.withLock { $0.generationFailure = error }
  }

  /// Runs `hold` in every `generateDid` from now on, once it is counted and before it answers: a
  /// generation that takes its time; nil stops it.
  public func holdGeneration(_ hold: (@Sendable () async throws -> Void)?) {
    state.withLock { $0.generationHold = hold }
  }

  public func generateDid(uri: String, routingKeys: [String]) async throws -> String {
    let (failure, hold) = state.withLock { state in
      state.generated += 1
      return (state.generationFailure, state.generationHold)
    }
    try await hold?()
    if let failure { throw failure }
    return generatedDID
  }

  public func unpackIfOpen(_ packed: String) async throws -> MediatorUnpack {
    let (behaviour, unstubbedFailure) = state.withLock { state in
      state.unpacked.append(packed)
      return (state.fallback ?? state.unpacks[packed], state.unstubbedFailure)
    }
    guard let behaviour else { return .failed(unstubbedFailure) }
    return try await behaviour(packed)
  }

  public func getIfOpen(category: String, key: String) async throws -> String {
    let probe = state.withLock { state in
      state.probes += 1
      state.probedEntries.append("\(category)/\(key)")
      return state.probe
    }
    return try await probe?() ?? ""
  }

  public func whistleVerdictIfOpen(_ did: String) async throws -> WhistleDidVerdict {
    let (failure, closed, isWhistle) = state.withLock { state in
      (state.whistleReadFailure, state.closed, state.whistleDids.contains(did))
    }
    if let failure { throw failure }
    if closed { return .naviaClosed }
    return isWhistle ? .whistle : .notWhistle
  }
}
