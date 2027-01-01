import NyxDomain
import NyxFoundation
import NyxProtocol
import os

// MARK: - MediatorRoutingRepository

/// A `MediatorRoutingRepository` that records which DIDs were advertised, in start order, with the
/// request of each, and how many were in flight at once: the recording fake of nyx-android's
/// `ReadvertiseReceiveDidsUseCaseTest`. `outcome` decides each advertise; `gate(_:)` gives a
/// per-DID gate an outcome can park on until the test opens it.
public final class FakeMediatorRoutingRepository: MediatorRoutingRepository {
  public typealias Outcome = @Sendable (_ did: String) async throws -> AppResult<Void>

  private struct State: Sendable {
    var conversationDids: [String] = []
    var conversationFailure: (any Error)?
    var outcome: Outcome = { _ in .success(()) }
    var attributes = false
    var agedOutDids: [String] = []
    var endedDids: [String] = []
    var waitingDids: [String] = []
    var conversationReads = 0
    var agedOutReads = 0
    var attributeChecks = 0
    var started: [String] = []
    var requests: [(did: String, request: AdvertiseRequest)] = []
    var inFlight = 0
    var maxInFlight = 0
    var gates: [(did: String, gate: TestGate)] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// What `conversationReceiveDids()` answers.
  public var conversationDids: [String] {
    get { state.withLock { $0.conversationDids } }
    set { state.withLock { $0.conversationDids = newValue } }
  }

  /// What `conversationReceiveDids()` throws instead of answering, or nil.
  public var conversationFailure: (any Error)? {
    get { state.withLock { $0.conversationFailure } }
    set { state.withLock { $0.conversationFailure = newValue } }
  }

  /// What each advertise returns or throws, given its DID; success by default.
  public var outcome: Outcome {
    get { state.withLock { $0.outcome } }
    set { state.withLock { $0.outcome = newValue } }
  }

  /// Whether the connection's session lists `push/1`: what `advertisesAttributes()` answers.
  public var attributes: Bool {
    get { state.withLock { $0.attributes } }
    set { state.withLock { $0.attributes = newValue } }
  }

  /// What `agedOutPendingDids()` answers.
  public var agedOutDids: [String] {
    get { state.withLock { $0.agedOutDids } }
    set { state.withLock { $0.agedOutDids = newValue } }
  }

  /// What `endedGroupReceiveDids()` answers.
  public var endedDids: [String] {
    get { state.withLock { $0.endedDids } }
    set { state.withLock { $0.endedDids = newValue } }
  }

  /// One per pass: every pass reads the conversation source once.
  public var conversationReads: Int { state.withLock { $0.conversationReads } }

  /// How many times `agedOutPendingDids()` was read.
  public var agedOutReads: Int { state.withLock { $0.agedOutReads } }

  /// How many times `advertisesAttributes()` was asked.
  public var attributeChecks: Int { state.withLock { $0.attributeChecks } }

  /// The DIDs advertised, in the order their advertises started.
  public var started: [String] { state.withLock { $0.started } }

  /// The request `did` was last advertised with, compared on its code units.
  public func request(for did: String) -> AdvertiseRequest? {
    state.withLock { state in
      state.requests.last { $0.did.utf8.elementsEqual(did.utf8) }?.request
    }
  }

  /// How many advertises are in flight now.
  public var inFlight: Int { state.withLock { $0.inFlight } }

  /// The most advertises that were in flight at once.
  public var maxInFlight: Int { state.withLock { $0.maxInFlight } }

  /// The gate of `did`, made on first use: an `outcome` waits at it until the test opens it.
  public func gate(_ did: String) -> TestGate {
    state.withLock { state in
      if let gate = state.gates.first(where: { $0.did.utf8.elementsEqual(did.utf8) })?.gate {
        return gate
      }
      let gate = TestGate()
      state.gates.append((did, gate))
      return gate
    }
  }

  public func conversationReceiveDids() async throws -> [String] {
    try state.withLock { state in
      state.conversationReads += 1
      if let failure = state.conversationFailure { throw failure }
      return state.conversationDids
    }
  }

  public func endedGroupReceiveDids() async throws -> [String] { endedDids }

  /// What `waitingReceiveDids(olderThan:)` answers.
  public var waitingDids: [String] {
    get { state.withLock { $0.waitingDids } }
    set { state.withLock { $0.waitingDids = newValue } }
  }

  public func waitingReceiveDids(olderThan age: Duration) async throws -> [String] { waitingDids }

  public func scansEndAt() async throws -> [Int64] { [] }

  public func agedOutPendingDids() async throws -> [String] {
    state.withLock { state in
      state.agedOutReads += 1
      return state.agedOutDids
    }
  }

  public func advertisesAttributes() -> Bool {
    state.withLock { state in
      state.attributeChecks += 1
      return state.attributes
    }
  }

  public func advertise(_ did: String, request: AdvertiseRequest) async throws -> AppResult<Void> {
    let outcome = state.withLock { state in
      state.started.append(did)
      state.requests.append((did, request))
      state.inFlight += 1
      state.maxInFlight = max(state.maxInFlight, state.inFlight)
      return state.outcome
    }
    defer { state.withLock { $0.inFlight -= 1 } }
    return try await outcome(did)
  }
}
